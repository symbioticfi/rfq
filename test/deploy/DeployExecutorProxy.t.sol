// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Symbiotic
pragma solidity ^0.8.28;

import {Executor} from "../../src/Executor.sol";
import {DeployExecutorProxyScript} from "../../script/DeployExecutorProxy.s.sol";

import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {Test} from "forge-std/Test.sol";

contract DeployExecutorProxyTest is Test {
    address internal reactor = makeAddr("reactor");
    address internal deployer = makeAddr("deployer");
    address internal caller = makeAddr("caller");

    function testDeployExecutorProxyAssignsDeployerAsOwnerAndProxyAdminOwner() public {
        Executor implementation = new Executor(reactor);
        DeployExecutorProxyHarness harness = new DeployExecutorProxyHarness(deployer);

        DeployExecutorProxyScript.DeploymentData memory data = harness.run(address(implementation), caller);

        assertEq(data.implementation, address(implementation));
        assertEq(data.deployer, deployer);
        assertEq(data.executor.owner(), deployer);
        assertEq(data.executor.callers(0), caller);
        assertEq(ProxyAdmin(data.proxyAdmin).owner(), deployer);

        address[] memory callers = new address[](1);
        callers[0] = caller;
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        data.executor.initialize(deployer, callers);
    }

    function testMainnetEntrypointRequiresChainId1AndReusesMainnetImplementation() public {
        DeployExecutorProxyHarness harness = new DeployExecutorProxyHarness(deployer);

        vm.chainId(11_155_111);
        vm.expectRevert(DeployExecutorProxyScript.WrongChain.selector);
        harness.run(caller);

        vm.chainId(1);
        Executor impl = new Executor(reactor);
        vm.etch(harness.MAINNET_IMPLEMENTATION(), address(impl).code);

        DeployExecutorProxyScript.DeploymentData memory data = harness.run(caller);
        assertEq(data.implementation, harness.MAINNET_IMPLEMENTATION());
        assertEq(data.executor.owner(), deployer);
        assertEq(data.executor.callers(0), caller);
        assertEq(ProxyAdmin(data.proxyAdmin).owner(), deployer);
    }

    function testRejectsInvalidInputs() public {
        Executor implementation = new Executor(reactor);
        DeployExecutorProxyHarness harness = new DeployExecutorProxyHarness(deployer);

        vm.expectRevert(DeployExecutorProxyScript.InvalidAddress.selector);
        harness.run(address(0), caller);

        vm.expectRevert(DeployExecutorProxyScript.InvalidAddress.selector);
        harness.run(address(implementation), address(0));

        vm.expectRevert(DeployExecutorProxyScript.InvalidImplementation.selector);
        harness.run(makeAddr("eoa"), caller);

        DeployExecutorProxyHarness defaultSenderHarness = new DeployExecutorProxyHarness(DEFAULT_SENDER);
        vm.expectRevert(DeployExecutorProxyScript.InvalidDeployer.selector);
        defaultSenderHarness.run(address(implementation), caller);
    }
}

contract DeployExecutorProxyHarness is DeployExecutorProxyScript {
    address internal immutable TEST_DEPLOYER;

    constructor(address deployer_) {
        TEST_DEPLOYER = deployer_;
    }

    function _startBroadcast() internal override {}

    function _stopBroadcast() internal override {}

    function _broadcastSender() internal view override returns (address) {
        return TEST_DEPLOYER;
    }
}
