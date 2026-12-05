// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IPhase} from "@core/interfaces/IPhase.sol";
import {IActionExecutorErrors} from "./interfaces/IActionExecutor.sol";

library GroupActionRoundAxis {
    uint256 private constant OFFSET_VERIFY_ROUND = 2;
    uint256 private constant OFFSET_MINT_ROUND = 3;

    function verifyRound(address phaseAddress) internal view returns (uint256) {
        return verifyRoundAtPhase(IPhase(phaseAddress).currentPhase());
    }

    function verifyRoundAtPhase(uint256 phase) internal pure returns (uint256) {
        return phase <= OFFSET_VERIFY_ROUND ? 0 : phase - OFFSET_VERIFY_ROUND;
    }

    function currentVerifyRound(address phaseAddress) internal view returns (uint256) {
        return currentVerifyRoundAtPhase(IPhase(phaseAddress).currentPhase());
    }

    function currentVerifyRoundAtPhase(uint256 phase) internal pure returns (uint256 round) {
        round = verifyRoundAtPhase(phase);
        if (round == 0) revert IActionExecutorErrors.RoundNotStarted(1, 0);
    }

    function verifyStartBlock(address phaseAddress, uint256 round) internal view returns (uint256 startBlock) {
        (startBlock,) = IPhase(phaseAddress).phaseInfo(round + OFFSET_VERIFY_ROUND);
    }

    function mintRound(address phaseAddress) internal view returns (uint256) {
        return mintRoundAtPhase(IPhase(phaseAddress).currentPhase());
    }

    function mintRoundAtPhase(uint256 phase) internal pure returns (uint256) {
        return phase <= OFFSET_MINT_ROUND ? 0 : phase - OFFSET_MINT_ROUND;
    }
}
