// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Symbiotic
pragma solidity 0.8.38;

import {IExecutor} from "./interfaces/IExecutor.sol";
import {IPermitRelay} from "./interfaces/IPermitRelay.sol";
import {IReactor} from "./interfaces/IReactor.sol";

import {IERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title PermitRelay
/// @notice Applies a swapper's token permit immediately before invoking the authorized executor.
contract PermitRelay is IPermitRelay {
    /* IMMUTABLES */

    /// @inheritdoc IPermitRelay
    address public immutable CALLER;

    /// @inheritdoc IPermitRelay
    address public immutable EXECUTOR;

    /// @inheritdoc IPermitRelay
    address public immutable REACTOR;

    /* CONSTRUCTOR */

    constructor(address caller, address executor, address reactor) {
        if (caller == address(0) || executor == address(0) || reactor == address(0)) {
            revert ZeroAddress();
        }

        CALLER = caller;
        EXECUTOR = executor;
        REACTOR = reactor;
    }

    /* PUBLIC FUNCTIONS */

    /// @inheritdoc IPermitRelay
    function fillWithPermit(
        IReactor.Order calldata order,
        bytes calldata protocolSignature,
        IReactor.SwapInput[] calldata swapInputs,
        IReactor.DiscountSwapInput[] calldata discountSwapInputs,
        bytes memory executorData,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) public {
        if (CALLER != msg.sender) {
            revert NotCaller();
        }
        if (order.filler != EXECUTOR) {
            revert InvalidFiller();
        }

        IReactor.Request calldata request = order.request;
        try IERC20Permit(request.tokenIn).permit(order.swapper, REACTOR, request.amountIn, request.deadline, v, r, s) {}
        catch {
            // Anyone can submit a permit first. Reactor still checks both signatures and the order nonce.
            if (IERC20(request.tokenIn).allowance(order.swapper, REACTOR) < request.amountIn) {
                revert PermitFailed();
            }
        }

        IExecutor(EXECUTOR).fill(order, protocolSignature, swapInputs, discountSwapInputs, executorData);
    }
}
