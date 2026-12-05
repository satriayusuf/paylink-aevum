// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Minimal ERC20 interface (subset used by PayLink).
interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

/// @notice EIP-3009 signed transfers (USDC-style). tUSD8 on Aevum implements this.
interface IERC3009 {
    function receiveWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;
}

/// @title PayLink — payment links with escrow, buyer protection and gasless pay
/// @notice A merchant (freelancer, seller, creator) creates a payment link for a
///         fixed tUSD8 amount. A payer settles the link; funds sit in escrow in
///         this contract until the payer confirms delivery (or a timeout passes),
///         so neither side can rug the other. The payer can request a refund;
///         the merchant can approve it, or the payer can claim it after a window
///         if the merchant goes silent.
/// @dev Design notes (fixes the classic pitfalls of a naive checkout):
///      - The amount is fixed by the invoice, never by the payer: `pay` cannot
///        mark an invoice paid with 0.000001 tokens.
///      - Each invoice id is unique (creator + per-creator nonce), so an
///        invoice cannot be front-run or re-paid.
///      - Gasless pay uses EIP-3009 `receiveWithAuthorization` with a nonce
///        bound to the invoice id, so a signature cannot be replayed onto a
///        different invoice and cannot be front-run into a plain transfer.
///      - Escrow release has three paths: payer confirms, merchant claims
///        after the confirm window, or refund (merchant-approved / payer
///        claim after the refund window). No funds are ever stuck: every Paid
///        invoice has a terminal state reachable by at least one party.
///      - Reentrancy guard + checks-effects-interactions on every state
///        transition that moves tokens.
///      - Shanghai EVM (Aevum testnet): no Cancun-only opcodes.
contract PayLink {
    IERC20 public immutable token;

    /// @notice Time the payer has to confirm delivery before the merchant may claim.
    uint256 public constant CONFIRM_WINDOW = 3 days;
    /// @notice Time a silent merchant has to answer a refund request before the payer may claim it.
    uint256 public constant REFUND_WINDOW = 2 days;

    enum Status {
        None,
        Open,
        Paid,
        Released,
        Refunded,
        Expired,
        Cancelled
    }

    struct Invoice {
        address creator; // merchant who created the link
        address payee; // who receives the funds on release (usually the creator)
        address payer; // set on payment
        uint256 amount; // fixed tUSD8 amount (6 decimals)
        uint64 deadline; // pay-by timestamp (0 = no deadline is NOT allowed; always set)
        uint64 paidAt; // set on payment
        uint64 refundRequestedAt; // set on refund request
        bool refundRequested;
        bool delivered; // merchant signal, informational
        Status status;
        string memo; // human-readable note, e.g. "Logo design — 50% upfront"
    }

    uint256 public invoiceCount;
    mapping(bytes32 => Invoice) private _invoices;
    mapping(address => uint256) private _creatorNonce;
    bool private _locked;

    event InvoiceCreated(
        bytes32 indexed invoiceId,
        address indexed creator,
        address indexed payee,
        uint256 amount,
        uint64 deadline,
        string memo
    );
    event Paid(bytes32 indexed invoiceId, address indexed payer, uint256 amount);
    event Delivered(bytes32 indexed invoiceId, address indexed payee);
    event Released(bytes32 indexed invoiceId, address indexed payee, uint256 amount);
    event RefundRequested(bytes32 indexed invoiceId, address indexed payer);
    event Refunded(bytes32 indexed invoiceId, address indexed payer, uint256 amount);
    event Expired(bytes32 indexed invoiceId);
    event Cancelled(bytes32 indexed invoiceId, address indexed creator);

    error ZeroAddress();
    error ZeroAmount();
    error DeadlineInPast();
    error UnknownInvoice(bytes32 invoiceId);
    error NotOpen(bytes32 invoiceId);
    error NotPaid(bytes32 invoiceId);
    error NotPayer();
    error NotPayee();
    error NotCreatorOrPayee();
    error InvoiceExpired(bytes32 invoiceId);
    error ConfirmWindowNotOver();
    error RefundNotRequested();
    error RefundAlreadyRequested();
    error RefundWindowNotOver();
    error TransferFailed();
    error Reentrancy();

    modifier nonReentrant() {
        if (_locked) revert Reentrancy();
        _locked = true;
        _;
        _locked = false;
    }

    constructor(IERC20 token_) {
        if (address(token_) == address(0)) revert ZeroAddress();
        token = token_;
    }

    /// @notice Create a payment link for a fixed amount, payable before `deadline`.
    /// @return id The invoice id. Share it as a link: `?invoice=<id>`.
    function createInvoice(
        address payee,
        uint256 amount,
        uint64 deadline,
        string calldata memo
    ) external returns (bytes32 id) {
        if (payee == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        if (deadline <= block.timestamp) revert DeadlineInPast();

        uint256 nonce = _creatorNonce[msg.sender]++;
        id = keccak256(abi.encode(address(this), msg.sender, nonce));

        _invoices[id] = Invoice({
            creator: msg.sender,
            payee: payee,
            payer: address(0),
            amount: amount,
            deadline: deadline,
            paidAt: 0,
            refundRequestedAt: 0,
            refundRequested: false,
            delivered: false,
            status: Status.Open,
            memo: memo
        });
        invoiceCount++;

        emit InvoiceCreated(id, msg.sender, payee, amount, deadline, memo);
    }

    /// @notice Pay an open invoice. Caller must have approved this contract first.
    function pay(bytes32 invoiceId) external nonReentrant {
        Invoice storage inv = _invoices[invoiceId];
        if (inv.status == Status.None) revert UnknownInvoice(invoiceId);
        if (inv.status != Status.Open) revert NotOpen(invoiceId);
        if (block.timestamp > inv.deadline) revert InvoiceExpired(invoiceId);

        inv.status = Status.Paid;
        inv.payer = msg.sender;
        inv.paidAt = uint64(block.timestamp);
        emit Paid(invoiceId, msg.sender, inv.amount);

        if (!token.transferFrom(msg.sender, address(this), inv.amount)) revert TransferFailed();
    }

    /// @notice Gasless pay: the payer signs an EIP-3009 authorization off-chain and
    ///         anyone (merchant, relayer, agent) submits it. The payer needs no tQDAY.
    /// @dev The signed nonce must be `authorizationNonce(invoiceId)`, binding the
    ///      signature to this invoice. `to` in the signed message must be this contract.
    function payWithAuthorization(
        bytes32 invoiceId,
        address from,
        uint256 validAfter,
        uint256 validBefore,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external nonReentrant {
        Invoice storage inv = _invoices[invoiceId];
        if (inv.status == Status.None) revert UnknownInvoice(invoiceId);
        if (inv.status != Status.Open) revert NotOpen(invoiceId);
        if (block.timestamp > inv.deadline) revert InvoiceExpired(invoiceId);

        inv.status = Status.Paid;
        inv.payer = from;
        inv.paidAt = uint64(block.timestamp);
        emit Paid(invoiceId, from, inv.amount);

        IERC3009(address(token)).receiveWithAuthorization(
            from, address(this), inv.amount, validAfter, validBefore, authorizationNonce(invoiceId), v, r, s
        );
    }

    /// @notice Payer confirms delivery: escrow releases to the payee.
    function confirmReceipt(bytes32 invoiceId) external nonReentrant {
        Invoice storage inv = _invoices[invoiceId];
        if (inv.status != Status.Paid) revert NotPaid(invoiceId);
        if (msg.sender != inv.payer) revert NotPayer();

        inv.status = Status.Released;
        inv.refundRequested = false;
        emit Released(invoiceId, inv.payee, inv.amount);

        if (!token.transfer(inv.payee, inv.amount)) revert TransferFailed();
    }

    /// @notice Merchant signals the work/goods were delivered (informational; the
    ///         payer still confirms, or the timeout below releases the funds).
    function markDelivered(bytes32 invoiceId) external {
        Invoice storage inv = _invoices[invoiceId];
        if (inv.status != Status.Paid) revert NotPaid(invoiceId);
        if (msg.sender != inv.payee && msg.sender != inv.creator) revert NotPayee();
        inv.delivered = true;
        emit Delivered(invoiceId, inv.payee);
    }

    /// @notice Merchant claims escrow after the payer stayed silent past the confirm window.
    function claimAfterTimeout(bytes32 invoiceId) external nonReentrant {
        Invoice storage inv = _invoices[invoiceId];
        if (inv.status != Status.Paid) revert NotPaid(invoiceId);
        if (msg.sender != inv.payee) revert NotPayee();
        if (block.timestamp <= inv.paidAt + CONFIRM_WINDOW) revert ConfirmWindowNotOver();

        inv.status = Status.Released;
        emit Released(invoiceId, inv.payee, inv.amount);

        if (!token.transfer(inv.payee, inv.amount)) revert TransferFailed();
    }

    /// @notice Payer opens a refund case while escrowed.
    function requestRefund(bytes32 invoiceId) external {
        Invoice storage inv = _invoices[invoiceId];
        if (inv.status != Status.Paid) revert NotPaid(invoiceId);
        if (msg.sender != inv.payer) revert NotPayer();
        if (inv.refundRequested) revert RefundAlreadyRequested();

        inv.refundRequested = true;
        inv.refundRequestedAt = uint64(block.timestamp);
        emit RefundRequested(invoiceId, inv.payer);
    }

    /// @notice Merchant approves the refund: escrow returns to the payer.
    function approveRefund(bytes32 invoiceId) external nonReentrant {
        Invoice storage inv = _invoices[invoiceId];
        if (inv.status != Status.Paid) revert NotPaid(invoiceId);
        if (msg.sender != inv.payee) revert NotPayee();
        if (!inv.refundRequested) revert RefundNotRequested();

        inv.status = Status.Refunded;
        emit Refunded(invoiceId, inv.payer, inv.amount);

        if (!token.transfer(inv.payer, inv.amount)) revert TransferFailed();
    }

    /// @notice Payer claims the refund after the merchant ignored the request past the window.
    function claimRefund(bytes32 invoiceId) external nonReentrant {
        Invoice storage inv = _invoices[invoiceId];
        if (inv.status != Status.Paid) revert NotPaid(invoiceId);
        if (msg.sender != inv.payer) revert NotPayer();
        if (!inv.refundRequested) revert RefundNotRequested();
        if (block.timestamp <= inv.refundRequestedAt + REFUND_WINDOW) revert RefundWindowNotOver();

        inv.status = Status.Refunded;
        emit Refunded(invoiceId, inv.payer, inv.amount);

        if (!token.transfer(inv.payer, inv.amount)) revert TransferFailed();
    }

    /// @notice Cancel an unpaid invoice (creator or payee only).
    function cancel(bytes32 invoiceId) external {
        Invoice storage inv = _invoices[invoiceId];
        if (inv.status != Status.Open) revert NotOpen(invoiceId);
        if (msg.sender != inv.creator && msg.sender != inv.payee) revert NotCreatorOrPayee();

        inv.status = Status.Cancelled;
        emit Cancelled(invoiceId, inv.creator);
    }

    /// @notice Mark an unpaid invoice past its deadline as expired (anyone may call).
    function expire(bytes32 invoiceId) external {
        Invoice storage inv = _invoices[invoiceId];
        if (inv.status != Status.Open) revert NotOpen(invoiceId);
        if (block.timestamp <= inv.deadline) revert InvoiceExpired(invoiceId);

        inv.status = Status.Expired;
        emit Expired(invoiceId);
    }

    /// @notice The EIP-3009 nonce a payer must sign to gaslessly pay `invoiceId`.
    function authorizationNonce(bytes32 invoiceId) public view returns (bytes32) {
        return keccak256(abi.encode(address(this), invoiceId));
    }

    /// @notice Full invoice state, for UIs and agents.
    function getInvoice(bytes32 invoiceId) external view returns (Invoice memory) {
        if (_invoices[invoiceId].status == Status.None) revert UnknownInvoice(invoiceId);
        return _invoices[invoiceId];
    }

    /// @notice Convenience read for UIs: is this invoice still payable right now?
    function isPayable(bytes32 invoiceId) external view returns (bool) {
        Invoice storage inv = _invoices[invoiceId];
        return inv.status == Status.Open && block.timestamp <= inv.deadline;
    }
}
