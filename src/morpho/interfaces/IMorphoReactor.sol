// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Symbiotic
pragma solidity ^0.8.28;

import {IMorpho, Id, Signature} from "src/oev/interfaces/IMorpho.sol";

/// @title IMorphoReactor
/// @notice Interface for repaying Morpho Blue loans by selling their collateral.
interface IMorphoReactor {
    error ExpiredOrder();
    error InsufficientOutput();
    error InvalidNonce();
    error InvalidSignature();
    error NotFiller();
    error NotMorpho();
    error NotRepaid();

    /**
     * @notice Emitted when an order is filled.
     * @param orderHash EIP-712 digest that the borrower signed.
     * @param payout Loan token that the sale brought.
     * @param repaid Part of `payout` that repaid the debt. The borrower received the rest.
     */
    event Repay(
        bytes32 indexed orderHash,
        address indexed borrower,
        Id indexed marketId,
        uint256 nonce,
        address filler,
        uint256 payout,
        uint256 repaid
    );
    event InvalidateNonce(address indexed borrower, Id indexed marketId, uint256 nonce);

    /**
     * @notice Sale of loan collateral, signed by the borrower.
     * @param filler Contract that buys the collateral.
     * @param amountIn Collateral to sell.
     * @param amountOut Least payout. It repays the debt first; the borrower gets the rest.
     * @param close Whether the payout must repay the whole debt, and the unsold collateral goes to the borrower. Otherwise
     * the unsold collateral stays in the loan, which must be healthy once `amountOut` alone is repaid.
     * @param nonce `nonces(borrower, marketId)`. Every fill uses it up, so of several open orders for a loan only one is filled.
     */
    struct Order {
        address borrower;
        address filler;
        Id marketId;
        uint256 amountIn;
        uint256 amountOut;
        bool close;
        uint256 nonce;
        uint256 deadline;
    }

    function MORPHO() external view returns (IMorpho);

    function nonces(address borrower, Id marketId) external view returns (uint256);

    /**
     * @notice Fills an order. Only its `filler` can call.
     * @param signature The borrower's EIP-712 signature of `order`.
     * @param authorization The borrower's authorization of this contract on Morpho, signed with the order's deadline.
     * Ignored if it stands already.
     * @param callbackData Passed to the filler's `reactorCallback`.
     */
    function execute(
        Order calldata order,
        bytes calldata signature,
        Signature calldata authorization,
        bytes calldata callbackData
    ) external;

    /// @notice Cancels the caller's open orders for a loan. Reverts if `nonce` is already used up.
    /// @dev Revoking the authorization on Morpho cancels nothing: a signed one can still be submitted until its deadline.
    function invalidateNonce(Id marketId, uint256 nonce) external;
}

/// @title IMorphoReactorCallback
/// @notice What a filler of MorphoReactor implements.
interface IMorphoReactorCallback {
    /// @notice Called once the filler holds the collateral. It must send MorphoReactor the payout in `token`, the loan token.
    function reactorCallback(address token, bytes calldata callbackData) external;
}
