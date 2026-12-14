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
    address internal keeper = makeAddr("keeper");

    function testDeployExecutorProxyAssignsKeeperAsSoleCallerAndBothOwners() public {
        Executor implementation = new Executor(reactor);
        DeployExecutorProxyScript script = new DeployExecutorProxyHarness(deployer);

        DeployExecutorProxyScript.DeploymentData memory data = script.run(address(implementation), keeper);

        assertEq(data.implementation, address(implementation));
        assertEq(data.deployer, deployer);
        assertEq(data.keeper, keeper);
        vm.expectRevert();
        data.executor.callers(1);
        assertEq(data.executor.owner(), keeper);
        assertEq(data.executor.callers(0), keeper);
        assertEq(ProxyAdmin(data.proxyAdmin).owner(), keeper);

        address[] memory callers = new address[](1);
        callers[0] = keeper;
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        data.executor.initialize(deployer, callers);
    }

    function testMainnetEntrypointRequiresChainId1AndReusesMainnetImplementation() public {
        DeployExecutorProxyScript script = new DeployExecutorProxyHarness(deployer);

        vm.chainId(11_155_111);
        vm.expectRevert(DeployExecutorProxyScript.WrongChain.selector);
        script.run(keeper);

        vm.chainId(1);
        Executor impl = new Executor(reactor);
        vm.etch(script.MAINNET_IMPLEMENTATION(), address(impl).code);

        DeployExecutorProxyScript.DeploymentData memory data = script.run(keeper);
        assertEq(data.implementation, script.MAINNET_IMPLEMENTATION());
        assertEq(data.executor.owner(), keeper);
        assertEq(data.executor.callers(0), keeper);
        assertEq(ProxyAdmin(data.proxyAdmin).owner(), keeper);
    }

    function testRejectsInvalidInputs() public {
        Executor implementation = new Executor(reactor);
        DeployExecutorProxyScript script = new DeployExecutorProxyHarness(deployer);

        vm.expectRevert(DeployExecutorProxyScript.InvalidAddress.selector);
        script.run(address(0), keeper);

        vm.expectRevert(DeployExecutorProxyScript.InvalidAddress.selector);
        script.run(address(implementation), address(0));

        vm.expectRevert(DeployExecutorProxyScript.InvalidImplementation.selector);
        script.run(makeAddr("eoa"), keeper);

        script = new DeployExecutorProxyHarness(DEFAULT_SENDER);
        vm.expectRevert(DeployExecutorProxyScript.InvalidDeployer.selector);
        script.run(address(implementation), keeper);
    }
}

contract DeployExecutorProxyHarness is DeployExecutorProxyScript {
    address internal immutable TEST_DEPLOYER;

    constructor(address deployer) {
        TEST_DEPLOYER = deployer;
    }

    function _startBroadcast() internal override {
        vm.startBroadcast(TEST_DEPLOYER);
    }
}
