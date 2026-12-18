// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Symbiotic
pragma solidity ^0.8.0;

import {IReactor} from "./IReactor.sol";

/**
 * @title IExecutor
 * @notice Interface for caller-gated executor contracts used by the Reactor.
 */
interface IExecutor {
    /* ERRORS */

    /**
     * @notice Raised when the caller is not in the allowed caller list.
     */
    error NotCaller();

    /**
     * @notice Raised when the caller is not the Reactor.
     */
    error NotReactor();

    /* STRUCTS */

    /**
     * @notice Generic executor call instruction.
     * @param target Call target.
     * @param value Native value forwarded with the call.
     * @param data Calldata forwarded to the target.
     */
    struct Call {
        address target;
        uint256 value;
        bytes data;
    }

    /* EVENTS */

    /**
     * @notice Emitted when the allowed caller list is replaced.
     * @param newCallers Addresses allowed to call the fill entrypoints.
     */
    event SetCallers(address[] newCallers);

    /* FUNCTIONS */

    /**
     * @notice Initializes the proxy with its owner and allowed caller list.
     * @param owner Owner authorized to manage the caller list.
     * @param initCallers Initial addresses allowed to call the fill entrypoints.
     */
    function initialize(address owner, address[] calldata initCallers) external;

    /**
     * @notice Returns the Reactor authorized to pull inputs and trigger execution callbacks.
     * @return Reactor address.
     */
    function REACTOR() external view returns (address);

    /**
     * @notice Returns an allowed caller by index.
     * @param index Caller index.
     * @return caller Caller address.
     */
    function callers(uint256 index) external view returns (address caller);

    /**
     * @notice Caller-gated entrypoint that forwards direct and discount-backed legs into Reactor.
     * @param order Protocol-authorized order.
     * @param protocolSignature Protocol signature over the order.
     * @param swapInputs Permissioned adapter or connector inputs.
     * @param discountSwapInputs Discount-backed adapter or connector inputs.
     * @param executorData ABI-encoded Call[] containing all swaps, recipe executions and subsequent calls in order.
     */
    function fill(
        IReactor.Order calldata order,
        bytes calldata protocolSignature,
        IReactor.SwapInput[] calldata swapInputs,
        IReactor.DiscountSwapInput[] calldata discountSwapInputs,
        bytes calldata executorData
    ) external;

    /**
     * @notice Attempts an ERC-2612 permit for the exact input amount before forwarding the fill to Reactor.
     * @dev The permit uses the order deadline. An existing allowance can cover a failed permit.
     * @param order Protocol-authorized order.
     * @param protocolSignature Protocol signature over the order.
     * @param swapInputs Permissioned adapter or connector inputs.
     * @param discountSwapInputs Discount-backed adapter or connector inputs.
     * @param executorData ABI-encoded Call[] to execute during the Reactor callback.
     * @param v Recovery identifier of the permit signature.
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

    /**
     * @notice Attempts an ERC-2612 permit for the maximum uint256 allowance before forwarding the fill to Reactor.
     * @dev The order deadline limits permit submission. Unused allowance can persist after the deadline.
     *      An existing allowance can cover a failed permit.
     * @param order Protocol-authorized order.
     * @param protocolSignature Protocol signature over the order.
     * @param swapInputs Permissioned adapter or connector inputs.
     * @param discountSwapInputs Discount-backed adapter or connector inputs.
     * @param executorData ABI-encoded Call[] to execute during the Reactor callback.
     * @param v Recovery identifier of the permit signature.
     * @param r First scalar of the permit signature.
     * @param s Second scalar of the permit signature.
     */
    function fillWithFullPermit(
        IReactor.Order calldata order,
        bytes calldata protocolSignature,
        IReactor.SwapInput[] calldata swapInputs,
        IReactor.DiscountSwapInput[] calldata discountSwapInputs,
        bytes calldata executorData,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;

    /**
     * @notice Executes the caller-supplied calls during the Reactor callback.
     * @param order Protocol-authorized order.
     * @param swapInputs Funding inputs forwarded by Reactor; execution is defined by executorData.
     * @param discountSwapInputs Discount-backed funding inputs; execution is defined by executorData.
     * @param executorData ABI-encoded Call[] containing all swaps, recipe executions and subsequent calls in order.
     */
    function execute(
        IReactor.Order calldata order,
        IReactor.SwapInput[] calldata swapInputs,
        IReactor.DiscountSwapInput[] calldata discountSwapInputs,
        bytes calldata executorData
    ) external;

    /**
     * @notice Replaces the allowed caller list.
     * @param newCallers Addresses allowed to call the fill entrypoints.
     */
    function setCallers(address[] calldata newCallers) external;
}
