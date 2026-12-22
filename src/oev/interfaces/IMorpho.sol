// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

/// @notice Morpho Blue market parameters.
struct MarketParams {
    address loanToken;
    address collateralToken;
    address oracle;
    address irm;
    uint256 lltv;
}

/// @notice Morpho Blue user position.
struct Position {
    uint256 supplyShares;
    uint128 borrowShares;
    uint128 collateral;
}

/// @notice Morpho Blue market state.
struct Market {
    uint128 totalSupplyAssets;
    uint128 totalSupplyShares;
    uint128 totalBorrowAssets;
    uint128 totalBorrowShares;
    uint128 lastUpdate;
    uint128 fee;
}

/// @notice Permission to manage the authorizer's positions, signed for Morpho.
struct Authorization {
    address authorizer;
    address authorized;
    bool isAuthorized;
    uint256 nonce;
    uint256 deadline;
}

/// @notice Signature format of Morpho authorizations.
struct Signature {
    uint8 v;
    bytes32 r;
    bytes32 s;
}

/// @notice Opaque Morpho market identifier.
type Id is bytes32;

/// @notice Minimal subset of the Morpho Blue interface used by the OEV solver and the Morpho reactor.
interface IMorpho {
    function idToMarketParams(Id id) external view returns (MarketParams memory);

    function position(Id id, address borrower) external view returns (Position memory);

    function market(Id id) external view returns (Market memory);

    function isAuthorized(address authorizer, address authorized) external view returns (bool);

    function nonce(address authorizer) external view returns (uint256);

    function setAuthorizationWithSig(Authorization memory authorization, Signature calldata signature) external;

    function accrueInterest(MarketParams memory marketParams) external;

    function repay(
        MarketParams memory marketParams,
        uint256 assets,
        uint256 shares,
        address onBehalf,
        bytes memory data
    ) external returns (uint256 assetsRepaid, uint256 sharesRepaid);

    function withdrawCollateral(MarketParams memory marketParams, uint256 assets, address onBehalf, address receiver)
        external;

    function liquidate(
        MarketParams memory marketParams,
        address borrower,
        uint256 seizedAssets,
        uint256 repaidShares,
        bytes calldata data
    ) external returns (uint256 assetsSeized, uint256 assetsRepaid);
}

/// @notice Callback invoked by Morpho during a liquidation when non-empty `data` is supplied.
interface IMorphoLiquidateCallback {
    function onMorphoLiquidate(uint256 repaidAssets, bytes calldata data) external;
}

/// @notice Callback invoked by Morpho during a repayment when non-empty `data` is supplied.
interface IMorphoRepayCallback {
    function onMorphoRepay(uint256 assets, bytes calldata data) external;
}
