// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IActionExecutorErrors} from "./interfaces/IActionExecutor.sol";

library RewardRoundWindow {
    // forge-lint: disable-next-item(require-revert-in-loop)
    function checkCreatedRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 createdRound
    ) internal pure {
        if (createdRound == 0) {
            revert IActionExecutorErrors.ActionNotCreated(tokenAddress, actionId);
        }
        if (round < createdRound) {
            revert IActionExecutorErrors.RoundBeforeActionCreated(round, createdRound);
        }
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function checkMintRound(
        uint256 round,
        uint256 mintRound
    ) internal pure {
        if (mintRound == 0) {
            revert IActionExecutorErrors.RoundNotStarted(1, 0);
        }
        if (round > mintRound) {
            revert IActionExecutorErrors.RoundAfterMintWindow(round, mintRound);
        }
    }

    function isActionCreatedAtRound(
        uint256 round,
        uint256 createdRound
    ) internal pure returns (bool) {
        return createdRound != 0 && round >= createdRound;
    }

    function isMintWindowOpen(
        uint256 round,
        uint256 mintRound
    ) internal pure returns (bool) {
        return mintRound != 0 && round <= mintRound;
    }
}
