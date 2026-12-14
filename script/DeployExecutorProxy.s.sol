// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Script, console2} from "forge-std/Script.sol";

import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {TransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";

import {Executor} from "../src/Executor.sol";

/// @title DeployExecutorProxyScript
/// @notice Deploys a TransparentUpgradeableProxy for an existing Executor implementation,
///         assigning both Executor ownership and ProxyAdmin ownership to the broadcasting deployer.
contract DeployExecutorProxyScript is Script {
    address public constant MAINNET_IMPLEMENTATION = 0xcbB2306faA91135a48AFb589Ed9A1795bc593F7D;
    bytes32 internal constant IMPLEMENTATION_SLOT = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;
    bytes32 internal constant ADMIN_SLOT = 0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103;

    error InvalidAddress();
    error InvalidDeployer();
    error InvalidImplementation();
    error WrongChain();

    struct DeploymentData {
        Executor executor;
        address implementation;
        address proxyAdmin;
        address deployer;
        address caller;
    }

    /// @notice Deploy an Executor proxy on Ethereum mainnet using the shared mainnet implementation.
    ///         Both Executor owner and ProxyAdmin owner are set to the broadcasting deployer.
    function run(address caller) public returns (DeploymentData memory data) {
        if (block.chainid != 1) revert WrongChain();
        data = run(MAINNET_IMPLEMENTATION, caller);
    }

    /// @notice Deploy an Executor proxy for an existing implementation.
    ///         Both Executor owner and ProxyAdmin owner are set to the broadcasting deployer.
    function run(address implementation, address caller) public returns (DeploymentData memory data) {
        if (implementation == address(0) || caller == address(0)) revert InvalidAddress();
        if (implementation.code.length == 0) revert InvalidImplementation();

        address[] memory callers = new address[](1);
        callers[0] = caller;

        _startBroadcast();
        address deployer = _broadcastSender();
        if (deployer == address(0) || deployer == DEFAULT_SENDER) revert InvalidDeployer();

        TransparentUpgradeableProxy proxy = new TransparentUpgradeableProxy(
            implementation, deployer, abi.encodeCall(Executor.initialize, (deployer, callers))
        );
        _stopBroadcast();

        address proxyAdmin = address(uint160(uint256(vm.load(address(proxy), ADMIN_SLOT))));
        address storedImplementation = address(uint160(uint256(vm.load(address(proxy), IMPLEMENTATION_SLOT))));

        data = DeploymentData({
            executor: Executor(payable(address(proxy))),
            implementation: implementation,
            proxyAdmin: proxyAdmin,
            deployer: deployer,
            caller: caller
        });

        assert(storedImplementation == implementation);
        assert(data.executor.owner() == deployer);
        assert(data.executor.callers(0) == caller);
        assert(ProxyAdmin(proxyAdmin).owner() == deployer);

        console2.log("Deployed RFQ Executor Proxy");
        console2.log("  executor:        ", address(data.executor));
        console2.log("  implementation:  ", data.implementation);
        console2.log("  proxyAdmin:      ", data.proxyAdmin);
        console2.log("  owner/admin:     ", data.deployer);
        console2.log("  caller:          ", data.caller);
    }

    function _startBroadcast() internal virtual {
        vm.startBroadcast();
    }

    function _stopBroadcast() internal virtual {
        vm.stopBroadcast();
    }

    function _broadcastSender() internal view virtual returns (address sender_) {
        (, sender_,) = vm.readCallers();
    }
}
