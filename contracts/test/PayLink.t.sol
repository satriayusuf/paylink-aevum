// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PayLink, IERC20} from "../src/PayLink.sol";
import {MockUSD8} from "../src/MockUSD8.sol";

contract PayLinkTest is Test {
    MockUSD8 internal token;
    PayLink internal paylink;

    uint256 internal merchantKey = 0xA11CE;
    uint256 internal payerKey = 0xB0B;
    uint256 internal otherKey = 0xC0FFEE;
    address internal merchant;
    address internal payer;
    address internal other;

    uint256 internal constant AMOUNT = 50_000_000; // 50 tUSD8 (6 decimals)

    bytes32 internal constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 internal constant RECEIVE_WITH_AUTHORIZATION_TYPEHASH =
        keccak256(
            "ReceiveWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
        );

    function setUp() public {
        merchant = vm.addr(merchantKey);
        payer = vm.addr(payerKey);
        other = vm.addr(otherKey);

        token = new MockUSD8();
        paylink = new PayLink(IERC20(address(token)));

        token.mint(payer, 1_000_000_000); // 1,000 tUSD8
        token.mint(other, 1_000_000_000);
    }

    // ---------- helpers ----------

    function _createInvoice() internal returns (bytes32 id) {
        vm.prank(merchant);
        id = paylink.createInvoice(merchant, AMOUNT, uint64(block.timestamp + 1 days), "Logo design");
    }

    function _pay(bytes32 id, address who) internal {
        vm.startPrank(who);
        token.approve(address(paylink), AMOUNT);
        paylink.pay(id);
        vm.stopPrank();
    }

    function _domainSeparator() internal view returns (bytes32) {
        return
            keccak256(
                abi.encode(
                    EIP712_DOMAIN_TYPEHASH,
                    keccak256(bytes("tUSD8")),
                    keccak256(bytes("2")),
                    block.chainid,
                    address(token)
                )
            );
    }

    function _structHash(address from, uint256 validAfter, uint256 validBefore, bytes32 nonce) internal view returns (bytes32) {
        return
            keccak256(
                abi.encode(
                    RECEIVE_WITH_AUTHORIZATION_TYPEHASH,
                    from,
                    address(paylink),
                    AMOUNT,
                    validAfter,
                    validBefore,
                    nonce
                )
            );
    }

    function _eip3009Sig(
        bytes32 invoiceId,
        address from,
        uint256 validAfter,
        uint256 validBefore,
        uint256 key
    ) internal view returns (uint8 v, bytes32 r, bytes32 s) {
        bytes32 digest = keccak256(
            abi.encodePacked(
                "\x19\x01",
                _domainSeparator(),
                _structHash(from, validAfter, validBefore, paylink.authorizationNonce(invoiceId))
            )
        );
        (v, r, s) = vm.sign(key, digest);
    }

    // ---------- create ----------

    function testCreateInvoice() public {
        bytes32 id = _createInvoice();
        PayLink.Invoice memory inv = paylink.getInvoice(id);
        assertEq(inv.creator, merchant);
        assertEq(inv.payee, merchant);
        assertEq(inv.amount, AMOUNT);
        assertEq(uint256(inv.status), uint256(PayLink.Status.Open));
        assertEq(paylink.invoiceCount(), 1);
        assertTrue(paylink.isPayable(id));
    }

    function testCreateInvoiceRevertsOnZeroAmount() public {
        vm.prank(merchant);
        vm.expectRevert(PayLink.ZeroAmount.selector);
        paylink.createInvoice(merchant, 0, uint64(block.timestamp + 1 days), "x");
    }

    function testCreateInvoiceRevertsOnPastDeadline() public {
        vm.prank(merchant);
        vm.expectRevert(PayLink.DeadlineInPast.selector);
        paylink.createInvoice(merchant, AMOUNT, uint64(block.timestamp), "x");
    }

    function testCreateInvoiceRevertsOnZeroPayee() public {
        vm.prank(merchant);
        vm.expectRevert(PayLink.ZeroAddress.selector);
        paylink.createInvoice(address(0), AMOUNT, uint64(block.timestamp + 1 days), "x");
    }

    function testInvoiceIdsAreUnique() public {
        bytes32 a = _createInvoice();
        bytes32 b = _createInvoice();
        assertTrue(a != b);
    }

    function testPayeeCanDifferFromCreator() public {
        vm.prank(merchant);
        bytes32 id = paylink.createInvoice(other, AMOUNT, uint64(block.timestamp + 1 days), "split");
        _pay(id, payer);
        vm.prank(payer);
        paylink.confirmReceipt(id);
        assertEq(token.balanceOf(other), 1_000_000_000 + AMOUNT);
    }

    // ---------- standard pay + release ----------

    function testPayAndConfirmReleasesToMerchant() public {
        bytes32 id = _createInvoice();
        uint256 merchantBefore = token.balanceOf(merchant);
        _pay(id, payer);

        PayLink.Invoice memory inv = paylink.getInvoice(id);
        assertEq(uint256(inv.status), uint256(PayLink.Status.Paid));
        assertEq(inv.payer, payer);
        assertEq(token.balanceOf(address(paylink)), AMOUNT);

        vm.prank(payer);
        paylink.confirmReceipt(id);

        inv = paylink.getInvoice(id);
        assertEq(uint256(inv.status), uint256(PayLink.Status.Released));
        assertEq(token.balanceOf(merchant), merchantBefore + AMOUNT);
        assertEq(token.balanceOf(address(paylink)), 0);
    }

    function testDoublePayReverts() public {
        bytes32 id = _createInvoice();
        _pay(id, payer);
        vm.startPrank(payer);
        token.approve(address(paylink), AMOUNT);
        vm.expectRevert(abi.encodeWithSelector(PayLink.NotOpen.selector, id));
        paylink.pay(id);
        vm.stopPrank();
    }

    function testConfirmByNonPayerReverts() public {
        bytes32 id = _createInvoice();
        _pay(id, payer);
        vm.prank(other);
        vm.expectRevert(PayLink.NotPayer.selector);
        paylink.confirmReceipt(id);
    }

    function testMarkDelivered() public {
        bytes32 id = _createInvoice();
        _pay(id, payer);
        vm.prank(merchant);
        paylink.markDelivered(id);
        assertTrue(paylink.getInvoice(id).delivered);
    }

    // ---------- gasless pay (EIP-3009) ----------

    function testGaslessPay() public {
        bytes32 id = _createInvoice();
        uint256 validAfter = 0;
        uint256 validBefore = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _eip3009Sig(id, payer, validAfter, validBefore, payerKey);

        // Anyone (here: the merchant) can submit; the payer needs no gas token.
        vm.prank(merchant);
        paylink.payWithAuthorization(id, payer, validAfter, validBefore, v, r, s);

        PayLink.Invoice memory inv = paylink.getInvoice(id);
        assertEq(uint256(inv.status), uint256(PayLink.Status.Paid));
        assertEq(inv.payer, payer);
        assertEq(token.balanceOf(address(paylink)), AMOUNT);
        assertEq(token.balanceOf(payer), 1_000_000_000 - AMOUNT);
    }

    function testGaslessSignatureCannotReplayOnAnotherInvoice() public {
        bytes32 idA = _createInvoice();
        bytes32 idB = _createInvoice();
        uint256 validAfter = 0;
        uint256 validBefore = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _eip3009Sig(idA, payer, validAfter, validBefore, payerKey);

        // The signature is bound to invoice A: submitting it for B must fail.
        vm.prank(merchant);
        vm.expectRevert(MockUSD8.InvalidSignature.selector);
        paylink.payWithAuthorization(idB, payer, validAfter, validBefore, v, r, s);
    }

    function testGaslessPayAfterExpiryReverts() public {
        bytes32 id = _createInvoice();
        uint256 validAfter = 0;
        uint256 validBefore = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _eip3009Sig(id, payer, validAfter, validBefore, payerKey);

        vm.warp(block.timestamp + 1 hours + 1);
        vm.prank(merchant);
        vm.expectRevert(MockUSD8.Expired.selector);
        paylink.payWithAuthorization(id, payer, validAfter, validBefore, v, r, s);
    }

    // ---------- timeout claim ----------

    function testMerchantClaimsAfterConfirmWindow() public {
        bytes32 id = _createInvoice();
        _pay(id, payer);
        vm.warp(block.timestamp + 3 days + 1);

        vm.prank(merchant);
        paylink.claimAfterTimeout(id);

        assertEq(uint256(paylink.getInvoice(id).status), uint256(PayLink.Status.Released));
        assertEq(token.balanceOf(merchant), AMOUNT);
    }

    function testMerchantClaimTooEarlyReverts() public {
        bytes32 id = _createInvoice();
        _pay(id, payer);
        vm.warp(block.timestamp + 3 days - 1);
        vm.prank(merchant);
        vm.expectRevert(PayLink.ConfirmWindowNotOver.selector);
        paylink.claimAfterTimeout(id);
    }

    // ---------- refunds ----------

    function testRefundApprovedByMerchant() public {
        bytes32 id = _createInvoice();
        _pay(id, payer);
        uint256 payerBefore = token.balanceOf(payer);

        vm.prank(payer);
        paylink.requestRefund(id);
        vm.prank(merchant);
        paylink.approveRefund(id);

        assertEq(uint256(paylink.getInvoice(id).status), uint256(PayLink.Status.Refunded));
        assertEq(token.balanceOf(payer), payerBefore + AMOUNT);
        assertEq(token.balanceOf(address(paylink)), 0);
    }

    function testRefundClaimAfterMerchantSilence() public {
        bytes32 id = _createInvoice();
        _pay(id, payer);
        uint256 payerBefore = token.balanceOf(payer);

        vm.prank(payer);
        paylink.requestRefund(id);
        vm.warp(block.timestamp + 2 days + 1);

        vm.prank(payer);
        paylink.claimRefund(id);

        assertEq(uint256(paylink.getInvoice(id).status), uint256(PayLink.Status.Refunded));
        assertEq(token.balanceOf(payer), payerBefore + AMOUNT);
    }

    function testRefundClaimTooEarlyReverts() public {
        bytes32 id = _createInvoice();
        _pay(id, payer);
        vm.prank(payer);
        paylink.requestRefund(id);
        vm.prank(payer);
        vm.expectRevert(PayLink.RefundWindowNotOver.selector);
        paylink.claimRefund(id);
    }

    function testRefundWithoutRequestReverts() public {
        bytes32 id = _createInvoice();
        _pay(id, payer);
        vm.prank(merchant);
        vm.expectRevert(PayLink.RefundNotRequested.selector);
        paylink.approveRefund(id);
    }

    function testDoubleRefundRequestReverts() public {
        bytes32 id = _createInvoice();
        _pay(id, payer);
        vm.prank(payer);
        paylink.requestRefund(id);
        vm.prank(payer);
        vm.expectRevert(PayLink.RefundAlreadyRequested.selector);
        paylink.requestRefund(id);
    }

    // ---------- expiry & cancel ----------

    function testPayAfterDeadlineReverts() public {
        bytes32 id = _createInvoice();
        vm.warp(block.timestamp + 1 days + 1);
        vm.startPrank(payer);
        token.approve(address(paylink), AMOUNT);
        vm.expectRevert(abi.encodeWithSelector(PayLink.InvoiceExpired.selector, id));
        paylink.pay(id);
        vm.stopPrank();
    }

    function testExpireUnpaidInvoice() public {
        bytes32 id = _createInvoice();
        vm.warp(block.timestamp + 1 days + 1);
        paylink.expire(id);
        assertEq(uint256(paylink.getInvoice(id).status), uint256(PayLink.Status.Expired));
        assertFalse(paylink.isPayable(id));
    }

    function testCancelUnpaidInvoice() public {
        bytes32 id = _createInvoice();
        vm.prank(merchant);
        paylink.cancel(id);
        assertEq(uint256(paylink.getInvoice(id).status), uint256(PayLink.Status.Cancelled));

        vm.startPrank(payer);
        token.approve(address(paylink), AMOUNT);
        vm.expectRevert(abi.encodeWithSelector(PayLink.NotOpen.selector, id));
        paylink.pay(id);
        vm.stopPrank();
    }

    function testCancelByStrangerReverts() public {
        bytes32 id = _createInvoice();
        vm.prank(other);
        vm.expectRevert(PayLink.NotCreatorOrPayee.selector);
        paylink.cancel(id);
    }

    function testUnknownInvoiceReverts() public {
        vm.expectRevert(abi.encodeWithSelector(PayLink.UnknownInvoice.selector, bytes32(uint256(123))));
        paylink.getInvoice(bytes32(uint256(123)));
    }
}
