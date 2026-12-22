// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Symbiotic
pragma solidity ^0.8.28;

import {IExecutor} from "src/interfaces/IExecutor.sol";
import {ILiquidLaneMorphoExecutor} from "./interfaces/ILiquidLaneMorphoExecutor.sol";
import {IMorphoReactor} from "./interfaces/IMorphoReactor.sol";
import {Signature} from "src/oev/interfaces/IMorpho.sol";

import {Address} from "@openzeppelin/contracts/utils/Address.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title LiquidLaneMorphoExecutor
/// @notice Solver's contract that fills MorphoReactor orders: it sells the collateral with supplied calls and pays what they bring.
contract LiquidLaneMorphoExecutor is Initializable, OwnableUpgradeable, ILiquidLaneMorphoExecutor {
    using SafeERC20 for IERC20;
    using Address for address;

    address internal immutable REACTOR;
    address[] public callers;

    constructor(address reactor) {
        REACTOR = reactor;
        _disableInitializers();
    }

    function initialize(address owner, address[] calldata initCallers) external initializer {
        __Ownable_init(owner);
        callers = initCallers;
    }

    modifier onlyCaller() {
        if (!_isCaller(msg.sender)) revert NotCaller();
        _;
    }

    /// @inheritdoc ILiquidLaneMorphoExecutor
    function execute(
        IMorphoReactor.Order calldata order,
        bytes calldata signature,
        Signature calldata authorization,
        IExecutor.Call[] calldata calls
    ) external onlyCaller {
        IMorphoReactor(REACTOR).execute(order, signature, authorization, abi.encode(calls));
    }

    function reactorCallback(address token, bytes calldata callbackData) external {
        if (msg.sender != REACTOR) revert NotReactor();

        uint256 balance = IERC20(token).balanceOf(address(this));
        IExecutor.Call[] memory calls = abi.decode(callbackData, (IExecutor.Call[]));
        for (uint256 i; i < calls.length; ++i) {
            calls[i].target.functionCallWithValue(calls[i].data, calls[i].value);
        }
        IERC20(token).safeTransfer(REACTOR, IERC20(token).balanceOf(address(this)) - balance);
    }

    function setCallers(address[] calldata newCallers) public onlyOwner {
        callers = newCallers;
        emit SetCallers(newCallers);
    }

    function _isCaller(address caller) internal view returns (bool) {
        for (uint256 i; i < callers.length; ++i) {
            if (callers[i] == caller) return true;
        }
        return false;
    }

    receive() external payable {}
}
