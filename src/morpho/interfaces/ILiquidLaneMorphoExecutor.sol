// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Symbiotic
pragma solidity ^0.8.28;

import {IMorphoReactor, IMorphoReactorCallback} from "./IMorphoReactor.sol";

import {IExecutor} from "src/interfaces/IExecutor.sol";
import {Signature} from "src/oev/interfaces/IMorpho.sol";

interface ILiquidLaneMorphoExecutor is IMorphoReactorCallback {
    error NotCaller();
    error NotReactor();

    event SetCallers(address[] newCallers);

    function initialize(address owner, address[] calldata initCallers) external;
    function callers(uint256 index) external view returns (address caller);
    /// @notice Fills an order of MorphoReactor: `calls` sell the collateral, which this contract then holds, and all that
    /// they bring is paid out. They must not spend loan tokens that it held before.
    function execute(
        IMorphoReactor.Order calldata order,
        bytes calldata signature,
        Signature calldata authorization,
        IExecutor.Call[] calldata calls
    ) external;
    function setCallers(address[] calldata newCallers) external;
}
