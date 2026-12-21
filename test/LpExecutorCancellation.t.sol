// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {ProposalRewardStatus} from "@core/interfaces/IMint.sol";
import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {LpExecutorTestBase} from "./LpExecutorTestBase.sol";

contract LpExecutorCancellationTest is LpExecutorTestBase {
    function testEmptyRoundCanBeCancelledOnceMintWindowOpens() public {
        _setActionReward(CREATION_PHASE, ACTION_ID, 1000e18, false);
        _atPhase(3);
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.RoundAfterMintWindow.selector,
                CREATION_PHASE,
                CREATION_PHASE - 1
            )
        );
        lpExecutor.cancelProposalReward(address(token), CREATION_PHASE, ACTION_ID);

        _atPhase(4);
        vm.prank(OUTSIDER);
        lpExecutor.cancelProposalReward(address(token), CREATION_PHASE, ACTION_ID);

        (, ProposalRewardStatus status) =
            mint.proposalRewardSettlement(address(token), CREATION_PHASE, ACTION_ID);
        require(status == ProposalRewardStatus.Cancelled, "terminal empty LP round cancelled");
        require(mint.cancelRewardCalls() == 1, "executor cancelled once");
        require(mint.lastCancelCaller() == address(lpExecutor), "Mint sees the executor as caller");

        vm.prank(MEMBER1);
        lpExecutor.cancelProposalReward(address(token), CREATION_PHASE, ACTION_ID);
        require(mint.cancelRewardCalls() == 1, "repeated cancellation is a Core no-op");
    }

    function testPositiveEffectiveAmountBlocksCancellation() public {
        _join(1, 100e18);
        _atPhase(4);

        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.ProposalRewardStillClaimable.selector,
                address(token),
                CREATION_PHASE,
                ACTION_ID
            )
        );
        lpExecutor.cancelProposalReward(address(token), CREATION_PHASE, ACTION_ID);
        require(mint.cancelRewardCalls() == 0, "positive participation never reaches Core cancellation");
    }

    function testPositiveAggregateWithOnlyZeroMemberSharesBlocksCancellation() public {
        _setActionReward(CREATION_PHASE, ACTION_ID, 1, false);
        _join(1, 100e18);
        _join(2, 100e18);
        _atPhase(4);

        (uint256 firstMint, uint256 firstBurn,) =
            lpExecutor.rewardDetail(address(token), CREATION_PHASE, ACTION_ID, 1);
        (uint256 secondMint, uint256 secondBurn,) =
            lpExecutor.rewardDetail(address(token), CREATION_PHASE, ACTION_ID, 2);
        require(firstMint == 0 && firstBurn == 0, "first member share rounds to zero");
        require(secondMint == 0 && secondBurn == 0, "second member share rounds to zero");

        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.ProposalRewardStillClaimable.selector,
                address(token),
                CREATION_PHASE,
                ACTION_ID
            )
        );
        lpExecutor.cancelProposalReward(address(token), CREATION_PHASE, ACTION_ID);
    }
}
