// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Symbiotic
pragma solidity ^0.8.28;

import {CALL_TYPEHASH, EXECUTE_TYPEHASH, IExecutor} from "./interfaces/IExecutor.sol";
import {IReactor, NATIVE} from "./interfaces/IReactor.sol";

import {Address} from "@openzeppelin/contracts/utils/Address.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {IERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title Executor
/// @notice Caller-gated executor that forwards fills into Reactor and handles execution callbacks.
/// @dev Deployed behind a transparent proxy; the Reactor address is immutable in the implementation
/// while ownership and the caller list live in proxy storage set by {initialize}.
contract Executor is Initializable, OwnableUpgradeable, IExecutor {
    using Address for address payable;
    using SafeERC20 for IERC20;
    using Address for address;

    /* CONSTANTS */

    bytes32 internal constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");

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
    function executeWithSignature(Call[] calldata calls, uint256 deadline, bytes calldata signature) public {
        if (block.timestamp > deadline) {
            revert ExpiredSignature();
        }
        if (!_isCaller(ECDSA.recover(_hashTypedData(_hashExecute(calls, deadline)), signature))) {
            revert NotCaller();
        }

        _execute(calls);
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

        _execute(abi.decode(executorData, (Call[])));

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

    /// @dev Executes `calls` in order and reverts if any of them fails.
    function _execute(Call[] memory calls) internal {
        for (uint256 i; i < calls.length; ++i) {
            calls[i].target.functionCallWithValue(calls[i].data, calls[i].value);
        }
    }

    /// @dev Hashes a call list according to the Executor EIP-712 schema.
    function _hashExecute(Call[] calldata calls, uint256 deadline) internal pure returns (bytes32) {
        bytes32[] memory callHashes = new bytes32[](calls.length);
        for (uint256 i; i < calls.length; ++i) {
            callHashes[i] =
                keccak256(abi.encode(CALL_TYPEHASH, calls[i].target, calls[i].value, keccak256(calls[i].data)));
        }
        return keccak256(abi.encode(EXECUTE_TYPEHASH, keccak256(abi.encodePacked(callHashes)), deadline));
    }

    /// @dev Returns the EIP-712 digest. OpenZeppelin's EIP712 would move `callers` in the storage of live proxies.
    function _hashTypedData(bytes32 structHash) internal view returns (bytes32) {
        bytes32 domainSeparator =
            keccak256(abi.encode(DOMAIN_TYPEHASH, keccak256("Executor"), keccak256("1"), block.chainid, address(this)));
        return MessageHashUtils.toTypedDataHash(domainSeparator, structHash);
    }

    /* RECEIVE FUNCTION */

    /// @dev Accepts native asset used for downstream output delivery or refunds.
    receive() external payable {}
}
