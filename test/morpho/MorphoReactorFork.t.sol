// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Symbiotic
pragma solidity ^0.8.28;

import {IExecutor} from "src/interfaces/IExecutor.sol";
import {LiquidLaneMorphoExecutor} from "src/morpho/LiquidLaneMorphoExecutor.sol";
import {MorphoReactor} from "src/morpho/MorphoReactor.sol";
import {ILiquidLaneMorphoExecutor} from "src/morpho/interfaces/ILiquidLaneMorphoExecutor.sol";
import {IMorphoReactor} from "src/morpho/interfaces/IMorphoReactor.sol";
import {Id, IMorpho, Market, MarketParams, Signature} from "src/oev/interfaces/IMorpho.sol";

import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {StdStorage, Test, stdStorage} from "forge-std/Test.sol";

interface IMorphoLike is IMorpho {
    function createMarket(MarketParams memory params) external;
    function supply(MarketParams memory params, uint256 assets, uint256 shares, address onBehalf, bytes memory data)
        external;
    function supplyCollateral(MarketParams memory params, uint256 assets, address onBehalf, bytes memory data) external;
    function borrow(MarketParams memory params, uint256 assets, uint256 shares, address onBehalf, address receiver)
        external;
}

/// @dev A new market with a price of 1 on the real Morpho: 100 of collateral, 80 of debt.
contract MorphoReactorForkTest is Test {
    using stdStorage for StdStorage;

    IMorphoLike internal constant MORPHO = IMorphoLike(0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb);

    address internal borrower;
    uint256 internal borrowerKey;
    address internal caller = makeAddr("caller");

    ForkToken internal collateral;
    ForkToken internal loan;
    ForkVenue internal venue;
    MorphoReactor internal reactor;
    LiquidLaneMorphoExecutor internal executor;
    LiquidLaneMorphoExecutor internal other;
    MarketParams internal params;
    Id internal marketId;

    function setUp() external {
        string memory rpcUrl = vm.envOr("ETH_RPC_URL", string(""));
        if (bytes(rpcUrl).length == 0) {
            vm.skip(true, "ETH_RPC_URL not set");
        }

        vm.createSelectFork(rpcUrl);
        (borrower, borrowerKey) = makeAddrAndKey("borrower");
        collateral = new ForkToken();
        loan = new ForkToken();
        venue = new ForkVenue();
        loan.mint(address(venue), 1000 ether);
        address[] memory callers = new address[](1);
        callers[0] = caller;
        reactor = new MorphoReactor(address(MORPHO));
        address implementation = address(new LiquidLaneMorphoExecutor(address(reactor)));
        bytes memory init = abi.encodeCall(LiquidLaneMorphoExecutor.initialize, (address(this), callers));
        executor = LiquidLaneMorphoExecutor(payable(new ERC1967Proxy(implementation, init)));
        other = LiquidLaneMorphoExecutor(payable(new ERC1967Proxy(implementation, init)));

        params = MarketParams(address(loan), address(collateral), address(venue), address(0), 0.86e18);
        marketId = Id.wrap(keccak256(abi.encode(params)));
        MORPHO.createMarket(params);
        loan.mint(address(this), 1000 ether);
        loan.approve(address(MORPHO), 1000 ether);
        MORPHO.supply(params, 1000 ether, 0, address(this), "");
        collateral.mint(address(this), 100 ether);
        collateral.approve(address(MORPHO), 100 ether);
        MORPHO.supplyCollateral(params, 100 ether, borrower, "");
        vm.prank(borrower);
        MORPHO.borrow(params, 80 ether, 0, borrower, address(1));
    }

    function testPartialRepayment() external {
        _fill(_order(50 ether, 49 ether, false), 49 ether);
        _assertLoan(31 ether, 50 ether);
        assertEq(loan.balanceOf(borrower) + collateral.balanceOf(borrower), 0);
    }

    function testFullRepaymentLeavesCollateralInMorpho() external {
        _fill(_order(90 ether, 85 ether, false), 85 ether);
        _assertLoan(0, 10 ether);
        assertEq(loan.balanceOf(borrower), 5 ether);
    }

    function testCloseReturnsUnsoldCollateralAndExcess() external {
        _fill(_order(90 ether, 85 ether, true), 86 ether);
        _assertLoan(0, 0);
        assertEq(loan.balanceOf(borrower), 6 ether);
        assertEq(collateral.balanceOf(borrower), 10 ether);
        assertEq(loan.balanceOf(address(reactor)) + loan.balanceOf(address(executor)), 0);
    }

    function testRejectsBadPayouts() external {
        _reverts(IMorphoReactor.NotRepaid.selector, _order(50 ether, 49 ether, true), executor, 49 ether);
        _reverts(IMorphoReactor.InsufficientOutput.selector, _order(90 ether, 85 ether, true), executor, 84 ether);
    }

    /// @dev Proceeds above the signed minimum repay the rest of the debt before the borrower gets any.
    function testRepaysWithAllProceeds() external {
        loan.mint(address(executor), 1 ether); // not proceeds, so it stays
        uint256 snapshot = vm.snapshotState();
        _fill(_order(50 ether, 49 ether, false), 50 ether);
        _assertLoan(30 ether, 50 ether);
        vm.revertToState(snapshot);
        _fill(_order(90 ether, 79 ether, false), 82 ether);
        _assertLoan(0, 10 ether);
        assertEq(loan.balanceOf(borrower), 2 ether);
        assertEq(loan.balanceOf(address(reactor)), 0);
        assertEq(loan.balanceOf(address(executor)), 1 ether);
    }

    /// @dev Two orders signed at once, for different solvers: only one is filled.
    function testFillsOneOfTwoOpenOrders() external {
        IMorphoReactor.Order memory second = _order(20 ether, 19 ether, false);
        second.filler = address(other);
        _fill(_order(20 ether, 19 ether, false), 19 ether);
        _reverts(IMorphoReactor.InvalidNonce.selector, second, other, 19 ether);
    }

    function testRejectsForeignAlteredCancelledAndExpiredOrders() external {
        IMorphoReactor.Order memory order = _order(20 ether, 19 ether, false);
        _reverts(IMorphoReactor.NotFiller.selector, order, other, 19 ether);
        bytes memory signature = _sign(order);
        order.amountIn = 30 ether;
        (Signature memory authorization, IExecutor.Call[] memory calls) =
            (_authorization(order), _calls(order, 19 ether));
        vm.expectRevert(IMorphoReactor.InvalidSignature.selector);
        vm.prank(caller);
        executor.execute(order, signature, authorization, calls);

        vm.prank(borrower);
        reactor.invalidateNonce(marketId, 0);
        _reverts(IMorphoReactor.InvalidNonce.selector, order, executor, 19 ether);
        vm.warp(order.deadline + 1);
        _reverts(IMorphoReactor.ExpiredOrder.selector, order, executor, 19 ether);
    }

    function testRejectsForeignCallers() external {
        vm.expectRevert(IMorphoReactor.NotMorpho.selector);
        reactor.onMorphoRepay(0, "");
        vm.expectRevert(ILiquidLaneMorphoExecutor.NotCaller.selector);
        executor.execute(_order(1, 1, false), "", Signature(0, 0, 0), new IExecutor.Call[](0));
        vm.expectRevert(ILiquidLaneMorphoExecutor.NotReactor.selector);
        executor.reactorCallback(address(loan), "");
        vm.expectRevert(abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, caller));
        vm.prank(caller);
        executor.setCallers(new address[](0));
    }

    /// @dev The wstETH/USDT market: a token without return values, interest, and a second order without an authorization.
    function testRepaysExactDebtOnLiveMarket() external {
        marketId = Id.wrap(0xe7e9694b754c4d4f7e21faf7223f6fa71abaeb10296a4c43a54a7977149687d2);
        params = MORPHO.idToMarketParams(marketId);
        (collateral, loan) = (ForkToken(params.collateralToken), ForkToken(params.loanToken));
        deal(address(collateral), address(this), 10 ether);
        deal(address(loan), address(venue), 10_000e6);
        collateral.approve(address(MORPHO), 10 ether);
        MORPHO.supplyCollateral(params, 10 ether, borrower, "");
        vm.prank(borrower);
        MORPHO.borrow(params, 5000e6, 0, borrower, address(1));
        stdstore.target(address(MORPHO)).sig("nonce(address)").with_key(borrower).checked_write(3);

        IMorphoReactor.Order memory order = _order(1 ether, 1000e6, false);
        _fill(order, 1000e6 + 7);
        assertEq(loan.allowance(address(reactor), address(MORPHO)), 0);

        vm.warp(block.timestamp + 30 days);
        uint256 snapshot = vm.snapshotState();
        MORPHO.accrueInterest(params);
        Market memory market = MORPHO.market(marketId);
        uint256 debt = Math.mulDiv(
            MORPHO.position(marketId, borrower).borrowShares,
            uint256(market.totalBorrowAssets) + 1,
            uint256(market.totalBorrowShares) + 1e6,
            Math.Rounding.Ceil
        );
        vm.revertToState(snapshot);

        order = _order(3 ether, 4000e6, true);
        order.nonce = 1;
        _reverts(IMorphoReactor.NotRepaid.selector, order, executor, debt - 1);
        _fill(order, debt);
        _assertLoan(0, 0);
        assertEq(collateral.balanceOf(borrower), 6 ether);
        assertEq(loan.balanceOf(borrower), 0);
    }

    function _order(uint256 amountIn, uint256 amountOut, bool close)
        internal
        view
        returns (IMorphoReactor.Order memory)
    {
        return IMorphoReactor.Order(
            borrower, address(executor), marketId, amountIn, amountOut, close, 0, block.timestamp + 60
        );
    }

    function _fill(IMorphoReactor.Order memory order, uint256 payout) internal {
        (bytes memory signature, Signature memory authorization) = (_sign(order), _authorization(order));
        IExecutor.Call[] memory calls = _calls(order, payout);
        vm.prank(caller);
        executor.execute(order, signature, authorization, calls);
    }

    function _reverts(bytes4 reason, IMorphoReactor.Order memory order, LiquidLaneMorphoExecutor by, uint256 payout)
        internal
    {
        (bytes memory signature, Signature memory authorization) = (_sign(order), _authorization(order));
        IExecutor.Call[] memory calls = _calls(order, payout);
        vm.expectRevert(reason);
        vm.prank(caller);
        by.execute(order, signature, authorization, calls);
    }

    /// @dev Funds the venue and swaps there, as a route through a Liquid Lane adapter does.
    function _calls(IMorphoReactor.Order memory order, uint256 output)
        internal
        view
        returns (IExecutor.Call[] memory calls)
    {
        calls = new IExecutor.Call[](2);
        calls[0] = IExecutor.Call(
            address(collateral), 0, abi.encodeCall(collateral.transfer, (address(venue), order.amountIn))
        );
        calls[1] = IExecutor.Call(address(venue), 0, abi.encodeCall(venue.swap, (loan, output)));
    }

    function _sign(IMorphoReactor.Order memory order) internal view returns (bytes memory) {
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("MorphoReactor"),
                keccak256("1"),
                block.chainid,
                reactor
            )
        );
        bytes32 typehash = keccak256(
            "Order(address borrower,address filler,bytes32 marketId,uint256 amountIn,uint256 amountOut,bool close,uint256 nonce,uint256 deadline)"
        );
        (uint8 v, bytes32 r, bytes32 s) = _sign(domain, keccak256(abi.encode(typehash, order)));
        return abi.encodePacked(r, s, v);
    }

    function _authorization(IMorphoReactor.Order memory order) internal view returns (Signature memory) {
        if (MORPHO.isAuthorized(borrower, address(reactor))) return Signature(0, 0, 0);
        bytes32 domain =
            keccak256(abi.encode(keccak256("EIP712Domain(uint256 chainId,address verifyingContract)"), 1, MORPHO));
        bytes32 typehash = keccak256(
            "Authorization(address authorizer,address authorized,bool isAuthorized,uint256 nonce,uint256 deadline)"
        );
        (uint8 v, bytes32 r, bytes32 s) = _sign(
            domain, keccak256(abi.encode(typehash, borrower, reactor, true, MORPHO.nonce(borrower), order.deadline))
        );
        return Signature(v, r, s);
    }

    function _sign(bytes32 domain, bytes32 structHash) internal view returns (uint8, bytes32, bytes32) {
        return vm.sign(borrowerKey, keccak256(abi.encodePacked("\x19\x01", domain, structHash)));
    }

    function _assertLoan(uint256 debt, uint256 left) internal view {
        assertEq(MORPHO.position(marketId, borrower).borrowShares, debt * 1e6);
        assertEq(MORPHO.position(marketId, borrower).collateral, left);
    }
}

contract ForkToken is ERC20("Fork", "FORK") {
    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @dev Swap venue and the market's oracle.
contract ForkVenue {
    using SafeERC20 for ForkToken;

    function price() external pure returns (uint256) {
        return 1e36;
    }

    function swap(ForkToken output, uint256 amountOut) external {
        output.safeTransfer(msg.sender, amountOut);
    }
}
