// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Symbiotic
pragma solidity ^0.8.0;

import {IReactor} from "./IReactor.sol";

/**
 * @title IPermitRelay
 * @notice Interface for submitting a token permit and a Liquid Lane fill in one transaction.
 */
interface IPermitRelay {
    /* ERRORS */

    /**
     * @notice Raised when the order names a different executor.
     */
    error InvalidFiller();

    /**
     * @notice Raised when anyone other than the configured keeper calls the relay.
     */
    error NotCaller();

    /**
     * @notice Raised when the permit fails and the Reactor has insufficient allowance.
     */
    error PermitFailed();

    /**
     * @notice Raised when a required deployment address is zero.
     */
    error ZeroAddress();

    /* FUNCTIONS */

    /**
     * @notice Returns the keeper authorized to submit fills.
     */
    function CALLER() external view returns (address);

    /**
     * @notice Returns the executor that must be named as the order filler.
     */
    function EXECUTOR() external view returns (address);

    /**
     * @notice Returns the Reactor authorized to transfer input tokens.
     */
    function REACTOR() external view returns (address);

    /**
     * @notice Applies an ERC-2612 permit for the exact request amount and deadline, then fills the order.
     * @dev A failed permit is tolerated if the Reactor already has sufficient allowance.
     * @param order Protocol-authorized order binding the swapper, executor and request.
     * @param protocolSignature Protocol signature over the order.
     * @param swapInputs Direct funding legs forwarded to the executor.
     * @param discountSwapInputs Discount-backed funding legs forwarded to the executor.
     * @param executorData Callback instructions forwarded unchanged to the executor.
     * @param v Recovery identifier of the swapper's permit signature.
     * @param r First scalar of the permit signature.
     * @param s Second scalar of the permit signature.
     */
    function fillWithPermit(
        IReactor.Order calldata order,
        bytes calldata protocolSignature,
        IReactor.SwapInput[] calldata swapInputs,
        IReactor.DiscountSwapInput[] calldata discountSwapInputs,
        bytes calldata executorData,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;
}
