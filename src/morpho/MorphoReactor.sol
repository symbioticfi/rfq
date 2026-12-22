// SPDX-License-Identifier: BUSL-1.1
// Copyright (c) 2026 Symbiotic
pragma solidity ^0.8.28;

import {
    Authorization,
    Id,
    IMorpho,
    IMorphoRepayCallback,
    Market,
    MarketParams,
    Position,
    Signature
} from "src/oev/interfaces/IMorpho.sol";
import {IMorphoReactor, IMorphoReactorCallback} from "./interfaces/IMorphoReactor.sol";

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";

/// @title MorphoReactor
/// @notice Sells the collateral of a Morpho Blue loan to a filler and repays the loan with the payout, atomically.
/// @dev Borrowers authorize this contract on Morpho, which gives it full control of their positions. It therefore has no
/// owner, acts only on orders they signed, and calls only Morpho, the loan token, the signed filler and, to check a
/// signature, the borrower.
contract MorphoReactor is EIP712, IMorphoReactor, IMorphoRepayCallback, ReentrancyGuardTransient {
    using Math for uint256;
    using SafeERC20 for IERC20;

    bytes32 internal constant ORDER_TYPEHASH = keccak256(
        "Order(address borrower,address filler,bytes32 marketId,uint256 amountIn,uint256 amountOut,bool close,uint256 nonce,uint256 deadline)"
    );

    IMorpho public immutable MORPHO;

    mapping(address borrower => mapping(Id marketId => uint256 nonce)) public nonces;

    constructor(address morpho) EIP712("MorphoReactor", "1") {
        MORPHO = IMorpho(morpho);
    }

    /// @inheritdoc IMorphoReactor
    function invalidateNonce(Id marketId, uint256 nonce) external {
        if (nonce != nonces[msg.sender][marketId]++) revert InvalidNonce();
        emit InvalidateNonce(msg.sender, marketId, nonce);
    }

    /// @inheritdoc IMorphoReactor
    function execute(
        Order calldata order,
        bytes calldata signature,
        Signature calldata authorization,
        bytes calldata callbackData
    ) external nonReentrant {
        bytes32 orderHash = _hashTypedDataV4(keccak256(abi.encode(ORDER_TYPEHASH, order)));
        if (msg.sender != order.filler) revert NotFiller();
        if (block.timestamp > order.deadline) revert ExpiredOrder();
        if (order.nonce != nonces[order.borrower][order.marketId]++) revert InvalidNonce();
        if (!SignatureChecker.isValidSignatureNow(order.borrower, orderHash, signature)) revert InvalidSignature();

        _authorize(order, authorization);
        _settle(order, orderHash, callbackData);
    }

    /// @dev Repays the debt, which frees the collateral for the sale in the callback, then settles with the borrower.
    /// The proceeds are known only after the sale, so what they bring above the first repayment is repaid by a second one.
    function _settle(Order calldata order, bytes32 orderHash, bytes calldata callbackData) internal {
        MarketParams memory params = MORPHO.idToMarketParams(order.marketId);
        MORPHO.accrueInterest(params);
        bytes memory data = abi.encode(order, params, callbackData);
        uint256 repaid = _repay(order, params, order.close ? type(uint256).max : order.amountOut, data);

        IERC20 loanToken = IERC20(params.loanToken);
        uint256 excess = loanToken.balanceOf(address(this));
        Position memory position = MORPHO.position(order.marketId, order.borrower);
        if (order.close && position.collateral > 0) {
            MORPHO.withdrawCollateral(params, position.collateral, order.borrower, order.borrower);
        }
        if (excess > 0 && position.borrowShares > 0) {
            uint256 more = _repay(order, params, excess, "");
            repaid += more;
            excess -= more;
        }
        if (excess > 0) loanToken.safeTransfer(order.borrower, excess);
        emit Repay(orderHash, order.borrower, order.marketId, order.nonce, order.filler, repaid + excess, repaid);
    }

    /// @dev Repays `assets` of the debt, or all of it if that is less.
    function _repay(Order calldata order, MarketParams memory params, uint256 assets, bytes memory data)
        internal
        returns (uint256 repaid)
    {
        uint256 shares = MORPHO.position(order.marketId, order.borrower).borrowShares;
        uint256 debt = _debt(order.marketId, shares);
        bool isAll = assets >= debt;
        IERC20(params.loanToken).forceApprove(address(MORPHO), isAll ? debt : assets);
        (repaid,) = MORPHO.repay(params, isAll ? 0 : assets, isAll ? shares : 0, order.borrower, data);
    }

    /// @notice Called by Morpho during repay, after the debt is reduced and before the assets are collected.
    function onMorphoRepay(uint256 assets, bytes calldata data) external {
        if (msg.sender != address(MORPHO)) revert NotMorpho();
        (Order memory order, MarketParams memory params, bytes memory callbackData) =
            abi.decode(data, (Order, MarketParams, bytes));

        MORPHO.withdrawCollateral(params, order.amountIn, order.borrower, order.filler);
        IMorphoReactorCallback(order.filler).reactorCallback(params.loanToken, callbackData);
        uint256 payout = IERC20(params.loanToken).balanceOf(address(this));
        if (payout < order.amountOut) revert InsufficientOutput();
        if (payout < assets) revert NotRepaid();
    }

    /// @dev Submits the borrower's Morpho authorization of this contract unless it has one.
    function _authorize(Order calldata order, Signature calldata authorization) internal {
        if (MORPHO.isAuthorized(order.borrower, address(this))) return;
        uint256 nonce = MORPHO.nonce(order.borrower);
        MORPHO.setAuthorizationWithSig(
            Authorization(order.borrower, address(this), true, nonce, order.deadline), authorization
        );
    }

    /// @dev Morpho's own conversion of borrow shares: with virtual assets and shares, rounded up.
    function _debt(Id marketId, uint256 shares) internal view returns (uint256) {
        Market memory market = MORPHO.market(marketId);
        return shares.mulDiv(
            uint256(market.totalBorrowAssets) + 1, uint256(market.totalBorrowShares) + 1e6, Math.Rounding.Ceil
        );
    }
}
