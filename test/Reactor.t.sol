// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Symbiotic
pragma solidity ^0.8.28;

import {IRecipeExecutor} from "test/interfaces/IRecipeExecutor.sol";
import {
    MockRecipeExecutor,
    MockRecipeAccount,
    MockRecipeOutputExecutor,
    RecipeRouteBuilder
} from "test/mocks/MockRecipeExecutor.sol";

import {Executor, IERC20PermitBytes} from "../src/Executor.sol";
import {ExecutorCalls} from "./utils/ExecutorCalls.sol";
import {Reactor} from "../src/Reactor.sol";
import {IExecutor} from "../src/interfaces/IExecutor.sol";
import {ILiquidLaneAdapter} from "../src/interfaces/ILiquidLaneAdapter.sol";
import {IReactor, NATIVE, ORDER_TYPEHASH, OUTPUT_TYPEHASH, REQUEST_TYPEHASH} from "../src/interfaces/IReactor.sol";

import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {IERC1271} from "@openzeppelin/contracts/interfaces/IERC1271.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {TransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {
    AccessManagerUpgradeable
} from "@openzeppelin/contracts-upgradeable/access/manager/AccessManagerUpgradeable.sol";
import {IAccessManager} from "@openzeppelin/contracts/access/manager/IAccessManager.sol";

import {Test} from "forge-std/Test.sol";

contract ReactorTest is Test {
    struct PermitFill {
        MockPermitToken token;
        IReactor.Order order;
        uint8 v;
        bytes32 r;
        bytes32 s;
    }

    bytes32 internal constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    uint256 internal constant NEW_PROTOCOL_PRIVATE_KEY = 0xB0B;
    uint256 internal constant PROTOCOL_PRIVATE_KEY = 0xA11CE;
    uint256 internal constant SWAPPER_PRIVATE_KEY = 0xBEEF;
    uint256 internal constant COSIGNER_PRIVATE_KEY = 0xC0DE;

    address internal filler = makeAddr("filler");
    address internal newProtocol = vm.addr(NEW_PROTOCOL_PRIVATE_KEY);
    address internal protocol = vm.addr(PROTOCOL_PRIVATE_KEY);
    address internal referrer = makeAddr("referrer");
    address internal swapper = vm.addr(SWAPPER_PRIVATE_KEY);
    address internal vault0 = makeAddr("vault0");
    address internal vault1 = makeAddr("vault1");
    address internal vault0Account = makeAddr("vault0Account");
    address internal vault1Account = makeAddr("vault1Account");
    address internal proxyAdminOwner = makeAddr("proxyAdminOwner");

    MockAdapter internal adapter;
    MockAdapter internal secondaryAdapter;
    MockAdapterFactory internal adapterFactory;
    MockCallTarget internal callTarget;
    MockERC20 internal outputToken;
    MockERC20 internal rwa;
    Executor internal executor;
    Reactor internal reactor;

    function setUp() public {
        adapter = new MockAdapter();
        secondaryAdapter = new MockAdapter();
        adapterFactory = new MockAdapterFactory();
        adapterFactory.setEntity(address(adapter), true);
        adapterFactory.setEntity(address(secondaryAdapter), true);
        callTarget = new MockCallTarget();
        reactor = new Reactor(address(adapterFactory));
        executor = _deployExecutor(address(reactor), address(this), _callers(filler));

        rwa = new MockERC20("RWA", "RWA");
        outputToken = new MockERC20("USD", "USD");

        adapter.setAccount(vault0, address(rwa), vault0Account);
        secondaryAdapter.setAccount(vault1, address(rwa), vault1Account);

        rwa.mint(swapper, 100 ether);
        vm.prank(swapper);
        rwa.approve(address(reactor), type(uint256).max);
    }

    function testFillTransfersRwaIntoAccountsAndDeliversOutputs() public {
        outputToken.mint(address(executor), 10 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](2);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 7 ether, recipient: swapper});
        outputs[1] = IReactor.Output({token: address(outputToken), amount: 3 ether, recipient: referrer});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 10 ether, 10 ether);

        IReactor.Order memory order = _order(outputs, 10 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(rwa.balanceOf(vault0Account), 10 ether);
        assertEq(rwa.balanceOf(vault1Account), 0);
        assertEq(outputToken.balanceOf(swapper), 7 ether);
        assertEq(outputToken.balanceOf(referrer), 3 ether);
        assertEq(rwa.balanceOf(address(reactor)), 0);
        assertEq(rwa.balanceOf(address(adapter)), 0);
        assertEq(adapter.swapCount(), 1);
        assertEq(adapter.signedSwapCount(), 0);
    }

    function testFillTransfersRwaIntoMultipleAccountsAndDeliversOutputs() public {
        outputToken.mint(address(executor), 10 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 10 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput[] memory swapInputs = new IReactor.SwapInput[](2);
        swapInputs[0] = _swapInput(vault0, 4 ether, 4 ether);
        swapInputs[1] = _swapInput(address(secondaryAdapter), vault1, 6 ether, 6 ether);

        IReactor.Order memory order = _order(outputs, 10 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swapInputs, abi.encode(calls));

        assertEq(rwa.balanceOf(vault0Account), 4 ether);
        assertEq(rwa.balanceOf(vault1Account), 6 ether);
        assertEq(outputToken.balanceOf(swapper), 10 ether);
        assertEq(adapter.swapCount(), 1);
        assertEq(secondaryAdapter.swapCount(), 1);
    }

    function testFillRoutesSwapInputsToTheirAdapters() public {
        outputToken.mint(address(executor), 10 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 10 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput[] memory swapInputs = new IReactor.SwapInput[](2);
        swapInputs[0] = _swapInput(address(adapter), vault0, 4 ether, 4 ether);
        swapInputs[1] = _swapInput(address(secondaryAdapter), vault1, 6 ether, 6 ether);

        IReactor.Order memory order = _order(outputs, 10 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swapInputs, abi.encode(calls));

        assertEq(rwa.balanceOf(vault0Account), 4 ether);
        assertEq(rwa.balanceOf(vault1Account), 6 ether);
        assertEq(outputToken.balanceOf(swapper), 10 ether);
        assertEq(adapter.swapCount(), 1);
        assertEq(secondaryAdapter.swapCount(), 1);
        assertEq(rwa.balanceOf(address(adapter)), 0);
        assertEq(rwa.balanceOf(address(secondaryAdapter)), 0);
    }

    function testFillRevertsIfOutputsAreNotSatisfied() public {
        outputToken.mint(address(executor), 4 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, address(executor), 4 ether, 5 ether)
        );
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(rwa.balanceOf(vault0Account), 0);
        assertEq(outputToken.balanceOf(swapper), 0);
    }

    function testFillRevertsIfOrderOutputsMissRequestOutput() public {
        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        order.outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: referrer});
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert(IReactor.InvalidOutput.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(rwa.balanceOf(vault0Account), 0);
        assertEq(outputToken.balanceOf(swapper), 0);
        assertEq(outputToken.balanceOf(referrer), 0);
    }

    function testFillRevertsIfOrderOutputAmountIsLessThanRequestOutput() public {
        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        IReactor.Output[] memory orderOutputs = new IReactor.Output[](1);
        orderOutputs[0] = IReactor.Output({token: address(outputToken), amount: 4 ether, recipient: swapper});
        order.outputs = orderOutputs;
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert(IReactor.InvalidOutput.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(rwa.balanceOf(vault0Account), 0);
        assertEq(outputToken.balanceOf(swapper), 0);
    }

    function testFillRevertsIfOrderOutputsLengthDoesNotMatchRequestOutputs() public {
        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        IReactor.Output[] memory orderOutputs = new IReactor.Output[](2);
        orderOutputs[0] = IReactor.Output({token: address(outputToken), amount: 6 ether, recipient: swapper});
        orderOutputs[1] = IReactor.Output({token: address(outputToken), amount: 1 ether, recipient: referrer});
        order.outputs = orderOutputs;
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert(IReactor.InvalidOutput.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(rwa.balanceOf(vault0Account), 0);
        assertEq(outputToken.balanceOf(swapper), 0);
    }

    function testFillDeliversHigherOrderOutputsThatMeetRequestMinimums() public {
        outputToken.mint(address(executor), 6 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        IReactor.Output[] memory orderOutputs = new IReactor.Output[](1);
        orderOutputs[0] = IReactor.Output({token: address(outputToken), amount: 6 ether, recipient: swapper});
        order.outputs = orderOutputs;
        bytes memory protocolSignature = _signOrder(order);

        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(rwa.balanceOf(vault0Account), 5 ether);
        assertEq(outputToken.balanceOf(swapper), 6 ether);
    }

    function testExecutorRequiresCaller() public {
        Reactor customReactor = new Reactor(address(adapterFactory));
        Executor lockedExecutor = _deployExecutor(address(customReactor), address(this), new address[](0));

        outputToken.mint(address(lockedExecutor), 5 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether, address(lockedExecutor), customReactor);
        bytes memory protocolSignature = _signOrder(order, customReactor);

        vm.expectRevert(IExecutor.NotCaller.selector);
        vm.prank(filler);
        ExecutorCalls.fill(lockedExecutor, order, protocolSignature, swap, abi.encode(calls));

        lockedExecutor.setCallers(_callers(filler));
        vm.prank(swapper);
        rwa.approve(address(customReactor), type(uint256).max);

        vm.prank(filler);
        ExecutorCalls.fill(lockedExecutor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(outputToken.balanceOf(swapper), 5 ether);
        assertEq(rwa.balanceOf(vault0Account), 5 ether);
        assertEq(adapter.swapCount(), 1);
        assertEq(adapter.signedSwapCount(), 0);
    }

    function testExecutorInitializeSetsOwnerAndCallers() public view {
        assertEq(executor.owner(), address(this));
        assertEq(executor.callers(0), filler);
    }

    function testExecutorInitializeCannotBeCalledTwice() public {
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        executor.initialize(makeAddr("intruder"), _callers(filler));
    }

    function testExecutorImplementationInitializerIsDisabled() public {
        Executor impl = new Executor(address(reactor));

        vm.expectRevert(Initializable.InvalidInitialization.selector);
        impl.initialize(makeAddr("intruder"), _callers(filler));
    }

    function testFillRevertsIfExecutorDoesNotMatchOrderFiller() public {
        Executor otherExecutor = _deployExecutor(address(reactor), address(this), _callers(filler));

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);
        IReactor.Order memory order = _order(outputs, 5 ether, address(otherExecutor));
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert(IReactor.InvalidFiller.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));
    }

    function testFillTransfersNativeOutputs() public {
        vm.deal(address(executor), 2 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: NATIVE, amount: 2 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);
        uint256 balanceBefore = swapper.balance;

        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(swapper.balance, balanceBefore + 2 ether);
        assertEq(address(executor).balance, 0);
        assertEq(address(reactor).balance, 0);
        assertEq(rwa.balanceOf(vault0Account), 5 ether);
    }

    function testFillRefundsNativeSurplusToExecutor() public {
        vm.deal(address(executor), 3 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: NATIVE, amount: 2 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);
        uint256 balanceBefore = swapper.balance;

        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(swapper.balance, balanceBefore + 2 ether);
        assertEq(address(executor).balance, 1 ether);
        assertEq(address(reactor).balance, 0);
    }

    function testFillRevertsIfNativeRecipientReentersFill() public {
        ReentrantNativeRecipient recipient = new ReentrantNativeRecipient(reactor);
        vm.deal(address(executor), 3 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: NATIVE, amount: 2 ether, recipient: address(recipient)});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);

        IReactor.Output[] memory reentrantOutputs = new IReactor.Output[](0);
        IReactor.Order memory reentrantOrder = _order(reentrantOutputs, 0, address(recipient));
        reentrantOrder.request.nonce = 2;
        reentrantOrder.swapperSignature = _signRequest(reentrantOrder.request);
        recipient.setReentry(
            abi.encodeCall(
                IReactorFullFill.fill,
                (
                    reentrantOrder,
                    _signOrder(reentrantOrder),
                    new IReactor.SwapInput[](0),
                    new IReactor.DiscountSwapInput[](0),
                    abi.encode(calls)
                )
            )
        );

        vm.expectRevert(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(address(recipient).balance, 0);
        assertEq(address(executor).balance, 3 ether);
        assertEq(address(reactor).balance, 0);
    }

    function testFillEmitsFillEvent() public {
        outputToken.mint(address(executor), 5 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.expectEmit(false, false, false, true, address(reactor));
        emit IReactor.Fill(order);

        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));
    }

    function testFillKeepsMaxApproval() public {
        MockApprovalERC20 approvalToken = new MockApprovalERC20("USD", "USD");
        approvalToken.mint(address(executor), 10 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(approvalToken), amount: 5 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(approvalToken.allowance(address(executor), address(reactor)), type(uint256).max);
        assertEq(approvalToken.approveCalls(), 1);

        order.request.nonce = 2;
        order.swapperSignature = _signRequest(order.request);
        protocolSignature = _signOrder(order);

        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(approvalToken.allowance(address(executor), address(reactor)), type(uint256).max);
        assertEq(approvalToken.approveCalls(), 1);
        assertEq(approvalToken.balanceOf(swapper), 10 ether);
    }

    function testFillApprovesMultipleOutputTokens() public {
        MockApprovalERC20 firstToken = new MockApprovalERC20("USD1", "USD1");
        MockApprovalERC20 secondToken = new MockApprovalERC20("USD2", "USD2");
        firstToken.mint(address(executor), 5 ether);
        secondToken.mint(address(executor), 7 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](2);
        outputs[0] = IReactor.Output({token: address(firstToken), amount: 5 ether, recipient: swapper});
        outputs[1] = IReactor.Output({token: address(secondToken), amount: 7 ether, recipient: referrer});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 12 ether, 12 ether);

        IReactor.Order memory order = _order(outputs, 12 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(firstToken.allowance(address(executor), address(reactor)), type(uint256).max);
        assertEq(secondToken.allowance(address(executor), address(reactor)), type(uint256).max);
        assertEq(firstToken.approveCalls(), 1);
        assertEq(secondToken.approveCalls(), 1);
        assertEq(firstToken.balanceOf(swapper), 5 ether);
        assertEq(secondToken.balanceOf(referrer), 7 ether);
    }

    function testFillUsesRequestProtocol() public {
        outputToken.mint(address(executor), 5 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory oldProtocolSignature = _signOrder(order);

        order.request.protocol = newProtocol;

        vm.startPrank(filler);
        vm.expectRevert(IReactor.InvalidProtocolSignature.selector);
        ExecutorCalls.fill(executor, order, oldProtocolSignature, swap, abi.encode(calls));

        order.swapperSignature = _signRequest(order.request);
        ExecutorCalls.fill(
            executor, order, _signOrder(order, reactor, NEW_PROTOCOL_PRIVATE_KEY), swap, abi.encode(calls)
        );
        vm.stopPrank();

        assertEq(outputToken.balanceOf(swapper), 5 ether);
    }

    function testFillRejectsSignatureAfterOutputMutation() public {
        outputToken.mint(address(executor), 6 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);

        order.request.outputs[0].amount = 6 ether;

        vm.expectRevert(IReactor.InvalidProtocolSignature.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));
    }

    function testFillRejectsInvalidSwapperRequestSignature() public {
        IReactor.Output[] memory outputs = new IReactor.Output[](0);
        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        order.swapperSignature = _signRequest(order.request, reactor, NEW_PROTOCOL_PRIVATE_KEY);
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert(IReactor.InvalidProtocolSignature.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));
    }

    function testFillRevertsIfSwapperHasNotApprovedReactor() public {
        vm.prank(swapper);
        rwa.approve(address(reactor), 0);

        IReactor.Output[] memory outputs = new IReactor.Output[](0);
        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, address(reactor), 0, 5 ether)
        );
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(rwa.balanceOf(vault0Account), 0);
        assertEq(adapter.swapCount(), 0);
    }

    function testFillRevertsIfRequestIsExpired() public {
        IReactor.Output[] memory outputs = new IReactor.Output[](0);
        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        order.request.deadline = block.timestamp + 1;
        order.swapperSignature = _signRequest(order.request);
        bytes memory protocolSignature = _signOrder(order);

        vm.warp(order.request.deadline + 1);

        vm.expectRevert(IReactor.ExpiredRequest.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(rwa.balanceOf(vault0Account), 0);
    }

    function testFillRevertsIfRequestNonceAlreadyUsed() public {
        outputToken.mint(address(executor), 10 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        vm.expectRevert(IReactor.NonceUsed.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(IReactor(address(reactor)).isUsedNonce(swapper, order.request.nonce), true);
        assertEq(rwa.balanceOf(vault0Account), 5 ether);
        assertEq(outputToken.balanceOf(swapper), 5 ether);
    }

    function testFillRevertsIfRequestNonceWasInvalidated() public {
        outputToken.mint(address(executor), 5 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.expectEmit(true, false, false, true, address(reactor));
        emit IReactor.InvalidateNonce(swapper, order.request.nonce);

        vm.prank(swapper);
        reactor.invalidateNonce(order.request.nonce);

        assertEq(IReactor(address(reactor)).isUsedNonce(swapper, order.request.nonce), true);
        assertEq(IReactor(address(reactor)).isUsedNonce(filler, order.request.nonce), false);

        vm.expectRevert(IReactor.NonceUsed.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(rwa.balanceOf(vault0Account), 0);
        assertEq(outputToken.balanceOf(swapper), 0);
    }

    function testFillRevertsIfSwapInputsDoNotMatchOrderAmountIn() public {
        IReactor.Output[] memory outputs = new IReactor.Output[](0);
        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput[] memory swapInputs = new IReactor.SwapInput[](2);
        swapInputs[0] = _swapInput(vault0, 4 ether, 4 ether);
        swapInputs[1] = _swapInput(vault1, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 10 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert(IReactor.InvalidAmountIn.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swapInputs, abi.encode(calls));
    }

    function testFillRevertsIfSwapInputTokenDoesNotMatchOrderTokenIn() public {
        MockERC20 otherRwa = new MockERC20("OtherRWA", "ORWA");
        adapter.setAccount(vault0, address(otherRwa), makeAddr("otherAccount"));
        otherRwa.mint(swapper, 5 ether);
        vm.prank(swapper);
        otherRwa.approve(address(reactor), type(uint256).max);

        IReactor.Output[] memory outputs = new IReactor.Output[](0);
        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = IReactor.SwapInput({
            adapter: address(adapter),
            swap: ILiquidLaneAdapter.Swap({
                recipient: filler, tokenIn: address(otherRwa), amountIn: 5 ether, amountOut: 5 ether
            })
        });
        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert(IReactor.InvalidTokenIn.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));
    }

    function testFillRevertsIfSwapAdapterIsNotFactoryEntity() public {
        MockAdapter unregisteredAdapter = new MockAdapter();
        unregisteredAdapter.setAccount(vault0, address(rwa), vault0Account);

        IReactor.Output[] memory outputs = new IReactor.Output[](0);
        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(address(unregisteredAdapter), vault0, 5 ether, 5 ether);
        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert(IReactor.InvalidAdapter.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(rwa.balanceOf(address(unregisteredAdapter)), 0);
        assertEq(rwa.balanceOf(vault0Account), 0);
    }

    function testFillExecutesDiscountSwapInputsAlongsideDirectSwapInputs() public {
        outputToken.mint(address(executor), 10 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 10 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput[] memory swapInputs = new IReactor.SwapInput[](1);
        swapInputs[0] = _swapInput(vault0, 4 ether, 4 ether);

        IReactor.DiscountSwapInput[] memory discountSwapInputs = new IReactor.DiscountSwapInput[](1);
        discountSwapInputs[0] = _discountSwapInput(address(secondaryAdapter), vault1, 6 ether, 6 ether);

        IReactor.Order memory order = _order(outputs, 10 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swapInputs, discountSwapInputs, abi.encode(calls));

        assertEq(rwa.balanceOf(vault0Account), 4 ether);
        assertEq(rwa.balanceOf(vault1Account), 6 ether);
        assertEq(outputToken.balanceOf(swapper), 10 ether);
        assertEq(adapter.swapCount(), 1);
        assertEq(adapter.discountSwapCount(), 0);
        assertEq(secondaryAdapter.discountSwapCount(), 1);
        assertEq(rwa.balanceOf(address(adapter)), 0);
        assertEq(rwa.balanceOf(address(secondaryAdapter)), 0);
    }

    function testFillRoutesDiscountSwapInputsToTheirAdapters() public {
        outputToken.mint(address(executor), 10 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 10 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput[] memory swapInputs = new IReactor.SwapInput[](0);
        IReactor.DiscountSwapInput[] memory discountSwapInputs = new IReactor.DiscountSwapInput[](2);
        discountSwapInputs[0] = _discountSwapInput(address(adapter), vault0, 4 ether, 4 ether);
        discountSwapInputs[1] = _discountSwapInput(address(secondaryAdapter), vault1, 6 ether, 6 ether);

        IReactor.Order memory order = _order(outputs, 10 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swapInputs, discountSwapInputs, abi.encode(calls));

        assertEq(rwa.balanceOf(vault0Account), 4 ether);
        assertEq(rwa.balanceOf(vault1Account), 6 ether);
        assertEq(outputToken.balanceOf(swapper), 10 ether);
        assertEq(adapter.discountSwapCount(), 1);
        assertEq(secondaryAdapter.discountSwapCount(), 1);
    }

    function testFillRevertsIfDiscountSwapAdapterIsNotFactoryEntity() public {
        MockAdapter unregisteredAdapter = new MockAdapter();
        unregisteredAdapter.setAccount(vault0, address(rwa), vault0Account);

        IReactor.Output[] memory outputs = new IReactor.Output[](0);
        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput[] memory swapInputs = new IReactor.SwapInput[](0);
        IReactor.DiscountSwapInput[] memory discountSwapInputs = new IReactor.DiscountSwapInput[](1);
        discountSwapInputs[0] = _discountSwapInput(address(unregisteredAdapter), vault0, 5 ether, 5 ether);
        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert(IReactor.InvalidAdapter.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swapInputs, discountSwapInputs, abi.encode(calls));

        assertEq(rwa.balanceOf(address(unregisteredAdapter)), 0);
        assertEq(rwa.balanceOf(vault0Account), 0);
    }

    function testFillRevertsIfSwapAmountInDoesNotMatchOrderAmountIn() public {
        IReactor.Output[] memory outputs = new IReactor.Output[](0);
        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = IReactor.SwapInput({
            adapter: address(adapter),
            swap: ILiquidLaneAdapter.Swap({
                recipient: filler, tokenIn: address(rwa), amountIn: 4 ether, amountOut: 5 ether
            })
        });

        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert(IReactor.InvalidAmountIn.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));
    }

    function testFillRevertsIfAllLegInputsDoNotMatchOrderAmountIn() public {
        IReactor.Output[] memory outputs = new IReactor.Output[](0);
        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput[] memory swapInputs = new IReactor.SwapInput[](1);
        swapInputs[0] = _swapInput(vault0, 4 ether, 4 ether);

        IReactor.DiscountSwapInput[] memory discountSwapInputs = new IReactor.DiscountSwapInput[](1);
        discountSwapInputs[0] = _discountSwapInput(vault1, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 10 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert(IReactor.InvalidAmountIn.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swapInputs, discountSwapInputs, abi.encode(calls));
    }

    function testFuzzFillRevertsIfSingleSwapAmountDoesNotMatchOrderAmount(uint96 orderAmount, uint96 swapAmount)
        public
    {
        orderAmount = uint96(bound(orderAmount, 1, 50 ether));
        swapAmount = uint96(bound(swapAmount, 0, 50 ether));
        vm.assume(orderAmount != swapAmount);

        IReactor.Output[] memory outputs = new IReactor.Output[](0);
        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        IReactor.SwapInput memory swap = _swapInput(vault0, swapAmount, swapAmount);

        IReactor.Order memory order = _order(outputs, orderAmount);
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert(IReactor.InvalidAmountIn.selector);
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));
    }

    function testFillRevertsAndRollsBackIfExecutorDataIsMalformed() public {
        outputToken.mint(address(executor), 5 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert();
        vm.prank(filler);
        IReactor.SwapInput[] memory inputs = new IReactor.SwapInput[](1);
        inputs[0] = swap;
        executor.fill(order, protocolSignature, inputs, new IReactor.DiscountSwapInput[](0), hex"01");

        assertEq(rwa.balanceOf(vault0Account), 0);
        assertEq(rwa.balanceOf(address(adapter)), 0);
        assertEq(outputToken.balanceOf(swapper), 0);
    }

    function testFillRevertsAndRollsBackIfExecutorCallFails() public {
        outputToken.mint(address(executor), 5 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](1);
        calls[0] = IExecutor.Call({
            target: address(callTarget), value: 0, data: abi.encodeWithSelector(MockCallTarget.revertAlways.selector)
        });
        IReactor.SwapInput memory swap = _swapInput(vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert();
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(rwa.balanceOf(vault0Account), 0);
        assertEq(rwa.balanceOf(address(adapter)), 0);
        assertEq(outputToken.balanceOf(swapper), 0);
        assertEq(callTarget.calls(), 0);
    }

    function testFillRevertsAndRollsBackIfAdapterFails() public {
        outputToken.mint(address(executor), 5 ether);

        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});

        IExecutor.Call[] memory calls = new IExecutor.Call[](0);
        MockAdapter failingAdapter = new MockAdapter();
        adapterFactory.setEntity(address(failingAdapter), true);
        IReactor.SwapInput memory swap = _swapInput(address(failingAdapter), vault0, 5 ether, 5 ether);

        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory protocolSignature = _signOrder(order);

        vm.expectRevert(bytes("missing rwa"));
        vm.prank(filler);
        ExecutorCalls.fill(executor, order, protocolSignature, swap, abi.encode(calls));

        assertEq(rwa.balanceOf(vault0Account), 0);
        assertEq(rwa.balanceOf(address(adapter)), 0);
        assertEq(rwa.balanceOf(address(failingAdapter)), 0);
        assertEq(outputToken.balanceOf(swapper), 0);
    }

    function testExecuteRevertsWhenCallerIsNotReactor() public {
        IReactor.Output[] memory outputs = new IReactor.Output[](0);
        IReactor.Order memory order = _order(outputs, 0);

        vm.expectRevert(IExecutor.NotReactor.selector);
        executor.execute(
            order, new IReactor.SwapInput[](0), new IReactor.DiscountSwapInput[](0), abi.encode(new IExecutor.Call[](0))
        );
    }

    function testExecuteRunsExecutorCalls() public {
        IExecutor.Call[] memory calls = new IExecutor.Call[](2);
        calls[0] = IExecutor.Call({
            target: address(callTarget), value: 0, data: abi.encodeWithSelector(MockCallTarget.record.selector, 7)
        });
        calls[1] = IExecutor.Call({
            target: address(callTarget), value: 0, data: abi.encodeWithSelector(MockCallTarget.record.selector, 9)
        });

        vm.prank(address(reactor));
        executor.execute(
            _order(new IReactor.Output[](0), 0),
            new IReactor.SwapInput[](0),
            new IReactor.DiscountSwapInput[](0),
            abi.encode(calls)
        );

        assertEq(callTarget.lastValue(), 9);
        assertEq(callTarget.calls(), 2);
    }

    function testFillDoesNotInferCallsFromFundingInputs() public {
        outputToken.mint(address(executor), 5 ether);
        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});
        IReactor.Order memory order = _order(outputs, 5 ether);
        IReactor.SwapInput[] memory inputs = new IReactor.SwapInput[](1);
        inputs[0] = _swapInput(vault0, 5 ether, 5 ether);
        bytes memory signature = _signOrder(order);
        vm.prank(filler);
        executor.fill(
            order, signature, inputs, new IReactor.DiscountSwapInput[](0), abi.encode(new IExecutor.Call[](0))
        );
        assertEq(adapter.swapCount(), 0);
        assertEq(rwa.balanceOf(address(adapter)), 5 ether);
        assertEq(outputToken.balanceOf(swapper), 5 ether);
    }

    function testFillRunsExplicitAdapterCallWithoutReadingVersion() public {
        vm.mockCallRevert(address(adapter), abi.encodeWithSignature("version()"), "no version");
        outputToken.mint(address(executor), 5 ether);
        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: 5 ether, recipient: swapper});
        IReactor.Order memory order = _order(outputs, 5 ether);
        bytes memory signature = _signOrder(order);
        vm.prank(filler);
        ExecutorCalls.fill(
            executor, order, signature, _swapInput(vault0, 5 ether, 5 ether), abi.encode(new IExecutor.Call[](0))
        );
        assertEq(adapter.swapCount(), 1);
        assertEq(rwa.balanceOf(vault0Account), 5 ether);
        assertEq(outputToken.balanceOf(swapper), 5 ether);
    }

    /* RECIPE ROUTES */

    function testPermissionedInputFundsConnectorAndRunsRecipe() public {
        (RecipeRouteBuilder.Recipe memory route, MockRecipeExecutor recipe) = _newRecipe(10 ether, 10 ether);
        IReactor.Order memory order = _recipeOrder(10 ether, 10 ether);
        IReactor.SwapInput[] memory inputs = new IReactor.SwapInput[](1);
        inputs[0] = IReactor.SwapInput({
            adapter: route.connector,
            swap: ILiquidLaneAdapter.Swap({
                recipient: address(executor), tokenIn: address(rwa), amountIn: 10 ether, amountOut: 0
            })
        });
        IExecutor.Call[] memory calls = new IExecutor.Call[](1);
        calls[0] = IExecutor.Call({
            target: route.executor,
            value: 0,
            data: abi.encodeCall(IRecipeExecutor.execute, (route.queries, route.steps, route.inputs, route.runtime))
        });
        bytes memory signature = _signOrder(order);
        vm.prank(filler);
        executor.fill(order, signature, inputs, new IReactor.DiscountSwapInput[](0), abi.encode(calls));
        assertEq(outputToken.balanceOf(swapper), 10 ether);
        assertEq(rwa.balanceOf(recipe.account()), 10 ether);
        assertEq(MockRecipeAccount(payable(recipe.account())).connector().swaps(), 1);
    }

    function testDiscountInputFundsConnectorAndRunsRecipe() public {
        (RecipeRouteBuilder.Recipe memory route, MockRecipeExecutor recipe) = _newRecipe(10 ether, 10 ether);
        route.amountIn = 0;
        IReactor.DiscountSwapInput[] memory inputs = new IReactor.DiscountSwapInput[](1);
        inputs[0] = _discountSwapInput(route.connector, vault0, 10 ether, 0);
        IReactor.Order memory order = _recipeOrder(10 ether, 10 ether);
        bytes memory signature = _signOrder(order);
        vm.prank(filler);
        executor.fill(
            order,
            signature,
            new IReactor.SwapInput[](0),
            inputs,
            abi.encode(RecipeRouteBuilder.calls(_oneRecipe(route)))
        );
        assertEq(outputToken.balanceOf(swapper), 10 ether);
        assertEq(rwa.balanceOf(recipe.account()), 10 ether);
        assertEq(MockRecipeAccount(payable(recipe.account())).connector().swaps(), 1);
    }

    function testRecipeFillDefersMismatchedFundingFailureToToken() public {
        (RecipeRouteBuilder.Recipe memory route, MockRecipeExecutor recipe) = _newRecipe(10 ether, 10 ether);
        address unfundedConnector = route.connector;
        (RecipeRouteBuilder.Recipe memory other,) = _newRecipe(10 ether, 10 ether);
        route.connector = other.connector;
        IReactor.Order memory order = _recipeOrder(10 ether, 10 ether);
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, unfundedConnector, 0, 10 ether)
        );
        _fillRecipes(order, _oneRecipe(route));
        _assertRecipeRollback(order, recipe);
        assertEq(rwa.balanceOf(other.connector), 0);
    }

    function testRecipeFillAcceptsRecipeTargetWithoutAccountMetadata() public {
        (RecipeRouteBuilder.Recipe memory route,) = _newRecipe(10 ether, 10 ether);
        MockRecipeOutputExecutor target = new MockRecipeOutputExecutor();
        outputToken.mint(address(target), 10 ether);
        route.executor = address(target);
        route.runtime = new bytes[](1);
        route.runtime[0] = abi.encode(address(outputToken), address(executor), 10 ether);
        vm.mockCallRevert(route.connector, abi.encodeWithSelector(IRecipeExecutor.account.selector), hex"feed");
        vm.mockCallRevert(address(rwa), abi.encodeCall(IERC20.transfer, (route.connector, 10 ether)), hex"feed");
        _fillRecipes(_recipeOrder(10 ether, 10 ether), _oneRecipe(route));
        assertEq(rwa.balanceOf(route.connector), 10 ether);
        assertEq(outputToken.balanceOf(swapper), 10 ether);
        assertEq(target.executions(), 1);
        assertEq(
            target.lastCallHash(),
            keccak256(
                abi.encodeCall(IRecipeExecutor.execute, (route.queries, route.steps, route.inputs, route.runtime))
            )
        );
    }

    function testRecipeFillWithRealUpstreamExecutor() public {
        IRecipeExecutor recipe = RecipeRouteBuilder.deployReal(vm, address(executor));
        outputToken.mint(recipe.account(), 100 ether);
        RecipeRouteBuilder.Recipe memory route = RecipeRouteBuilder.build(
            MockRecipeExecutor(address(recipe)),
            address(rwa),
            address(outputToken),
            address(executor),
            10 ether,
            10 ether
        );
        adapterFactory.setEntity(route.connector, true);
        _fillRecipes(_recipeOrder(10 ether, 10 ether), _oneRecipe(route));
        assertEq(outputToken.balanceOf(swapper), 10 ether);
        assertEq(MockRecipeAccount(payable(recipe.account())).connectorInputBeforeSwap(), 10 ether);
        assertEq(rwa.balanceOf(address(recipe)), 0);
    }

    function testRecipeFillThroughAccessManager() public {
        (address manager, RecipeRouteBuilder.Recipe memory route) = _accessManagerRecipe();
        AccessManagerUpgradeable(manager).grantRole(1, address(executor), 0);
        _fillAccessManagerRecipe(manager, route);
        assertEq(outputToken.balanceOf(swapper), 10 ether);
        assertEq(outputToken.balanceOf(IRecipeExecutor(route.executor).account()), 90 ether);
        assertEq(
            MockRecipeAccount(payable(IRecipeExecutor(route.executor).account())).connectorInputBeforeSwap(), 10 ether
        );
    }

    function testRecipeFillThroughAccessManagerRequiresRole() public {
        (address manager, RecipeRouteBuilder.Recipe memory route) = _accessManagerRecipe();
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessManager.AccessManagerUnauthorizedCall.selector,
                address(executor),
                route.executor,
                IRecipeExecutor.execute.selector
            )
        );
        _fillAccessManagerRecipe(manager, route);
        assertEq(rwa.balanceOf(swapper), 100 ether);
        assertEq(outputToken.balanceOf(swapper), 0);
        assertEq(outputToken.balanceOf(IRecipeExecutor(route.executor).account()), 100 ether);
    }

    function testRecipeFillThroughAccessManagerCannotBypassManager() public {
        (address manager, RecipeRouteBuilder.Recipe memory route) = _accessManagerRecipe();
        AccessManagerUpgradeable(manager).grantRole(1, address(executor), 0);
        vm.expectRevert(IRecipeExecutor.InvalidCaller.selector);
        _fillRecipes(_recipeOrder(10 ether, 10 ether), _oneRecipe(route));
        assertEq(rwa.balanceOf(swapper), 100 ether);
        assertEq(outputToken.balanceOf(swapper), 0);
    }

    function _accessManagerRecipe() internal returns (address manager, RecipeRouteBuilder.Recipe memory route) {
        manager = address(
            new TransparentUpgradeableProxy(
                address(new AccessManagerUpgradeable()),
                proxyAdminOwner,
                abi.encodeCall(AccessManagerUpgradeable.initialize, (address(this)))
            )
        );
        IRecipeExecutor recipe = RecipeRouteBuilder.deployReal(vm, manager);
        outputToken.mint(recipe.account(), 100 ether);
        route = RecipeRouteBuilder.buildManaged(
            recipe, address(rwa), address(outputToken), address(executor), 10 ether, 10 ether
        );
        adapterFactory.setEntity(route.connector, true);
        bytes4[] memory selectors = new bytes4[](1);
        selectors[0] = IRecipeExecutor.execute.selector;
        AccessManagerUpgradeable(manager).setTargetFunctionRole(address(recipe), selectors, 1);
    }

    function _fillAccessManagerRecipe(address manager, RecipeRouteBuilder.Recipe memory route) internal {
        IExecutor.Call[] memory calls = RecipeRouteBuilder.calls(_oneRecipe(route));
        calls[0] = IExecutor.Call({
            target: manager,
            value: 0,
            data: abi.encodeCall(AccessManagerUpgradeable.execute, (route.executor, calls[0].data))
        });
        IReactor.Order memory order = _recipeOrder(10 ether, 10 ether);
        bytes memory signature = _signOrder(order);
        vm.prank(filler);
        executor.fill(
            order,
            signature,
            _recipeInputs(new IReactor.SwapInput[](0), _oneRecipe(route)),
            new IReactor.DiscountSwapInput[](0),
            abi.encode(calls)
        );
    }

    function testRecipeFillForwardsProofBearingRuntimeToRealExecutor() public {
        IRecipeExecutor recipe = RecipeRouteBuilder.deployReal(vm, address(executor));
        outputToken.mint(recipe.account(), 100 ether);
        RecipeRouteBuilder.Recipe memory route = RecipeRouteBuilder.buildManaged(
            recipe, address(rwa), address(outputToken), address(executor), 10 ether, 10 ether
        );
        adapterFactory.setEntity(route.connector, true);
        _fillRecipes(_recipeOrder(10 ether, 10 ether), _oneRecipe(route));
        assertEq(outputToken.balanceOf(swapper), 10 ether);
        assertEq(MockRecipeAccount(payable(recipe.account())).connectorInputBeforeSwap(), 10 ether);
    }

    function testRealExecutorRejectsTamperedManagedActionAndRollsBack() public {
        IRecipeExecutor recipe = RecipeRouteBuilder.deployReal(vm, address(executor));
        outputToken.mint(recipe.account(), 100 ether);
        RecipeRouteBuilder.Recipe memory route = RecipeRouteBuilder.buildManaged(
            recipe, address(rwa), address(outputToken), address(executor), 10 ether, 10 ether
        );
        adapterFactory.setEntity(route.connector, true);
        MockRecipeAccount.Action[] memory actions = abi.decode(route.runtime[0], (MockRecipeAccount.Action[]));
        actions[0].target = filler;
        route.runtime[0] = abi.encode(actions);
        IReactor.Order memory order = _recipeOrder(10 ether, 10 ether);
        vm.expectRevert(IRecipeExecutor.InvalidAction.selector);
        _fillRecipes(order, _oneRecipe(route));
        assertEq(rwa.balanceOf(swapper), 100 ether);
        assertEq(rwa.balanceOf(recipe.account()), 0);
        assertFalse(reactor.isUsedNonce(swapper, order.request.nonce));
    }

    function testRealUpstreamExecutorRejectsChangedRecipeAndRollsBack() public {
        IRecipeExecutor recipe = RecipeRouteBuilder.deployReal(vm, address(executor));
        outputToken.mint(recipe.account(), 100 ether);
        RecipeRouteBuilder.Recipe memory route = RecipeRouteBuilder.build(
            MockRecipeExecutor(address(recipe)),
            address(rwa),
            address(outputToken),
            address(executor),
            10 ether,
            10 ether
        );
        adapterFactory.setEntity(route.connector, true);
        route.queries = new bytes[](1);
        route.queries[0] = hex"1234";
        IReactor.Order memory order = _recipeOrder(10 ether, 10 ether);
        vm.expectRevert(IRecipeExecutor.InvalidRecipe.selector);
        _fillRecipes(order, _oneRecipe(route));
        assertEq(rwa.balanceOf(swapper), 100 ether);
        assertEq(rwa.balanceOf(recipe.account()), 0);
        assertEq(MockRecipeAccount(payable(recipe.account())).connectorInputBeforeSwap(), 0);
        assertFalse(reactor.isUsedNonce(swapper, order.request.nonce));
    }

    function testRealUpstreamExecutorPausedCallerRollsBack() public {
        IRecipeExecutor recipe = RecipeRouteBuilder.deployReal(vm, address(executor));
        outputToken.mint(recipe.account(), 100 ether);
        RecipeRouteBuilder.Recipe memory route = RecipeRouteBuilder.build(
            MockRecipeExecutor(address(recipe)),
            address(rwa),
            address(outputToken),
            address(executor),
            10 ether,
            10 ether
        );
        adapterFactory.setEntity(route.connector, true);
        recipe.setCaller(address(0));
        IReactor.Order memory order = _recipeOrder(10 ether, 10 ether);
        vm.expectRevert(IRecipeExecutor.InvalidCaller.selector);
        _fillRecipes(order, _oneRecipe(route));
        assertEq(rwa.balanceOf(swapper), 100 ether);
        assertEq(rwa.balanceOf(recipe.account()), 0);
        assertFalse(reactor.isUsedNonce(swapper, order.request.nonce));
    }

    function testFuzzRecipeFillFundsVersion2ConnectorAndSettles(uint96 rawAmount) public {
        uint256 amount = bound(rawAmount, 1, 20 ether);
        (RecipeRouteBuilder.Recipe memory route, MockRecipeExecutor recipe) = _newRecipe(amount, amount);
        IReactor.Order memory order = _recipeOrder(amount, amount);
        _fillRecipes(order, _oneRecipe(route));

        assertEq(rwa.balanceOf(swapper), 100 ether - amount);
        assertEq(rwa.balanceOf(address(executor)), 0);
        assertEq(rwa.balanceOf(address(recipe)), 0);
        assertEq(rwa.balanceOf(recipe.account()), amount);
        assertEq(rwa.balanceOf(route.connector), 0);
        assertEq(MockRecipeAccount(payable(recipe.account())).connectorInputBeforeSwap(), amount);
        assertEq(rwa.allowance(address(executor), address(recipe)), 0);
        assertEq(outputToken.balanceOf(swapper), amount);
        assertEq(recipe.executions(), 1);
        assertTrue(reactor.isUsedNonce(swapper, order.request.nonce));
    }

    function testRecipeFillCombinesDirectDiscountAndRecipeLegs() public {
        (RecipeRouteBuilder.Recipe memory route, MockRecipeExecutor recipe) = _newRecipe(5 ether, 5 ether);
        outputToken.mint(address(executor), 5 ether);
        IReactor.SwapInput[] memory direct = new IReactor.SwapInput[](1);
        direct[0] = _swapInput(vault0, 3 ether, 3 ether);
        IReactor.DiscountSwapInput[] memory discounted = new IReactor.DiscountSwapInput[](1);
        discounted[0] = _discountSwapInput(address(secondaryAdapter), vault1, 2 ether, 2 ether);
        bytes memory data = ExecutorCalls.encode(direct, discounted, RecipeRouteBuilder.calls(_oneRecipe(route)));
        IReactor.Order memory order = _recipeOrder(10 ether, 10 ether);
        adapterFactory.setEntity(route.connector, true);
        bytes memory signature = _signOrder(order);
        vm.prank(filler);
        executor.fill(order, signature, _recipeInputs(direct, _oneRecipe(route)), discounted, data);
        assertEq(rwa.balanceOf(vault0Account), 3 ether);
        assertEq(rwa.balanceOf(vault1Account), 2 ether);
        assertEq(MockRecipeAccount(payable(recipe.account())).connectorInputBeforeSwap(), 5 ether);
        assertEq(outputToken.balanceOf(swapper), 10 ether);
    }

    function testRecipeFillExecutesMultipleBoundAccounts() public {
        (RecipeRouteBuilder.Recipe memory first, MockRecipeExecutor firstRecipe) = _newRecipe(3 ether, 3 ether);
        (RecipeRouteBuilder.Recipe memory second, MockRecipeExecutor secondRecipe) = _newRecipe(7 ether, 7 ether);
        RecipeRouteBuilder.Recipe[] memory routes = new RecipeRouteBuilder.Recipe[](2);
        routes[0] = first;
        routes[1] = second;
        _fillRecipes(_recipeOrder(10 ether, 10 ether), routes);
        assertEq(firstRecipe.executions(), 1);
        assertEq(secondRecipe.executions(), 1);
        assertEq(outputToken.balanceOf(swapper), 10 ether);
    }

    function testRecipeFillRunsPostCallsAfterRecipes() public {
        (RecipeRouteBuilder.Recipe memory route, MockRecipeExecutor recipe) = _newRecipe(10 ether, 10 ether);
        IReactor.Order memory order = _recipeOrder(10 ether, 10 ether);
        IExecutor.Call[] memory calls = new IExecutor.Call[](1);
        calls[0] =
            IExecutor.Call({target: address(callTarget), value: 0, data: abi.encodeCall(MockCallTarget.record, (7))});
        adapterFactory.setEntity(route.connector, true);
        bytes memory signature = _signOrder(order);
        vm.prank(filler);
        executor.fill(
            order,
            signature,
            _recipeInputs(new IReactor.SwapInput[](0), _oneRecipe(route)),
            new IReactor.DiscountSwapInput[](0),
            _recipeCalls(_oneRecipe(route), calls)
        );
        assertEq(recipe.executions(), 1);
        assertEq(callTarget.lastValue(), 7);
    }

    function testRecipeFillAcceptsCallerAtEndOfList() public {
        address[] memory allowed = new address[](3);
        allowed[0] = makeAddr("firstCaller");
        allowed[1] = makeAddr("secondCaller");
        allowed[2] = filler;
        executor.setCallers(allowed);
        (RecipeRouteBuilder.Recipe memory route, MockRecipeExecutor recipe) = _newRecipe(10 ether, 10 ether);
        _fillRecipes(_recipeOrder(10 ether, 10 ether), _oneRecipe(route));
        assertEq(recipe.executions(), 1);
        assertEq(outputToken.balanceOf(swapper), 10 ether);
    }

    function testRecipeFillRejectsUnauthorizedFiller() public {
        (RecipeRouteBuilder.Recipe memory route,) = _newRecipe(10 ether, 10 ether);
        IReactor.Order memory order = _recipeOrder(10 ether, 10 ether);
        bytes memory signature = _signOrder(order);
        vm.expectRevert(IExecutor.NotCaller.selector);
        executor.fill(
            order,
            signature,
            _recipeInputs(new IReactor.SwapInput[](0), _oneRecipe(route)),
            new IReactor.DiscountSwapInput[](0),
            _recipeCalls(_oneRecipe(route), new IExecutor.Call[](0))
        );
    }

    function testRecipeFillRejectsConnectorOutsideFactory() public {
        (RecipeRouteBuilder.Recipe memory route, MockRecipeExecutor recipe) = _newRecipe(10 ether, 10 ether);
        adapterFactory.setEntity(route.connector, false);
        IReactor.Order memory order = _recipeOrder(10 ether, 10 ether);
        bytes memory signature = _signOrder(order);
        vm.prank(filler);
        vm.expectRevert(IReactor.InvalidAdapter.selector);
        executor.fill(
            order,
            signature,
            _recipeInputs(new IReactor.SwapInput[](0), _oneRecipe(route)),
            new IReactor.DiscountSwapInput[](0),
            _recipeCalls(_oneRecipe(route), new IExecutor.Call[](0))
        );
        _assertRecipeRollback(order, recipe);
    }

    function testRecipeFillRejectsWrongRecipeCallerAndRollsBack() public {
        (RecipeRouteBuilder.Recipe memory route, MockRecipeExecutor recipe) = _newRecipe(10 ether, 10 ether);
        recipe.setCaller(filler);
        IReactor.Order memory order = _recipeOrder(10 ether, 10 ether);
        vm.expectRevert(IRecipeExecutor.InvalidCaller.selector);
        _fillRecipes(order, _oneRecipe(route));
        _assertRecipeRollback(order, recipe);
    }

    function testRecipeFillRejectsChangedCommitmentAndRollsBack() public {
        (RecipeRouteBuilder.Recipe memory route, MockRecipeExecutor recipe) = _newRecipe(10 ether, 10 ether);
        route.queries = new bytes[](1);
        route.queries[0] = hex"1234";
        IReactor.Order memory order = _recipeOrder(10 ether, 10 ether);
        vm.expectRevert(IRecipeExecutor.InvalidRecipe.selector);
        _fillRecipes(order, _oneRecipe(route));
        _assertRecipeRollback(order, recipe);
    }

    function testRecipeFillRejectsInputTotalMismatchBeforeTransfers() public {
        (RecipeRouteBuilder.Recipe memory route, MockRecipeExecutor recipe) = _newRecipe(9 ether, 9 ether);
        IReactor.Order memory order = _recipeOrder(10 ether, 9 ether);
        vm.expectRevert(IReactor.InvalidAmountIn.selector);
        _fillRecipes(order, _oneRecipe(route));
        _assertRecipeRollback(order, recipe);
    }

    function testRecipeFillOutputShortfallRollsBackInputAndNonce() public {
        (RecipeRouteBuilder.Recipe memory route, MockRecipeExecutor recipe) = _newRecipe(10 ether, 9 ether);
        IReactor.Order memory order = _recipeOrder(10 ether, 10 ether);
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, address(executor), 9 ether, 10 ether)
        );
        _fillRecipes(order, _oneRecipe(route));
        _assertRecipeRollback(order, recipe);
    }

    function testRecipeFillDoesNotReadAccountMetadata() public {
        (RecipeRouteBuilder.Recipe memory route, MockRecipeExecutor recipe) = _newRecipe(10 ether, 10 ether);
        address account = recipe.account();
        vm.mockCallRevert(address(recipe), abi.encodeWithSelector(IRecipeExecutor.account.selector), hex"feed");
        vm.mockCallRevert(route.connector, abi.encodeWithSelector(IRecipeExecutor.account.selector), hex"feed");
        _fillRecipes(_recipeOrder(10 ether, 10 ether), _oneRecipe(route));
        assertEq(rwa.balanceOf(account), 10 ether);
        assertEq(outputToken.balanceOf(swapper), 10 ether);
        assertEq(recipe.executions(), 1);
    }

    function testRecipeFillPostCallFailureRollsBackRecipe() public {
        (RecipeRouteBuilder.Recipe memory route, MockRecipeExecutor recipe) = _newRecipe(10 ether, 10 ether);
        IReactor.Order memory order = _recipeOrder(10 ether, 10 ether);
        IExecutor.Call[] memory calls = new IExecutor.Call[](1);
        calls[0] = IExecutor.Call({
            target: address(callTarget), value: 0, data: abi.encodeCall(MockCallTarget.revertAlways, ())
        });
        adapterFactory.setEntity(route.connector, true);
        bytes memory signature = _signOrder(order);
        vm.prank(filler);
        vm.expectRevert("call failed");
        executor.fill(
            order,
            signature,
            _recipeInputs(new IReactor.SwapInput[](0), _oneRecipe(route)),
            new IReactor.DiscountSwapInput[](0),
            _recipeCalls(_oneRecipe(route), calls)
        );
        _assertRecipeRollback(order, recipe);
    }

    function testRecipeFillDeliversNativeOutput() public {
        MockRecipeExecutor recipe = new MockRecipeExecutor(address(executor));
        vm.deal(recipe.account(), 3 ether);
        RecipeRouteBuilder.Recipe memory route =
            RecipeRouteBuilder.build(recipe, address(rwa), NATIVE, address(executor), 10 ether, 2 ether);
        adapterFactory.setEntity(route.connector, true);
        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: NATIVE, amount: 2 ether, recipient: swapper});
        IReactor.Order memory order = _order(outputs, 10 ether);
        uint256 beforeBalance = swapper.balance;
        _fillRecipes(order, _oneRecipe(route));
        assertEq(swapper.balance, beforeBalance + 2 ether);
        assertEq(recipe.account().balance, 1 ether);
    }

    function testFillWithPermitRequiresCallerBeforeCallingToken() public {
        PermitFill memory f = _permitFill();
        vm.expectCall(address(f.token), abi.encodeWithSelector(ERC20Permit.permit.selector), 0);
        vm.expectRevert(IExecutor.NotCaller.selector);
        _fillWithPermit(f);
    }

    function testFillWithPermitRejectsMismatchedTerms() public {
        PermitFill memory f = _permitFill();
        uint256 deadline = f.order.request.deadline;
        _signPermit(f, address(executor), 10 ether, deadline);
        _expectUnfundedPermit(f);
        _signPermit(f, address(reactor), 10 ether, deadline + 1);
        _expectUnfundedPermit(f);
        _signPermit(f, address(reactor), 11 ether, deadline);
        _expectUnfundedPermit(f);
    }

    function _expectUnfundedPermit(PermitFill memory f) internal {
        vm.prank(filler);
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, address(reactor), 0, 6 ether)
        );
        _fillWithPermit(f);
        assertEq(f.token.nonces(swapper), 0);
        assertEq(rwa.allowance(swapper, address(reactor)), 0);
        assertFalse(reactor.isUsedNonce(swapper, f.order.request.nonce));
    }

    function testFillWithPermitRollsBackOnInvalidOrder() public {
        PermitFill memory f = _permitFill();
        f.order.swapperSignature = hex"01";
        vm.prank(filler);
        vm.expectRevert(IReactor.InvalidProtocolSignature.selector);
        _fillWithPermit(f);
        assertEq(f.token.nonces(swapper), 0);
        assertEq(rwa.allowance(swapper, address(reactor)), 0);
        assertEq(rwa.balanceOf(swapper), 10 ether);
    }

    function testFillWithPermitFundsBothLegsAndRejectsReplay() public {
        assertEq(executor.REACTOR(), address(reactor));
        PermitFill memory f = _permitFill();
        assertEq(rwa.allowance(swapper, address(reactor)), 0);
        outputToken.mint(address(executor), 9 ether);
        vm.prank(filler);
        _fillWithPermit(f);
        assertEq(adapter.swapCount(), 1);
        assertEq(adapter.discountSwapCount(), 1);
        assertEq(rwa.balanceOf(vault0Account), 10 ether);
        assertEq(rwa.balanceOf(swapper), 0);
        assertEq(rwa.allowance(swapper, address(reactor)), 0);
        assertEq(f.token.nonces(swapper), 1);
        assertEq(outputToken.balanceOf(swapper), 9 ether);
        assertTrue(reactor.isUsedNonce(swapper, f.order.request.nonce));

        vm.prank(filler);
        vm.expectRevert(IReactor.NonceUsed.selector);
        _fillWithPermit(f);
    }

    function testFillWithPermitToleratesAlreadySubmittedPermit() public {
        PermitFill memory f = _permitFill();
        outputToken.mint(address(executor), 9 ether);
        f.token.permit(swapper, address(reactor), 10 ether, f.order.request.deadline, f.v, f.r, f.s);
        vm.prank(filler);
        _fillWithPermit(f);
        assertEq(f.token.nonces(swapper), 1);
        assertEq(rwa.allowance(swapper, address(reactor)), 0);
        assertEq(outputToken.balanceOf(swapper), 9 ether);
    }

    function testFillWithPermitCannotBypassAllowanceOrDeadline() public {
        PermitFill memory f = _permitFill();
        vm.prank(swapper);
        rwa.approve(address(reactor), 6 ether);
        f.r = bytes32(0);
        vm.prank(filler);
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, address(reactor), 0, 4 ether)
        );
        _fillWithPermit(f);
        assertEq(f.token.nonces(swapper), 0);
        assertEq(rwa.allowance(swapper, address(reactor)), 6 ether);
        assertEq(rwa.balanceOf(swapper), 10 ether);
        assertFalse(reactor.isUsedNonce(swapper, f.order.request.nonce));

        vm.warp(f.order.request.deadline + 1);
        vm.prank(filler);
        vm.expectRevert(IReactor.ExpiredRequest.selector);
        _fillWithPermit(f);
    }

    function testFillWithPermitRollsBackPermitAndBothLegsIfOutputTransferFails() public {
        PermitFill memory f = _permitFill();
        vm.prank(filler);
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, address(executor), 0, 9 ether)
        );
        _fillWithPermit(f);
        assertEq(f.token.nonces(swapper), 0);
        assertEq(rwa.allowance(swapper, address(reactor)), 0);
        assertEq(rwa.balanceOf(swapper), 10 ether);
        assertEq(rwa.balanceOf(vault0Account), 0);
        assertFalse(reactor.isUsedNonce(swapper, f.order.request.nonce));
    }

    function testFillWithPermitBytesRequiresCallerBeforeCallingToken() public {
        (PermitFill memory f, bytes memory signature) = _walletPermitFill();
        vm.expectCall(address(f.token), abi.encodeWithSelector(IERC20PermitBytes.permit.selector), 0);
        vm.expectRevert(IExecutor.NotCaller.selector);
        _fillWithPermitBytes(f, signature);
    }

    function testFillWithPermitBytesForwardsBothSignaturesAndFundsBothLegs() public {
        (PermitFill memory f, bytes memory signature) = _walletPermitFill();
        assertEq(signature.length, 130);
        vm.expectCall(
            address(f.token),
            abi.encodeCall(
                IERC20PermitBytes.permit, (swapper, address(reactor), 10 ether, f.order.request.deadline, signature)
            )
        );
        vm.prank(filler);
        _fillWithPermitBytes(f, signature);
        assertEq(f.token.nonces(swapper), 1);
        assertEq(rwa.allowance(swapper, address(reactor)), 0);
        assertEq(rwa.balanceOf(vault0Account), 10 ether);
        assertEq(outputToken.balanceOf(swapper), 9 ether);
        assertTrue(reactor.isUsedNonce(swapper, f.order.request.nonce));
    }

    function testFillWithPermitBytesAcceptsEmptySignatureForApprovedDigest() public {
        (PermitFill memory f,) = _walletPermitFill();
        MockPermitWallet(swapper)
            .approveDigest(f.token.digest(swapper, address(reactor), 10 ether, f.order.request.deadline));
        vm.prank(filler);
        _fillWithPermitBytes(f, "");
        assertEq(f.token.nonces(swapper), 1);
        assertEq(outputToken.balanceOf(swapper), 9 ether);
    }

    function testFillWithPermitBytesRejectsInvalidCosignerWithoutAllowance() public {
        (PermitFill memory f, bytes memory signature) = _walletPermitFill();
        signature[100] ^= 0x01;
        vm.prank(filler);
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, address(reactor), 0, 6 ether)
        );
        _fillWithPermitBytes(f, signature);
        assertEq(f.token.nonces(swapper), 0);
        assertFalse(reactor.isUsedNonce(swapper, f.order.request.nonce));
    }

    function testFillWithPermitBytesToleratesAlreadySubmittedPermit() public {
        (PermitFill memory f, bytes memory signature) = _walletPermitFill();
        f.token.permit(swapper, address(reactor), 10 ether, f.order.request.deadline, signature);
        vm.prank(filler);
        _fillWithPermitBytes(f, signature);
        assertEq(f.token.nonces(swapper), 1);
        assertEq(rwa.allowance(swapper, address(reactor)), 0);
        assertEq(outputToken.balanceOf(swapper), 9 ether);
    }

    function _walletPermitFill() internal returns (PermitFill memory f, bytes memory signature) {
        swapper = address(new MockPermitWallet(swapper, vm.addr(COSIGNER_PRIVATE_KEY)));
        f = _permitFill();
        f.order.swapperSignature =
            bytes.concat(f.order.swapperSignature, _signRequest(f.order.request, reactor, COSIGNER_PRIVATE_KEY));
        (uint8 v, bytes32 r, bytes32 s) =
            vm.sign(COSIGNER_PRIVATE_KEY, f.token.digest(swapper, address(reactor), 10 ether, f.order.request.deadline));
        signature = abi.encodePacked(f.r, f.s, f.v, r, s, v);
        outputToken.mint(address(executor), 9 ether);
    }

    function _permitFill() internal returns (PermitFill memory f) {
        f.token = new MockPermitToken();
        rwa = f.token;
        adapter.setAccount(vault0, address(rwa), vault0Account);
        rwa.mint(swapper, 10 ether);
        f.order = _recipeOrder(10 ether, 9 ether);
        _signPermit(f, address(reactor), f.order.request.amountIn, f.order.request.deadline);
    }

    function _signPermit(PermitFill memory f, address spender, uint256 amount, uint256 deadline) internal view {
        bytes32 permit = keccak256(
            abi.encode(
                keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
                swapper,
                spender,
                amount,
                0,
                deadline
            )
        );
        (f.v, f.r, f.s) =
            vm.sign(SWAPPER_PRIVATE_KEY, keccak256(abi.encodePacked(hex"1901", f.token.DOMAIN_SEPARATOR(), permit)));
    }

    function _fillWithPermit(PermitFill memory f) internal {
        (IReactor.SwapInput[] memory inputs, IReactor.DiscountSwapInput[] memory discounts, bytes memory data) =
            _permitInputs();
        executor.fillWithPermit(f.order, _signOrder(f.order), inputs, discounts, data, f.v, f.r, f.s);
    }

    function _fillWithPermitBytes(PermitFill memory f, bytes memory signature) internal {
        (IReactor.SwapInput[] memory inputs, IReactor.DiscountSwapInput[] memory discounts, bytes memory data) =
            _permitInputs();
        executor.fillWithPermitBytes(f.order, _signOrder(f.order), inputs, discounts, data, signature);
    }

    function _permitInputs()
        internal
        view
        returns (IReactor.SwapInput[] memory inputs, IReactor.DiscountSwapInput[] memory discounts, bytes memory data)
    {
        inputs = new IReactor.SwapInput[](1);
        inputs[0] = _swapInput(vault0, 6 ether, 5 ether);
        discounts = new IReactor.DiscountSwapInput[](1);
        discounts[0] = _discountSwapInput(vault0, 4 ether, 4 ether);
        data = ExecutorCalls.encode(inputs, discounts, new IExecutor.Call[](0));
    }

    function _newRecipe(uint256 amountIn, uint256 amountOut)
        internal
        returns (RecipeRouteBuilder.Recipe memory route, MockRecipeExecutor recipe)
    {
        recipe = new MockRecipeExecutor(address(executor));
        outputToken.mint(recipe.account(), 100 ether);
        route = RecipeRouteBuilder.build(
            recipe, address(rwa), address(outputToken), address(executor), amountIn, amountOut
        );
        adapterFactory.setEntity(route.connector, true);
    }

    function _recipeOrder(uint256 amountIn, uint256 amountOut) internal view returns (IReactor.Order memory order) {
        IReactor.Output[] memory outputs = new IReactor.Output[](1);
        outputs[0] = IReactor.Output({token: address(outputToken), amount: amountOut, recipient: swapper});
        order = _order(outputs, amountIn);
    }

    function _oneRecipe(RecipeRouteBuilder.Recipe memory route)
        internal
        pure
        returns (RecipeRouteBuilder.Recipe[] memory routes)
    {
        routes = new RecipeRouteBuilder.Recipe[](1);
        routes[0] = route;
    }

    function _fillRecipes(IReactor.Order memory order, RecipeRouteBuilder.Recipe[] memory routes) internal {
        bytes memory signature = _signOrder(order);
        vm.prank(filler);
        executor.fill(
            order,
            signature,
            _recipeInputs(new IReactor.SwapInput[](0), routes),
            new IReactor.DiscountSwapInput[](0),
            abi.encode(RecipeRouteBuilder.calls(routes))
        );
    }

    function _recipeInputs(IReactor.SwapInput[] memory direct, RecipeRouteBuilder.Recipe[] memory recipes)
        internal
        view
        returns (IReactor.SwapInput[] memory inputs)
    {
        inputs = new IReactor.SwapInput[](direct.length + recipes.length);
        for (uint256 i; i < direct.length; ++i) {
            inputs[i] = direct[i];
        }
        for (uint256 i; i < recipes.length; ++i) {
            inputs[direct.length + i] = IReactor.SwapInput({
                adapter: recipes[i].connector,
                swap: ILiquidLaneAdapter.Swap({
                    recipient: address(executor), tokenIn: address(rwa), amountIn: recipes[i].amountIn, amountOut: 0
                })
            });
        }
    }

    function _recipeCalls(RecipeRouteBuilder.Recipe[] memory recipes, IExecutor.Call[] memory postCalls)
        internal
        pure
        returns (bytes memory)
    {
        IExecutor.Call[] memory recipeCalls = RecipeRouteBuilder.calls(recipes);
        IExecutor.Call[] memory calls = new IExecutor.Call[](recipeCalls.length + postCalls.length);
        for (uint256 i; i < recipeCalls.length; ++i) {
            calls[i] = recipeCalls[i];
        }
        for (uint256 i; i < postCalls.length; ++i) {
            calls[recipeCalls.length + i] = postCalls[i];
        }
        return abi.encode(calls);
    }

    function _assertRecipeRollback(IReactor.Order memory order, MockRecipeExecutor recipe) internal view {
        assertEq(rwa.balanceOf(swapper), 100 ether);
        assertEq(rwa.balanceOf(address(executor)), 0);
        assertEq(rwa.balanceOf(recipe.account()), 0);
        assertEq(rwa.balanceOf(address(MockRecipeAccount(payable(recipe.account())).connector())), 0);
        assertEq(outputToken.balanceOf(recipe.account()), 100 ether);
        assertEq(recipe.executions(), 0);
        assertFalse(reactor.isUsedNonce(swapper, order.request.nonce));
    }

    function _callers(address caller) internal pure returns (address[] memory callers_) {
        callers_ = new address[](1);
        callers_[0] = caller;
    }

    function _deployExecutor(address reactor_, address owner_, address[] memory initCallers)
        internal
        returns (Executor)
    {
        Executor impl = new Executor(reactor_);
        TransparentUpgradeableProxy proxy = new TransparentUpgradeableProxy(
            address(impl), proxyAdminOwner, abi.encodeCall(Executor.initialize, (owner_, initCallers))
        );
        return Executor(payable(address(proxy)));
    }

    function _order(IReactor.Output[] memory outputs) internal view returns (IReactor.Order memory) {
        return _order(outputs, 10 ether, address(executor));
    }

    function _order(IReactor.Output[] memory outputs, uint256 amountIn) internal view returns (IReactor.Order memory) {
        return _order(outputs, amountIn, address(executor));
    }

    function _order(IReactor.Output[] memory outputs, uint256 amountIn, address filler_)
        internal
        view
        returns (IReactor.Order memory)
    {
        return _order(outputs, amountIn, filler_, reactor);
    }

    function _order(IReactor.Output[] memory outputs, uint256 amountIn, address filler_, Reactor reactor_)
        internal
        view
        returns (IReactor.Order memory)
    {
        IReactor.Request memory request = IReactor.Request({
            tokenIn: address(rwa),
            amountIn: amountIn,
            outputs: outputs,
            deadline: block.timestamp + 1 days,
            nonce: 1,
            protocol: protocol
        });
        return IReactor.Order({
            request: request,
            swapperSignature: _signRequest(request, reactor_),
            swapper: swapper,
            filler: filler_,
            outputs: _copyOutputs(outputs)
        });
    }

    function _signOrder(IReactor.Order memory order) internal view returns (bytes memory) {
        return _signOrder(order, reactor, PROTOCOL_PRIVATE_KEY);
    }

    function _signOrder(IReactor.Order memory order, Reactor reactor_) internal view returns (bytes memory) {
        return _signOrder(order, reactor_, PROTOCOL_PRIVATE_KEY);
    }

    function _signOrder(IReactor.Order memory order, Reactor reactor_, uint256 privateKey)
        internal
        view
        returns (bytes memory)
    {
        bytes32 digest = keccak256(
            abi.encodePacked(
                hex"1901",
                keccak256(
                    abi.encode(
                        DOMAIN_TYPEHASH,
                        keccak256(bytes("Reactor")),
                        keccak256(bytes("1")),
                        block.chainid,
                        address(reactor_)
                    )
                ),
                _hashOrder(order)
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, digest);
        return abi.encodePacked(r, s, v);
    }

    function _signRequest(IReactor.Request memory request) internal view returns (bytes memory) {
        return _signRequest(request, reactor, SWAPPER_PRIVATE_KEY);
    }

    function _signRequest(IReactor.Request memory request, Reactor reactor_) internal view returns (bytes memory) {
        return _signRequest(request, reactor_, SWAPPER_PRIVATE_KEY);
    }

    function _signRequest(IReactor.Request memory request, Reactor reactor_, uint256 privateKey)
        internal
        view
        returns (bytes memory)
    {
        bytes32 digest = keccak256(
            abi.encodePacked(
                hex"1901",
                keccak256(
                    abi.encode(
                        DOMAIN_TYPEHASH,
                        keccak256(bytes("Reactor")),
                        keccak256(bytes("1")),
                        block.chainid,
                        address(reactor_)
                    )
                ),
                _hashRequest(request)
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privateKey, digest);
        return abi.encodePacked(r, s, v);
    }

    function _hashOrder(IReactor.Order memory order) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                ORDER_TYPEHASH,
                _hashRequest(order.request),
                keccak256(order.swapperSignature),
                order.swapper,
                order.filler,
                _hashOutputs(order.outputs)
            )
        );
    }

    function _hashRequest(IReactor.Request memory request) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                REQUEST_TYPEHASH,
                request.tokenIn,
                request.amountIn,
                _hashOutputs(request.outputs),
                request.deadline,
                request.nonce,
                request.protocol
            )
        );
    }

    function _hashOutputs(IReactor.Output[] memory outputs) internal pure returns (bytes32 outputsHash) {
        bytes32[] memory outputHashes = new bytes32[](outputs.length);
        for (uint256 i; i < outputs.length; ++i) {
            outputHashes[i] = keccak256(abi.encode(OUTPUT_TYPEHASH, outputs[i]));
        }
        outputsHash = keccak256(abi.encodePacked(outputHashes));
    }

    function _copyOutputs(IReactor.Output[] memory outputs)
        internal
        pure
        returns (IReactor.Output[] memory outputCopies)
    {
        outputCopies = new IReactor.Output[](outputs.length);
        for (uint256 i; i < outputs.length; ++i) {
            outputCopies[i] = outputs[i];
        }
    }

    function _swap(address, uint256 amountIn, uint256 amountOut)
        internal
        view
        returns (ILiquidLaneAdapter.Swap memory)
    {
        return ILiquidLaneAdapter.Swap({
            recipient: filler, tokenIn: address(rwa), amountIn: amountIn, amountOut: amountOut
        });
    }

    function _swapInput(address vault, uint256 amountIn, uint256 amountOut)
        internal
        view
        returns (IReactor.SwapInput memory)
    {
        return _swapInput(address(adapter), vault, amountIn, amountOut);
    }

    function _swapInput(address adapter_, address vault, uint256 amountIn, uint256 amountOut)
        internal
        view
        returns (IReactor.SwapInput memory)
    {
        return IReactor.SwapInput({adapter: adapter_, swap: _swap(vault, amountIn, amountOut)});
    }

    function _discountSwapInput(address vault, uint256 amountIn, uint256 amountOut)
        internal
        view
        returns (IReactor.DiscountSwapInput memory)
    {
        return _discountSwapInput(address(adapter), vault, amountIn, amountOut);
    }

    function _discountSwapInput(address adapter_, address, uint256 amountIn, uint256)
        internal
        view
        returns (IReactor.DiscountSwapInput memory)
    {
        return IReactor.DiscountSwapInput({
            adapter: adapter_,
            discountSwap: ILiquidLaneAdapter.DiscountSwap({
                discount: ILiquidLaneAdapter.Discount({
                    tokenToRedeem: address(rwa),
                    discount: 50_000,
                    signer: protocol,
                    protocol: protocol,
                    nonce: 1,
                    deadline: uint48(block.timestamp + 1 days)
                }),
                signerSignature: hex"1234",
                protocolDeadline: uint48(block.timestamp + 90)
            }),
            protocolSignature: hex"5678",
            recipient: filler,
            amountIn: amountIn
        });
    }
}

contract MockAdapterFactory {
    mapping(address adapter => bool status) public isEntity;

    function setEntity(address adapter, bool status) external {
        isEntity[adapter] = status;
    }
}

contract MockAdapter is ILiquidLaneAdapter {
    function version() external pure returns (uint64) {
        return 1;
    }

    mapping(address token => address account) internal _accounts;
    uint256 public swapCount;
    uint256 public signedSwapCount;
    uint256 public discountSwapCount;

    function setAccount(address vault, address token, address account) public {
        vault;
        _accounts[token] = account;
    }

    function getAccount(address vault, address token) public view returns (address) {
        vault;
        return _accounts[token];
    }

    function swap(ILiquidLaneAdapter.Swap calldata swap) public {
        address account = _accounts[swap.tokenIn];
        uint256 balance = ERC20(swap.tokenIn).balanceOf(address(this));
        require(account != address(0) && balance >= swap.amountIn, "missing rwa");
        ERC20(swap.tokenIn).transfer(account, swap.amountIn);
        ++swapCount;
    }

    function swap(ILiquidLaneAdapter.SignedSwap calldata signedSwap, bytes calldata) public {
        address account = _accounts[signedSwap.tokenIn];
        uint256 balance = ERC20(signedSwap.tokenIn).balanceOf(address(this));
        require(account != address(0) && balance >= signedSwap.amountIn, "missing rwa");
        ERC20(signedSwap.tokenIn).transfer(account, signedSwap.amountIn);
        ++signedSwapCount;
    }

    function swap(
        ILiquidLaneAdapter.DiscountSwap calldata discountSwap,
        bytes calldata,
        address recipient,
        uint256 amountIn
    ) public returns (uint256 amountOut) {
        address account = _accounts[discountSwap.discount.tokenToRedeem];
        uint256 balance = ERC20(discountSwap.discount.tokenToRedeem).balanceOf(address(this));
        require(account != address(0) && balance >= amountIn, "missing rwa");
        ERC20(discountSwap.discount.tokenToRedeem).transfer(account, amountIn);
        if (recipient != address(0)) {
            recipient.code.length;
        }
        ++discountSwapCount;
        return amountIn;
    }
}

contract MockERC20 is ERC20 {
    constructor(string memory name_, string memory symbol_) ERC20(name_, symbol_) {}

    function mint(address to, uint256 amount) public {
        _mint(to, amount);
    }
}

contract MockPermitWallet is IERC1271 {
    address internal immutable _first;
    address internal immutable _second;
    bytes32 internal _approved;

    constructor(address first, address second) {
        _first = first;
        _second = second;
    }

    function approveDigest(bytes32 digest) external {
        _approved = digest;
    }

    function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4) {
        if (signature.length == 0 && hash == _approved) return IERC1271.isValidSignature.selector;
        if (
            signature.length == 130 && ECDSA.recover(hash, signature[:65]) == _first
                && ECDSA.recover(hash, signature[65:]) == _second
        ) return IERC1271.isValidSignature.selector;
        return 0xffffffff;
    }
}

contract MockPermitToken is MockERC20, ERC20Permit, IERC20PermitBytes {
    constructor() MockERC20("RWA", "RWA") ERC20Permit("RWA") {}

    function digest(address owner, address spender, uint256 amount, uint256 deadline) public view returns (bytes32) {
        return _hashTypedDataV4(
            keccak256(
                abi.encode(
                    keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
                    owner,
                    spender,
                    amount,
                    nonces(owner),
                    deadline
                )
            )
        );
    }

    function permit(address owner, address spender, uint256 amount, uint256 deadline, bytes calldata signature)
        external
    {
        require(block.timestamp <= deadline);
        bytes32 hash = digest(owner, spender, amount, deadline);
        _useNonce(owner);
        require(IERC1271(owner).isValidSignature(hash, signature) == IERC1271.isValidSignature.selector);
        _approve(owner, spender, amount);
    }
}

contract MockApprovalERC20 is MockERC20 {
    uint256 public approveCalls;

    constructor(string memory name_, string memory symbol_) MockERC20(name_, symbol_) {}

    function approve(address spender, uint256 amount) public override returns (bool) {
        ++approveCalls;
        return super.approve(spender, amount);
    }
}

contract MockCallTarget {
    uint256 public calls;
    uint256 public lastValue;

    function record(uint256 value) public payable {
        ++calls;
        lastValue = value;
    }

    function revertAlways() public pure {
        revert("call failed");
    }
}

interface IReactorFullFill {
    function fill(
        IReactor.Order calldata order,
        bytes calldata protocolSignature,
        IReactor.SwapInput[] calldata swapInputs,
        IReactor.DiscountSwapInput[] calldata discountSwapInputs,
        bytes calldata executorData
    ) external;
}

contract ReentrantNativeRecipient is IExecutor {
    Reactor internal immutable _reactor;
    bytes internal _reentryCalldata;
    bool internal _entered;

    constructor(Reactor reactor_) {
        _reactor = reactor_;
    }

    function setReentry(bytes memory reentryCalldata) public {
        _reentryCalldata = reentryCalldata;
    }

    function execute(
        IReactor.Order calldata,
        IReactor.SwapInput[] calldata,
        IReactor.DiscountSwapInput[] calldata,
        bytes calldata
    ) public {}

    function fill(IReactor.Order calldata, bytes calldata, IReactor.SwapInput calldata, bytes calldata) external {}

    function fill(IReactor.Order calldata, bytes calldata, IReactor.SwapInput[] calldata, bytes calldata) external {}

    function fill(
        IReactor.Order calldata,
        bytes calldata,
        IReactor.SwapInput[] calldata,
        IReactor.DiscountSwapInput[] calldata,
        bytes calldata
    ) external {}

    function REACTOR() external view returns (address) {
        return address(_reactor);
    }

    function fillWithPermit(
        IReactor.Order calldata,
        bytes calldata,
        IReactor.SwapInput[] calldata,
        IReactor.DiscountSwapInput[] calldata,
        bytes memory,
        uint8,
        bytes32,
        bytes32
    ) external {}

    function fillWithPermitBytes(
        IReactor.Order calldata,
        bytes calldata,
        IReactor.SwapInput[] calldata,
        IReactor.DiscountSwapInput[] calldata,
        bytes calldata,
        bytes calldata
    ) external {}

    function initialize(address, address[] calldata) external {}

    function setCallers(address[] calldata) external {}

    function callers(uint256) external pure returns (address) {
        return address(0);
    }

    receive() external payable {
        if (_entered) {
            return;
        }
        _entered = true;

        (bool success, bytes memory returndata) = address(_reactor).call(_reentryCalldata);
        if (!success) {
            assembly ("memory-safe") {
                revert(add(returndata, 0x20), mload(returndata))
            }
        }
    }
}
