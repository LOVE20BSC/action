// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IPhase} from "@core/interfaces/IPhase.sol";
import {IActionExecutorErrors} from "./interfaces/IActionExecutor.sol";

library ActionRoundAxis {
    uint256 private constant OFFSET_JOIN_ROUND = 1;

    function joinRound(address phaseAddress) internal view returns (uint256) {
        return joinRoundAtPhase(IPhase(phaseAddress).currentPhase());
    }

    function joinRoundAtPhase(uint256 phase) internal pure returns (uint256) {
        unchecked {
            return phase <= OFFSET_JOIN_ROUND ? 0 : phase - OFFSET_JOIN_ROUND;
        }
    }

    function currentJoinRound(address phaseAddress) internal view returns (uint256 round) {
        round = joinRound(phaseAddress);
        if (round == 0) revert IActionExecutorErrors.RoundNotStarted(1, 0);
    }
}
