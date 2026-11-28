// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {SqrtPriceMath} from "v4-core/src/libraries/SqrtPriceMath.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {IPositionManager} from "v4-periphery/src/interfaces/IPositionManager.sol";
import {PositionInfo, PositionInfoLibrary} from "v4-periphery/src/libraries/PositionInfoLibrary.sol";
import {Actions} from "v4-periphery/src/libraries/Actions.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface IV1TimberlineLaunchpad {
    function unlockLp(uint256 launchId, address recipient) external;
}

/// @title WithdrawV1Genesis
/// @notice Unlocks V1 Genesis Position NFT #3251586 on/after 2026-12-24 22:02:27 UTC
///         and exits 100% of liquidity + accrued fees directly via Uniswap v4 PositionManager
///         with MEV slippage bounds (bypassing V1 harvestLpFees()).
contract WithdrawV1Genesis is Script {
    using PoolIdLibrary for PoolKey;
    using PositionInfoLibrary for PositionInfo;
    using StateLibrary for IPoolManager;

    address constant V1_LAUNCHPAD = 0x3791c1acce47A6763CCc9811922B2F8d611926d1;
    address constant POSITION_MANAGER = 0x7C5f5A4bBd8fD63184577525326123B519429bDc;
    address constant POOL_MANAGER = 0x498581fF718922c3f8e6A244956aF099B2652b2b;
    address constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant V1_TMBR = 0x8dc39de1EA51E50AadD1B6179143c9119681A817;

    uint256 constant V1_LAUNCH_ID = 1;
    uint256 constant V1_LP_TOKEN_ID = 3251586;
    uint64 constant UNLOCK_TIMESTAMP = 1798149747; // 2026-12-24 22:02:27 UTC

    function run() external {
        uint256 creatorPk = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address creator = vm.addr(creatorPk);
        address recipient = vm.envOr("V1_RECIPIENT", creator);
        uint256 slippageBps = vm.envOr("SLIPPAGE_BPS", uint256(100)); // 1.00% default MEV floor

        IPositionManager posm = IPositionManager(POSITION_MANAGER);
        IPoolManager pm = IPoolManager(POOL_MANAGER);

        (PoolKey memory key, PositionInfo info) = posm.getPoolAndPositionInfo(V1_LP_TOKEN_ID);
        uint128 liquidity = posm.getPositionLiquidity(V1_LP_TOKEN_ID);
        (uint160 sqrtPriceX96,,,) = pm.getSlot0(key.toId());

        uint160 sqrtLowerX96 = TickMath.getSqrtPriceAtTick(info.tickLower());
        uint160 sqrtUpperX96 = TickMath.getSqrtPriceAtTick(info.tickUpper());

        uint256 expected0;
        uint256 expected1;
        if (sqrtPriceX96 <= sqrtLowerX96) {
            expected0 = SqrtPriceMath.getAmount0Delta(sqrtLowerX96, sqrtUpperX96, liquidity, false);
        } else if (sqrtPriceX96 < sqrtUpperX96) {
            expected0 = SqrtPriceMath.getAmount0Delta(sqrtPriceX96, sqrtUpperX96, liquidity, false);
            expected1 = SqrtPriceMath.getAmount1Delta(sqrtLowerX96, sqrtPriceX96, liquidity, false);
        } else {
            expected1 = SqrtPriceMath.getAmount1Delta(sqrtLowerX96, sqrtUpperX96, liquidity, false);
        }

        uint128 amount0Min = uint128((expected0 * (10_000 - slippageBps)) / 10_000);
        uint128 amount1Min = uint128((expected1 * (10_000 - slippageBps)) / 10_000);

        console2.log("=== V1 Genesis Position #3251586 Status ===");
        console2.log("Creator / Signer:", creator);
        console2.log("Payout Recipient:", recipient);
        console2.log("Liquidity:", uint256(liquidity));
        console2.log("Expected Token0:", expected0);
        console2.log("Expected Token1:", expected1);

        if (block.timestamp < UNLOCK_TIMESTAMP) {
            uint256 remaining = UNLOCK_TIMESTAMP - block.timestamp;
            console2.log("LOCKED until 2026-12-24 22:02:27 UTC. Seconds remaining:", remaining);
            console2.log("Days remaining:", remaining / 86400);
            return;
        }

        bytes memory actions = abi.encodePacked(uint8(Actions.DECREASE_LIQUIDITY), uint8(Actions.TAKE_PAIR));
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(V1_LP_TOKEN_ID, uint256(liquidity), amount0Min, amount1Min, bytes(""));
        params[1] = abi.encode(key.currency0, key.currency1, recipient);

        uint256 usdcBefore = IERC20(USDC).balanceOf(recipient);
        uint256 tmbrBefore = IERC20(V1_TMBR).balanceOf(recipient);

        vm.startBroadcast(creatorPk);

        // 1. Transfer NFT #3251586 directly to creator (keeps unharvested fees attached to NFT)
        IV1TimberlineLaunchpad(V1_LAUNCHPAD).unlockLp(V1_LAUNCH_ID, creator);

        // 2. Unwind 100% of liquidity + accrued swap fees straight to recipient
        posm.modifyLiquidities(abi.encode(actions, params), block.timestamp + 300);

        vm.stopBroadcast();

        console2.log("=== V1 Genesis Withdrawal Complete ===");
        console2.log("USDC Received (6 dec):", IERC20(USDC).balanceOf(recipient) - usdcBefore);
        console2.log("TMBR Received (18 dec):", IERC20(V1_TMBR).balanceOf(recipient) - tmbrBefore);
    }
}
