// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {ProposalRewardStatus} from "@core/interfaces/IMint.sol";
import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {MemberRewardStatus} from "../src/interfaces/IMemberRewardExecutor.sol";
import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";

contract GroupActionExecutorCancellationTest is GroupActionExecutorTestBase {
    function testEmptyRoundCanBeCancelledOnceMintWindowOpens() public {
        _setProposalReward(address(token), CREATION_PHASE, ACTION_ID, PROPOSAL_REWARD);
        _atPhase(4);
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.RoundAfterMintWindow.selector,
                CREATION_PHASE,
                CREATION_PHASE - 1
            )
        );
        executor.cancelProposalReward(address(token), CREATION_PHASE, ACTION_ID);

        _atPhase(5);
        vm.prank(address(0xBEEF));
        executor.cancelProposalReward(address(token), CREATION_PHASE, ACTION_ID);

        (, ProposalRewardStatus status) =
            mint.proposalRewardSettlement(address(token), CREATION_PHASE, ACTION_ID);
        require(status == ProposalRewardStatus.Cancelled, "terminal empty group round cancelled");
        require(mint.cancelRewardCalls() == 1, "executor cancelled once");
        require(mint.lastCancelCaller() == address(executor), "Mint sees the executor as caller");

        vm.prank(MEMBER1);
        executor.cancelProposalReward(address(token), CREATION_PHASE, ACTION_ID);
        require(mint.cancelRewardCalls() == 1, "repeated cancellation is a Core no-op");
    }

    function testPositiveGeneratedRewardBlocksCancellation() public {
        _prepareRound();
        _setProposalReward(address(token), CREATION_PHASE, ACTION_ID, PROPOSAL_REWARD);
        _atPhase(4);
        uint256[] memory scores = new uint256[](2);
        scores[0] = 100;
        scores[1] = 60;
        _submitScores(scores, 2);

        require(
            executor.generatedActionReward(address(token), CREATION_PHASE, ACTION_ID) == PROPOSAL_REWARD,
            "verified action has a generated reward"
        );

        _atPhase(5);
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.ProposalRewardStillClaimable.selector,
                address(token),
                CREATION_PHASE,
                ACTION_ID
            )
        );
        executor.cancelProposalReward(address(token), CREATION_PHASE, ACTION_ID);
        require(mint.cancelRewardCalls() == 0, "positive generated reward never reaches Core cancellation");
    }

    function testPositiveGeneratedRewardWithOnlyZeroMemberSharesBlocksCancellation() public {
        _prepareRound();
        _setProposalReward(address(token), CREATION_PHASE, ACTION_ID, 1);
        _atPhase(4);
        uint256[] memory scores = new uint256[](2);
        scores[0] = 100;
        scores[1] = 60;
        _submitScores(scores, 2);
        require(
            executor.generatedActionReward(address(token), CREATION_PHASE, ACTION_ID) == 1,
            "verified action registered one unit"
        );

        _atPhase(5);
        (uint256 firstPending, uint256 firstMinted, MemberRewardStatus firstStatus) =
            executor.memberReward(address(token), CREATION_PHASE, ACTION_ID, MEMBER1_ID);
        (uint256 secondPending, uint256 secondMinted, MemberRewardStatus secondStatus) =
            executor.memberReward(address(token), CREATION_PHASE, ACTION_ID, MEMBER2_ID);
        require(
            firstPending == 0 && firstMinted == 0 && firstStatus == MemberRewardStatus.Unavailable,
            "first member share rounds to zero"
        );
        require(
            secondPending == 0 && secondMinted == 0 && secondStatus == MemberRewardStatus.Unavailable,
            "second member share rounds to zero"
        );

        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.ProposalRewardStillClaimable.selector,
                address(token),
                CREATION_PHASE,
                ACTION_ID
            )
        );
        executor.cancelProposalReward(address(token), CREATION_PHASE, ACTION_ID);
    }

    function testVerifiedZeroTotalScoreCanBeCancelled() public {
        _prepareRound();
        _atPhase(4);
        uint256[] memory scores = new uint256[](2);
        _submitScores(scores, 2);
        require(executor.isRoundVerified(address(token), CREATION_PHASE, ACTION_ID), "round verified");
        require(
            executor.generatedActionReward(address(token), CREATION_PHASE, ACTION_ID) == 0,
            "zero scores generate no reward"
        );

        _atPhase(5);
        vm.prank(address(0xBEEF));
        executor.cancelProposalReward(address(token), CREATION_PHASE, ACTION_ID);
        (, ProposalRewardStatus status) =
            mint.proposalRewardSettlement(address(token), CREATION_PHASE, ACTION_ID);
        require(status == ProposalRewardStatus.Cancelled, "verified zero-score round cancelled");
    }

    function testSiblingActionRewardDoesNotBlockCancellation() public {
        uint256 siblingActionId = ACTION_ID + 1;
        _createAction(siblingActionId);
        _fundTokenFor(VERIFIER, VERIFIER_STAKE);
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), siblingActionId, VERIFIER_ID, "sibling verifier");
        vote.setVotesNumByProposalId(address(token), CREATION_PHASE, siblingActionId, 1000e18);
        _castVotesForActionAt(
            siblingActionId,
            MEMBER1_ID,
            VERIFIER_ID,
            100e18,
            CREATION_PHASE
        );
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE * 2);
        _activateGroupOn(address(token), siblingActionId, GROUP_ID);
        _fundJoinTokenFor(MEMBER1, 100e18);
        _joinOn(address(token), siblingActionId, GROUP_ID, MEMBER1_ID, 100e18);
        _setProposalReward(address(token), CREATION_PHASE, siblingActionId, PROPOSAL_REWARD);

        _atPhase(4);
        uint256[] memory scores = new uint256[](1);
        scores[0] = 100;
        vm.prank(VERIFIER);
        executor.submitOriginScores(
            address(token),
            siblingActionId,
            VERIFIER_ID,
            GROUP_ID,
            0,
            scores,
            CREATION_PHASE
        );
        require(
            executor.generatedActionReward(address(token), CREATION_PHASE, siblingActionId)
                == PROPOSAL_REWARD,
            "sibling generated a positive reward"
        );
        require(
            executor.totalGeneratedActionReward(address(token), CREATION_PHASE) == PROPOSAL_REWARD,
            "community aggregate includes the sibling reward"
        );
        require(
            executor.generatedActionReward(address(token), CREATION_PHASE, ACTION_ID) == 0,
            "failed action has no generated reward"
        );

        _atPhase(5);
        vm.prank(address(0xBEEF));
        executor.cancelProposalReward(address(token), CREATION_PHASE, ACTION_ID);
        (, ProposalRewardStatus status) =
            mint.proposalRewardSettlement(address(token), CREATION_PHASE, ACTION_ID);
        require(status == ProposalRewardStatus.Cancelled, "sibling reward does not block failed action cancellation");
    }
}
