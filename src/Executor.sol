// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Symbiotic
pragma solidity ^0.8.28;

import {IExecutor} from "./interfaces/IExecutor.sol";
import {IReactor, NATIVE} from "./interfaces/IReactor.sol";

import {Address} from "@openzeppelin/contracts/utils/Address.sol";
import {IERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @notice Permit extension for input tokens that accept opaque wallet signatures.
interface IERC20PermitBytes {
    function permit(address owner, address spender, uint256 value, uint256 deadline, bytes calldata signature) external;
}

/// @title Executor
/// @notice Caller-gated executor that forwards fills into Reactor and handles execution callbacks.
/// @dev Deployed behind a transparent proxy; the Reactor address is immutable in the implementation
/// while ownership and the caller list live in proxy storage set by {initialize}.
contract Executor is Initializable, OwnableUpgradeable, IExecutor {
    using Address for address payable;
    using SafeERC20 for IERC20;
    using Address for address;

    /* IMMUTABLES */

    /// @inheritdoc IExecutor
    address public immutable REACTOR;

    /* STATE VARIABLES */

    /// @dev Callers that are allowed to fill orders.
    address[] public callers;

    /* CONSTRUCTOR */

    constructor(address reactor) {
        REACTOR = reactor;
        _disableInitializers();
    }

    /// @inheritdoc IExecutor
    function initialize(address owner, address[] calldata initCallers) external initializer {
        __Ownable_init(owner);

        callers = initCallers;
    }

    /* MODIFIERS */

    /// @dev Reverts unless the caller is in the allowed caller list.
    modifier onlyCaller() {
        if (!_isCaller(msg.sender)) {
            revert NotCaller();
        }

        _;
    }

    /* PUBLIC FUNCTIONS (CALLER) */

    /// @inheritdoc IExecutor
    function fill(
        IReactor.Order calldata order,
        bytes calldata protocolSignature,
        IReactor.SwapInput[] calldata swapInputs,
        IReactor.DiscountSwapInput[] calldata discountSwapInputs,
        bytes calldata executorData
    ) public onlyCaller {
        IReactor(REACTOR).fill(order, protocolSignature, swapInputs, discountSwapInputs, executorData);
    }

    /// @inheritdoc IExecutor
    function fillWithPermit(
        IReactor.Order calldata order,
        bytes calldata protocolSignature,
        IReactor.SwapInput[] calldata swapInputs,
        IReactor.DiscountSwapInput[] calldata discountSwapInputs,
        bytes memory executorData,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) public onlyCaller {
        IReactor.Request calldata request = order.request;
        // Anyone can submit the permit first. Reactor still checks the allowance on every transfer.
        try IERC20Permit(request.tokenIn).permit(order.swapper, REACTOR, request.amountIn, request.deadline, v, r, s) {}
            catch {}

        IReactor(REACTOR).fill(order, protocolSignature, swapInputs, discountSwapInputs, executorData);
    }

    /// @inheritdoc IExecutor
    function fillWithPermitBytes(
        IReactor.Order calldata order,
        bytes calldata protocolSignature,
        IReactor.SwapInput[] calldata swapInputs,
        IReactor.DiscountSwapInput[] calldata discountSwapInputs,
        bytes calldata executorData,
        bytes calldata permitSignature
    ) public onlyCaller {
        IReactor.Request calldata request = order.request;
        // An ERC-1271 wallet can approve a digest onchain and return an empty signature.
        try IERC20PermitBytes(request.tokenIn)
            .permit(order.swapper, REACTOR, request.amountIn, request.deadline, permitSignature) {}
            catch {}

        IReactor(REACTOR).fill(order, protocolSignature, swapInputs, discountSwapInputs, executorData);
    }

    /// @inheritdoc IExecutor
    function execute(
        IReactor.Order calldata order,
        IReactor.SwapInput[] calldata,
        IReactor.DiscountSwapInput[] calldata,
        bytes calldata executorData
    ) public {
        if (REACTOR != msg.sender) {
            revert NotReactor();
        }

        Call[] memory calls = abi.decode(executorData, (Call[]));
        for (uint256 i; i < calls.length; ++i) {
            calls[i].target.functionCallWithValue(calls[i].data, calls[i].value);
        }

        for (uint256 i; i < order.outputs.length; ++i) {
            address token = order.outputs[i].token;
            if (token != NATIVE && IERC20(token).allowance(address(this), REACTOR) < type(uint256).max) {
                IERC20(token).forceApprove(REACTOR, type(uint256).max);
            }
        }

        uint256 balance = address(this).balance;
        if (balance > 0) {
            payable(REACTOR).sendValue(balance);
        }
    }

    /* PUBLIC FUNCTIONS (OWNER) */

    /// @inheritdoc IExecutor
    function setCallers(address[] calldata newCallers) public onlyOwner {
        callers = newCallers;

        emit SetCallers(newCallers);
    }

    /* INTERNAL FUNCTIONS */

    /// @dev Returns whether `caller` can invoke the fill entrypoint.
    function _isCaller(address caller) internal view returns (bool) {
        for (uint256 i; i < callers.length; ++i) {
            if (callers[i] == caller) return true;
        }
        return false;
    }

    /* RECEIVE FUNCTION */

    /// @dev Accepts native asset used for downstream output delivery or refunds.
    receive() external payable {}
}
