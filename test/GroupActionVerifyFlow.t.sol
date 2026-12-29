// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IGroupJoinErrors} from "../src/interfaces/IGroupJoin.sol";

import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {GroupActionCreationParams, IGroupActionExecutorErrors} from "../src/interfaces/IGroupActionExecutor.sol";
import {
    IGroupActionVerifyErrors,
    VerifierElectionStatus,
    VerifierStakeWithdrawalBlocker,
    VerifierStakeWithdrawalStatus
} from "../src/interfaces/IGroupActionVerify.sol";
import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";

contract GroupActionVerifyFlowTest is GroupActionExecutorTestBase {
    uint256 internal constant ACTION_2 = 22;
    uint256 internal constant VERIFIER2_ID = 10;

    address internal constant VERIFIER2 = address(0x1007);

    function testResumeKeepsTheDescriptionAndVotesAndBondsTheNewWin() external {
        _joinVerifierCandidate();
        _joinSecondCandidate();
        _castVotesFor(VERIFIER_ID, 70);

        _exitCandidate();
        _expectWithdrawalBlocked(VerifierStakeWithdrawalBlocker.VerifierLeadingCurrentRound, 2);
        _castVotesFor(VERIFIER2_ID, 90);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierNotCandidate.selector, VERIFIER_ID));
        _castVotesFor(VERIFIER_ID, 25);

        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierStakeUnsettled.selector, VERIFIER_ID));
        executor.resumeVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID);
        _withdrawStake();
        require(token.balanceOf(VERIFIER) == VERIFIER_STAKE, "settled the old stake in the exit round");

        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierCandidateHasVotes.selector, VERIFIER_ID, 2));
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID, "a different description");

        vm.prank(VERIFIER);
        executor.resumeVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID);
        (bool listed, string memory description) =
            executor.verifierCandidateByRound(address(token), 2, ACTION_ID, VERIFIER_ID);
        require(listed && keccak256(bytes(description)) == keccak256("verifier"), "resumed with the original text");
        require(executor.verifierStake(address(token), ACTION_ID, VERIFIER_ID) == VERIFIER_STAKE, "new stake locked");
        vm.prank(VERIFIER);
        executor.updateVerifierCandidateNextRound(address(token), ACTION_ID, VERIFIER_ID, "after resume");
        require(keccak256(bytes(_candidateDescription(2))) == keccak256("verifier"), "resumed text frozen this round");
        require(keccak256(bytes(_candidateDescription(3))) == keccak256("after resume"), "edit takes effect next round");

        _castVotesFor(VERIFIER_ID, 21);
        (uint256 verifierId, uint256 votes, VerifierElectionStatus election) =
            executor.verifierElectionByRound(address(token), 2, ACTION_ID);
        require(verifierId == VERIFIER_ID && votes == 91 && election == VerifierElectionStatus.Voting, "votes accumulate after resume");
        (uint256[] memory votedIds, uint256 total) = executor.votedVerifierIdsByRound(address(token), 2, ACTION_ID, 0, 10, false);
        require(total == 2 && votedIds[0] == VERIFIER_ID && votedIds[1] == VERIFIER2_ID, "resume preserves first-vote order");
        _exitCandidate();
        _expectWithdrawalBlocked(VerifierStakeWithdrawalBlocker.VerifierLeadingCurrentRound, 2);
        _atPhase(3);
        _expectWithdrawalBlocked(VerifierStakeWithdrawalBlocker.VerifierDutiesPending, 2);
    }

    function testDescriptionEditsKeepTheStakeVotesAndCurrentText() external {
        _joinVerifierCandidate();
        _castVerifierVotes();
        vm.prank(VERIFIER);
        executor.updateVerifierCandidateNextRound(address(token), ACTION_ID, VERIFIER_ID, "next text");
        require(executor.verifierStake(address(token), ACTION_ID, VERIFIER_ID) == VERIFIER_STAKE, "one deposit");
        require(keccak256(bytes(_candidateDescription(2))) == keccak256("verifier"), "current text frozen");
        vm.prank(VERIFIER);
        executor.updateVerifierCandidateNextRound(address(token), ACTION_ID, VERIFIER_ID, "latest next text");
        require(keccak256(bytes(_candidateDescription(3))) == keccak256("latest next text"), "next-round edit can be replaced");
        (uint256 verifierId, uint256 votes,) = executor.verifierElectionByRound(address(token), 2, ACTION_ID);
        require(verifierId == VERIFIER_ID && votes == 100e18, "edits preserve votes");
        _atPhase(3);
        vm.prank(VERIFIER);
        executor.updateVerifierCandidateNextRound(address(token), ACTION_ID, VERIFIER_ID, "round four");
        require(keccak256(bytes(_candidateDescription(3))) == keccak256("latest next text"), "next edit cannot change current round");
        require(keccak256(bytes(_candidateDescription(2))) == keccak256("verifier"), "historical text frozen");
    }

    function testTiesKeepWhoReachedTheVoteAmountFirst() external {
        _joinVerifierCandidate();
        _joinSecondCandidate();
        _castVotesFor(VERIFIER2_ID, 100);
        _castVotesFor(VERIFIER_ID, 100);
        (uint256 electedId,,) = executor.verifierElectionByRound(address(token), 2, ACTION_ID);
        require(electedId == VERIFIER2_ID, "earlier registration does not break a tie");
        _castVotesFor(VERIFIER_ID, 1);
        _castVotesFor(VERIFIER2_ID, 1);
        (electedId,,) = executor.verifierElectionByRound(address(token), 2, ACTION_ID);
        require(electedId == VERIFIER_ID, "incumbent retains tied tally");
        (, uint256 total) = executor.electedRoundsByVerifierId(address(token), ACTION_ID, VERIFIER_ID, 0, 10, false);
        require(total == 0, "current leader is not final history");
        _atPhase(3);
        (uint256[] memory rounds, uint256 finalTotal) =
            executor.electedRoundsByVerifierId(address(token), ACTION_ID, VERIFIER_ID, 0, 10, false);
        require(finalTotal == 1 && rounds[0] == 2, "final winner saved without another vote");
        (, total) = executor.electedRoundsByVerifierId(address(token), ACTION_ID, VERIFIER2_ID, 0, 10, false);
        require(total == 0, "temporary winner owes no duty");
    }

    function testOnlyTheElectedVerifierCanSubmitThroughoutTheWholePeriod() external {
        _joinVerifierCandidate();
        _joinSecondCandidate();
        _castVotesFor(VERIFIER_ID, 100);
        _castVotesFor(VERIFIER2_ID, 99);
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        _activateGroup();
        _fundJoinTokenFor(MEMBER1, 1e18);
        _join(MEMBER1_ID, 1e18, 0);
        _atPhase(4);
        for (uint256 offset = 0; offset < PHASE_BLOCKS; offset += PHASE_BLOCKS - 1) {
            vm.roll(4 * PHASE_BLOCKS + offset);
            vm.prank(VERIFIER2);
            vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierNotElected.selector, VERIFIER2_ID, 2));
            executor.submitOriginScores(address(token), ACTION_ID, VERIFIER2_ID, GROUP_ID, 0, _scores(100), 2);
        }
        _submitScores(_scores(100), 2);
        require(executor.isRoundVerified(address(token), 2, ACTION_ID), "winner has the entire period");
    }

    function testExitingKeepsVotesAndOldVerificationRights() external {
        _prepareRound();
        _expectWithdrawalBlocked(VerifierStakeWithdrawalBlocker.VerifierCandidateStillListed, 0);
        _exitCandidate();
        (bool listed,) = executor.verifierCandidateByRound(address(token), 3, ACTION_ID, VERIFIER_ID);
        require(!listed, "exit removes candidacy immediately");
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierNotCandidate.selector, VERIFIER_ID));
        _castVotesForAt(VERIFIER_ID, 1, 3);
        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierNotCandidate.selector, VERIFIER_ID));
        executor.updateVerifierCandidateNextRound(address(token), ACTION_ID, VERIFIER_ID, "exited candidate");
        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierStakeUnsettled.selector, VERIFIER_ID));
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID, "unsettled candidate");
        _expectWithdrawalBlocked(VerifierStakeWithdrawalBlocker.VerifierDutiesPending, 2);

        _atPhase(4);
        _submitScores(_scores(0, 0), 2);
        _assertElection(2, VERIFIER_ID, VerifierElectionStatus.Completed);
        _withdrawStake();
        (listed,) = executor.verifierCandidateByRound(address(token), 4, ACTION_ID, VERIFIER_ID);
        require(!listed, "withdrawal does not relist the candidate");
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID, "new description");
        (listed,) = executor.verifierCandidateByRound(address(token), 4, ACTION_ID, VERIFIER_ID);
        require(listed, "settlement allows an immediate rejoin");
        require(keccak256(bytes(_candidateDescription(2))) == keccak256("verifier"), "history keeps the old description");
    }

    function testZeroVoteCandidateCanRejoinWithNewTextInTheExitRound() external {
        _joinVerifierCandidate();
        vm.prank(VERIFIER);
        executor.updateVerifierCandidateNextRound(address(token), ACTION_ID, VERIFIER_ID, "scheduled before exit");
        _exitCandidate();
        _withdrawStake();
        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierCandidateHasNoVotes.selector, VERIFIER_ID, 2));
        executor.resumeVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID);
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID, "new zero-vote description");

        require(keccak256(bytes(_candidateDescription(2))) == keccak256("new zero-vote description"), "new text takes effect now");
        require(keccak256(bytes(_candidateDescription(3))) == keccak256("new zero-vote description"), "new text replaces the old scheduled edit");
        _castVerifierVotes();
        (uint256 electedId, uint256 votes,) = executor.verifierElectionByRound(address(token), 2, ACTION_ID);
        require(electedId == VERIFIER_ID && votes == 100e18, "accepts votes again in the same round");
    }

    function testEmptyRosterCannotReleaseCurrentOrJoiningRoundWinner() external {
        _joinVerifierCandidate();
        _castVerifierVotes();
        _exitCandidate();
        _assertElection(2, VERIFIER_ID, VerifierElectionStatus.Voting);
        _expectWithdrawalBlocked(VerifierStakeWithdrawalBlocker.VerifierLeadingCurrentRound, 2);

        _atPhase(3);
        _assertElection(2, VERIFIER_ID, VerifierElectionStatus.Pending);
        _expectWithdrawalBlocked(VerifierStakeWithdrawalBlocker.VerifierDutiesPending, 2);

        _atPhase(4);
        _assertElection(2, VERIFIER_ID, VerifierElectionStatus.NotRequired);
        _assertElection(3, 0, VerifierElectionStatus.NoWinner);
        VerifierStakeWithdrawalStatus memory status = _stakeStatus();
        require(status.canWithdraw && status.punishmentAmount == 0 && status.failedRounds.length == 0, "no task no penalty");
        _withdrawStake();
        require(token.balanceOf(VERIFIER) == VERIFIER_STAKE, "empty after joining closes is exempt");
    }

    function testExitedNonleaderKeepsHistoricalDescriptionAndVotes() external {
        _joinVerifierCandidate();
        _joinSecondCandidate();
        _castVotesFor(VERIFIER_ID, 70);
        _castVotesFor(VERIFIER2_ID, 90);
        _exitCandidate();
        _withdrawStake();

        (uint256[] memory ids, uint256 total) = executor.verifierCandidateIdsByRound(address(token), 2, ACTION_ID, 0, 10, false);
        require(total == 1 && ids[0] == VERIFIER2_ID, "candidate roster keeps the remaining candidate");
        (ids, total) = executor.verifierCandidateIdsByRound(address(token), 2, ACTION_ID, 1, 10, false);
        require(total == 1 && ids.length == 0, "offset past the roster still gives its size");
        (ids, total) = executor.votedVerifierIdsByRound(address(token), 2, ACTION_ID, 0, 0, false);
        require(total == 2 && ids.length == 0, "count-only returns the size of the vote ledger");
        (ids, total) = executor.votedVerifierIdsByRound(address(token), 2, ACTION_ID, 0, 10, true);
        require(total == 2 && ids[0] == VERIFIER2_ID && ids[1] == VERIFIER_ID, "vote ledger keeps both candidates");
        uint256[] memory votes = executor.voteAmountsByVerifierIds(address(token), 2, ACTION_ID, ids);
        require(votes[0] == 90 && votes[1] == 70, "exit preserves both vote totals");
        (uint256[] memory voters,,) = executor.voterIdsByVerifierId(address(token), 2, ACTION_ID, VERIFIER_ID, 0, 10, false);
        require(voters.length == 1 && voters[0] == MEMBER1_ID, "exit preserves voters");

        _atPhase(3);
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID, "fresh");
        (bool listed, string memory description) = executor.verifierCandidateByRound(address(token), 2, ACTION_ID, VERIFIER_ID);
        require(!listed && keccak256(bytes(description)) == keccak256("verifier"), "keeps the round-end roster and the text voters saw");
        require(keccak256(bytes(_candidateDescription(3))) == keccak256("fresh"), "the new round has its own text");
    }

    function testOldFailureBlocksNewVotesOnlyUntilTheStakeIsSettled() external {
        _prepareRound();
        _atPhase(10);
        uint256 before = token.balanceOf(address(executor));
        VerifierStakeWithdrawalStatus memory status = _stakeStatus();
        require(status.punishmentAmount == 12e18 && status.failedRounds[0] == 2, "penalty is derived without a transaction");
        _expectOverdueVote(10);
        require(token.balanceOf(address(executor)) == before, "voting does not burn");
        require(executor.verifierStake(address(token), ACTION_ID, VERIFIER_ID) == VERIFIER_STAKE, "stake intact until withdrawal");
        _exitCandidate();
        _withdrawStake();
        require(token.balanceOf(VERIFIER) == 28e18, "one failure is one third of maximum ratio");
        require(token.balanceOf(address(executor)) == before - VERIFIER_STAKE, "burn and refund consume the stake");
        _expectWithdrawalBlocked(VerifierStakeWithdrawalBlocker.NoOutstandingVerifierStake, 0);
        _assertElection(2, VERIFIER_ID, VerifierElectionStatus.Failed);

        token.mint(VERIFIER, 12e18);
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID, "fresh stake");
        status = _stakeStatus();
        require(status.stakeStartRound == 10 && status.failedRounds.length == 0 && status.punishmentAmount == 0, "prior failure excluded");
        _castVotesForAt(VERIFIER_ID, 1, 10);
        _assertElection(10, VERIFIER_ID, VerifierElectionStatus.Voting);
        _assertElection(2, VERIFIER_ID, VerifierElectionStatus.Failed);
    }

    function testThreePendingWinsBlockAFourthButRemainingWorkStillReducesPenalty() external {
        _prepareRound();
        _castVotesForAt(VERIFIER_ID, 100, 3);
        _atPhase(4);
        _castVotesForAt(VERIFIER_ID, 100, 4);
        _atPhase(5);
        _expectOverdueVote(5);
        _exitCandidate();
        VerifierStakeWithdrawalStatus memory status = _stakeStatus();
        require(status.failedRounds.length == 1 && status.failedRounds[0] == 2, "one overdue");
        require(status.pendingRounds.length == 2 && status.pendingRounds[0] == 3 && status.pendingRounds[1] == 4, "two pending");
        _expectWithdrawalBlocked(VerifierStakeWithdrawalBlocker.VerifierDutiesPending, 3);

        _submitScores(_scores(100, 100), 3);
        _atPhase(6);
        _submitScores(_scores(100, 100), 4);
        status = _stakeStatus();
        require(status.canWithdraw && status.pendingRounds.length == 0 && status.refundAmount == 28e18, "remaining duties resolved");
        _withdrawStake();
        require(token.balanceOf(VERIFIER) == 28e18, "finishing the other duties avoids their two shares");
        (uint256[] memory rounds, uint256 total) =
            executor.electedRoundsByVerifierId(address(token), ACTION_ID, VERIFIER_ID, 0, 10, true);
        require(total == 3 && rounds[0] == 4 && rounds[1] == 3 && rounds[2] == 2, "actual election history");
    }

    function testFuzzPenaltyCountsOnlyFailedDuties(uint8 completedMask) external {
        _prepareRound();
        _castVotesForAt(VERIFIER_ID, 100, 3);
        _atPhase(4);
        _castVotesForAt(VERIFIER_ID, 100, 4);
        _exitCandidate();
        uint256 failures;
        for (uint256 bit = 0; bit < 3; bit++) {
            _atPhase(4 + bit);
            if ((uint256(completedMask) & (uint256(1) << bit)) != 0) _submitScores(_scores(100, 100), 2 + bit);
            else failures++;
        }
        _atPhase(7);
        uint256 amount = 12e18 * failures;
        VerifierStakeWithdrawalStatus memory status = _stakeStatus();
        require(status.canWithdraw && status.failedRounds.length == failures && status.punishmentAmount == amount, "failed duties determine penalty");
        _withdrawStake();
        require(token.balanceOf(VERIFIER) == VERIFIER_STAKE - amount, "linear penalty refunds remainder");
    }

    function testFuzzPenaltyRoundsOnceEvenWhenItBecomesZero(uint96 stakeSeed, uint64 ratioSeed) external {
        uint256 collateral = uint256(stakeSeed);
        uint256 ratio = uint256(ratioSeed) % (PRECISION - 1) + 1;
        _prepareFailedDutyOnSecondAction(collateral, ratio);
        VerifierStakeWithdrawalStatus memory status =
            executor.verifierStakeWithdrawalStatus(address(token), ACTION_2, VERIFIER_ID);
        uint256 expected = collateral * ratio / (3 * PRECISION);
        require(status.punishmentAmount == expected && status.failedRounds.length == 1, "single final rounding");
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierOverdue.selector, VERIFIER_ID, 2));
        _castVotesForActionAt(ACTION_2, MEMBER1_ID, VERIFIER_ID, 1, 5);
        uint256 before = token.balanceOf(VERIFIER);
        vm.prank(VERIFIER);
        executor.exitVerifierCandidate(address(token), ACTION_2, VERIFIER_ID);
        vm.prank(VERIFIER);
        executor.withdrawVerifierStake(address(token), ACTION_2, VERIFIER_ID);
        require(token.balanceOf(VERIFIER) == before + collateral - expected, "refund based on the final rounding");
    }

    function testZeroStakeMustBeSettledBeforeRejoiningAfterAFailedDuty() external {
        _prepareFailedDutyOnSecondAction(0, 9e17);
        vm.prank(VERIFIER);
        executor.exitVerifierCandidate(address(token), ACTION_2, VERIFIER_ID);
        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierStakeUnsettled.selector, VERIFIER_ID));
        executor.joinVerifierCandidate(address(token), ACTION_2, VERIFIER_ID, "rejoin");

        VerifierStakeWithdrawalStatus memory status =
            executor.verifierStakeWithdrawalStatus(address(token), ACTION_2, VERIFIER_ID);
        require(status.canWithdraw && status.failedRounds[0] == 2, "the zero stake still covers the failed duty");
        require(status.refundAmount == 0 && status.punishmentAmount == 0, "settlement moves no tokens");
        vm.prank(VERIFIER);
        executor.withdrawVerifierStake(address(token), ACTION_2, VERIFIER_ID);
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), ACTION_2, VERIFIER_ID, "rejoin");
        _castVotesForActionAt(ACTION_2, MEMBER1_ID, VERIFIER_ID, 1, 5);

        (uint256 verifierId,, VerifierElectionStatus election) = executor.verifierElectionByRound(address(token), 2, ACTION_2);
        require(verifierId == VERIFIER_ID && election == VerifierElectionStatus.Failed, "history retains the failed duty");
        status = executor.verifierStakeWithdrawalStatus(address(token), ACTION_2, VERIFIER_ID);
        require(status.stakeStartRound == 5 && status.failedRounds.length == 0, "new zero stake excludes the old duty");
    }

    function _prepareFailedDutyOnSecondAction(uint256 collateral, uint256 ratio) private {
        GroupActionCreationParams memory params = _groupCreationParams();
        params.verifierStakeAmount = collateral;
        params.verifierPunishmentRatio = ratio;
        _createActionWith(ACTION_2, abi.encode(params));
        vote.setVotesNumByProposalId(address(token), 2, ACTION_2, 1000e18);
        if (collateral != 0) _fundTokenFor(VERIFIER, collateral);
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), ACTION_2, VERIFIER_ID, "rounding");
        _castVotesForActionAt(ACTION_2, MEMBER1_ID, VERIFIER_ID, 1, 2);
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        vm.prank(GROUP_OWNER);
        groupManager.activateGroup(address(token), ACTION_2, GROUP_ID, "group");
        _fundJoinTokenFor(MEMBER1, 1e18);
        vm.prank(MEMBER1);
        groupJoin.join(address(token), ACTION_2, GROUP_ID, MEMBER1_ID, 1e18, 0, new string[](0));
        _atPhase(5);
    }

    function testCandidatesCanKeepWinningWithoutALifetimeLimit() external {
        _joinVerifierCandidate();
        for (uint256 round = 2; round < 10; round++) {
            _atPhase(round);
            _castVotesForAt(VERIFIER_ID, 1, round);
        }
        _atPhase(10);
        (uint256[] memory rounds, uint256 total) =
            executor.electedRoundsByVerifierId(address(token), ACTION_ID, VERIFIER_ID, 2, 3, false);
        require(total == 8 && rounds.length == 3 && rounds[0] == 4 && rounds[2] == 6, "paginated final history across empty rounds");
        require(_stakeStatus().failedRounds.length == 0, "empty completed joining periods are not failures");
    }

    function _joinSecondCandidate() internal {
        memberNFT.setOwner(VERIFIER2_ID, VERIFIER2);
        stake.setGovPower(address(token), VERIFIER2_ID, 100e18);
        _fundVerifierStakeFor(VERIFIER2);
        vm.prank(VERIFIER2);
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER2_ID, "second");
    }

    function _assertNotListed(uint256 round, uint256 verifierId) private view {
        (bool listed, string memory description) = executor.verifierCandidateByRound(address(token), round, ACTION_ID, verifierId);
        require(!listed && bytes(description).length == 0, "absent candidate has no description for the round");
    }

    function _candidateDescription(uint256 round) private view returns (string memory description) {
        (, description) = executor.verifierCandidateByRound(address(token), round, ACTION_ID, VERIFIER_ID);
    }

    function _stakeStatus() private view returns (VerifierStakeWithdrawalStatus memory) {
        return executor.verifierStakeWithdrawalStatus(address(token), ACTION_ID, VERIFIER_ID);
    }

    function _exitCandidate() private {
        vm.prank(VERIFIER);
        executor.exitVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID);
    }

    function _withdrawStake() private {
        vm.prank(VERIFIER);
        executor.withdrawVerifierStake(address(token), ACTION_ID, VERIFIER_ID);
    }

    function _expectWithdrawalBlocked(VerifierStakeWithdrawalBlocker blocker, uint256 blockingRound) private {
        VerifierStakeWithdrawalStatus memory status = _stakeStatus();
        require(!status.canWithdraw && status.blocker == blocker, "view describes the withdrawal blocker");
        bytes memory expectedError;
        if (blocker == VerifierStakeWithdrawalBlocker.NoOutstandingVerifierStake) {
            expectedError = abi.encodeWithSelector(IGroupActionVerifyErrors.NoOutstandingVerifierStake.selector, VERIFIER_ID);
        } else if (blocker == VerifierStakeWithdrawalBlocker.VerifierCandidateStillListed) {
            expectedError = abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierCandidateStillListed.selector, VERIFIER_ID);
        } else if (blocker == VerifierStakeWithdrawalBlocker.VerifierLeadingCurrentRound) {
            expectedError = abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierLeadingCurrentRound.selector, VERIFIER_ID, blockingRound);
        } else {
            expectedError = abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierDutiesPending.selector, VERIFIER_ID, blockingRound);
        }
        vm.prank(VERIFIER);
        vm.expectRevert(expectedError);
        executor.withdrawVerifierStake(address(token), ACTION_ID, VERIFIER_ID);
    }

    function _expectOverdueVote(uint256 round) private {
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierOverdue.selector, VERIFIER_ID, 2));
        _castVotesForAt(VERIFIER_ID, 1, round);
    }

    function _assertElection(uint256 round, uint256 expectedId, VerifierElectionStatus expectedStatus) private view {
        (uint256 verifierId,, VerifierElectionStatus status) = executor.verifierElectionByRound(address(token), round, ACTION_ID);
        require(verifierId == expectedId && status == expectedStatus, "winner and duty status");
    }

    function testDelayedScoresCannotCarryOverToTheSameVerifierAndGroup() external {
        _prepareRound();
        _castVotesForAt(VERIFIER_ID, 100, 3);
        _atPhase(4);
        uint256 round = executor.currentVerifyRound();
        _assertElection(round, VERIFIER_ID, VerifierElectionStatus.Pending);
        uint256[] memory scores = _scores(80, 90);
        bytes memory delayed = abi.encodeCall(
            executor.submitOriginScores, (address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 0, scores, round)
        );

        _atPhase(5);
        uint256 next = executor.currentVerifyRound();
        _assertElection(next, VERIFIER_ID, VerifierElectionStatus.Pending);
        vm.prank(VERIFIER);
        (bool success, bytes memory reason) = address(executor).call(delayed);
        require(!success, "delayed submission reverted");
        require(
            keccak256(reason) == keccak256(abi.encodeWithSelector(IGroupActionVerifyErrors.RoundNotCurrent.selector, round, next)),
            "expected and current verification rounds"
        );
        require(executor.verifiedMemberCount(address(token), next, ACTION_ID, GROUP_ID) == 0, "cursor preserved");
        require(executor.totalActionFinalScore(address(token), next, ACTION_ID) == 0, "no scores recorded");
        (uint256 score, bool verified) = executor.originScore(address(token), next, ACTION_ID, MEMBER1_ID);
        require(score == 0 && !verified, "member still pending");

        _submitScores(scores, next);
        (score, verified) = executor.originScore(address(token), next, ACTION_ID, MEMBER1_ID);
        require(score == 80 && verified, "same batch accepted for current round");
        _assertElection(next, VERIFIER_ID, VerifierElectionStatus.Completed);
        _assertElection(round, VERIFIER_ID, VerifierElectionStatus.Failed);
    }

    function testOriginScoreSubmissionReverts() external {
        _prepareRound();
        _atPhase(4);

        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.RoundNotCurrent.selector, 0, 2));
        _submitScores(_scores(100), 0);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.RoundNotCurrent.selector, 3, 2));
        _submitScores(_scores(100), 3);

        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.OriginScoresEmpty.selector));
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 0, new uint256[](0), 2);

        uint256[] memory overMax = new uint256[](1);
        overMax[0] = 101;
        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.ScoreLimitExceeded.selector, 0, 101, 100));
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 0, overMax, 2);

        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.StartIndexMismatch.selector, 0, 1));
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 1, _scores(100), 2);

        uint256[] memory tooMany = new uint256[](3);
        tooMany[0] = 100;
        tooMany[1] = 90;
        tooMany[2] = 80;
        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.ScoreCountExceeded.selector, 0, 3, 2));
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 0, tooMany, 2);

        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, VERIFIER_ID));
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 0, _scores(100), 2);

        vm.prank(MEMBER2);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierNotElected.selector, MEMBER2_ID, 2)
        );
        executor.submitOriginScores(address(token), ACTION_ID, MEMBER2_ID, GROUP_ID, 0, _scores(100), 2);

        _submitScores(_scores(100), 2);

        vm.prank(MEMBER2);
        vm.expectRevert(
            abi.encodeWithSelector(
                IGroupActionVerifyErrors.VerifierNotElected.selector, MEMBER2_ID, 2
            )
        );
        executor.submitOriginScores(address(token), ACTION_ID, MEMBER2_ID, GROUP_ID, 1, _scores(90), 2);

        uint256[] memory overMaxByOther = new uint256[](1);
        overMaxByOther[0] = 101;
        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.ScoreLimitExceeded.selector, 0, 101, 100));
        executor.submitOriginScores(address(token), ACTION_ID, MEMBER2_ID, GROUP_ID, 0, overMaxByOther, 2);

        uint256[] memory secondBatch = new uint256[](1);
        secondBatch[0] = 90;
        _setProposalReward(address(token), 2, ACTION_ID, PROPOSAL_REWARD);
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 1, secondBatch, 2);
        require(executor.isRoundVerified(address(token), 2, ACTION_ID), "round verified");

        uint256[] memory again = new uint256[](1);
        again[0] = 50;
        vm.prank(VERIFIER);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionVerifyErrors.GroupVerificationAlreadyComplete.selector, GROUP_ID, uint256(2))
        );
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 2, again, 2);

        (uint256[] memory actionIds, uint256 actionCount) =
            executor.actionIdsWithGeneratedActionReward(address(token), 2, 0, 1, false);
        require(actionCount == 1 && actionIds[0] == ACTION_ID, "one source action after scoring retry");
        require(
            executor.totalGeneratedActionReward(address(token), 2) == PROPOSAL_REWARD, "round reward counted once"
        );
        uint256 groupReward = executor.totalGeneratedActionRewardByGroupId(address(token), 2, GROUP_ID);
        require(groupReward == PROPOSAL_REWARD, "group action counted once after a multi-batch verification");
        require(
            executor.totalGeneratedActionRewardByVerifierId(address(token), 2, VERIFIER_ID) == PROPOSAL_REWARD,
            "verifier reward counted once"
        );
    }

    function testSchemaAndVerificationInfoFlow() external {
        string[] memory keys = new string[](2);
        keys[0] = "name";
        keys[1] = "city";
        string[] memory descriptions = new string[](2);
        descriptions[0] = "n";
        descriptions[1] = "c";
        _createActionWith(ACTION_2, _targetDataWithSchema(keys, descriptions));

        (string[] memory schemaKeys, string[] memory schemaDescriptions) =
            groupJoin.verificationSchema(address(token), ACTION_2);
        require(schemaKeys.length == 2 && schemaDescriptions.length == 2, "schema stored");
        require(keccak256(bytes(schemaKeys[0])) == keccak256(bytes("name")), "schema key");

        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE * 5);
        vote.setVotesNumByProposalId(address(token), 2, ACTION_2, 1000e18);
        _activateGroupOn(address(token), ACTION_2, GROUP_ID);
        _fundJoinTokenFor(MEMBER1, 10e18);

        string[] memory shortInfos = new string[](1);
        shortInfos[0] = "alice";
        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.VerificationInfoLengthMismatch.selector, 2, 1));
        groupJoin.join(address(token), ACTION_2, GROUP_ID, MEMBER1_ID, 1e18, 0, shortInfos);

        string[] memory infos = new string[](2);
        infos[0] = "alice";
        infos[1] = "sh";
        vm.prank(MEMBER1);
        groupJoin.join(address(token), ACTION_2, GROUP_ID, MEMBER1_ID, 1e18, 0, infos);

        require(
            keccak256(bytes(_verificationValue(address(token), ACTION_2, MEMBER1_ID, "name")))
                == keccak256(bytes("alice")),
            "value by key"
        );
        (string[] memory valueKeys, string[] memory values) =
            groupJoin.verificationInfosByRound(address(token), executor.currentJoinRound(), ACTION_2, MEMBER1_ID);
        require(valueKeys.length == 2 && keccak256(bytes(values[1])) == keccak256(bytes("sh")), "infos latest");
        (valueKeys, values) = groupJoin.verificationInfosByRound(address(token), 2, ACTION_2, MEMBER1_ID);
        require(values.length == 2 && keccak256(bytes(values[0])) == keccak256(bytes("alice")), "infos by round");
        require(
            bytes(_verificationValue(address(token), ACTION_2, MEMBER1_ID, "missing")).length == 0,
            "unknown key empty"
        );

        vm.prank(MEMBER1);
        groupJoin.join(address(token), ACTION_2, GROUP_ID, MEMBER1_ID, 1e18, 0, new string[](0));
        require(
            keccak256(bytes(_verificationValue(address(token), ACTION_2, MEMBER1_ID, "name")))
                == keccak256(bytes("alice")),
            "values kept on append"
        );
    }

    function testVerificationInfosTrackTheJoinRoundSnapshots() external {
        string[] memory keys = new string[](2);
        keys[0] = "name";
        keys[1] = "city";
        string[] memory descriptions = new string[](2);
        descriptions[0] = "n";
        descriptions[1] = "c";
        _createActionWith(ACTION_2, _targetDataWithSchema(keys, descriptions));

        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE * 5);
        vote.setVotesNumByProposalId(address(token), 2, ACTION_2, 1000e18);
        _activateGroupOn(address(token), ACTION_2, GROUP_ID);
        _fundJoinTokenFor(MEMBER1, 10e18);

        string[] memory first = new string[](2);
        first[0] = "alice";
        first[1] = "sh";
        vm.prank(MEMBER1);
        groupJoin.join(address(token), ACTION_2, GROUP_ID, MEMBER1_ID, 1e18, 0, first);

        vote.setVotesNum(address(token), 3, 1000e18);
        vote.setVotesNumByProposalId(address(token), 3, ACTION_2, 1000e18);
        _atPhase(4);
        string[] memory updated = new string[](2);
        updated[0] = "bob";
        updated[1] = "bj";
        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.VerificationValuesNotAllowedOnAppend.selector));
        groupJoin.join(address(token), ACTION_2, GROUP_ID, MEMBER1_ID, 1e18, 0, updated);
        vm.prank(MEMBER1);
        groupJoin.updateVerificationInfo(address(token), ACTION_2, MEMBER1_ID, updated);
        require(groupJoin.joinedAmountByMemberId(address(token), 3, ACTION_2, MEMBER1_ID) == 1e18, "same position");

        // The round-aware entry is the only reader: the current join round carries the latest values,
        // while an earlier round keeps its snapshot.
        require(executor.currentJoinRound() == 3, "second join round");
        (string[] memory valueKeys, string[] memory values) =
            groupJoin.verificationInfosByRound(address(token), executor.currentJoinRound(), ACTION_2, MEMBER1_ID);
        require(valueKeys.length == 2, "schema keys");
        require(keccak256(bytes(values[0])) == keccak256(bytes("bob")), "latest value at the current round");
        require(
            keccak256(bytes(_verificationValue(address(token), ACTION_2, MEMBER1_ID, "name")))
                == keccak256(bytes("bob")),
            "per-key read matches the current round"
        );

        (values) = _valuesAtRound(address(token), 2, ACTION_2, MEMBER1_ID);
        require(keccak256(bytes(values[0])) == keccak256(bytes("alice")), "earlier round keeps its snapshot");
    }

    function _valuesAtRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) private view returns (string[] memory values) {
        (, values) = groupJoin.verificationInfosByRound(tokenAddress, round, actionId, memberId);
    }

    function testCallbackGuards() external {
        bytes memory votedData = abi.encode(VERIFIER_ID);

        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotVote.selector, address(this)));
        executor.onProposalVoted(address(token), 2, ACTION_ID, MEMBER2_ID, 1, votedData);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotSubmit.selector, address(this)));
        executor.onProposalSubmitted(address(token), 2, ACTION_ID, 0, votedData);

        vm.prank(address(vote));
        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierNotCandidate.selector, VERIFIER_ID)
        );
        executor.onProposalVoted(address(token), 2, ACTION_ID, MEMBER2_ID, 1, votedData);

        _joinVerifierCandidate();
        bytes memory zeroVerifier = abi.encode(uint256(0));
        vm.prank(address(vote));
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierNotCandidate.selector, uint256(0)));
        executor.onProposalVoted(address(token), 2, ACTION_ID, MEMBER2_ID, 1, zeroVerifier);

        vm.prank(address(vote));
        executor.onProposalVoted(address(token), 2, ACTION_ID, MEMBER2_ID, 1, "");

        vm.prank(address(vote));
        executor.onProposalVoted(address(token), 2, ACTION_ID, MEMBER2_ID, 0, votedData);
        (uint256 verifierId,,) = executor.verifierElectionByRound(address(token), 2, ACTION_ID);
        require(verifierId == 0, "zero votes elect nobody");
        (, , uint256 rosterTotal) = executor.voterIdsByVerifierId(address(token), 2, ACTION_ID, VERIFIER_ID, 0, 10, false);
        require(rosterTotal == 0, "zero votes name no voter");

        _castVotesFor(VERIFIER_ID, 5e18);
        (verifierId,,) = executor.verifierElectionByRound(address(token), 2, ACTION_ID);
        require(verifierId == VERIFIER_ID, "positive vote elects the verifier");
    }

    function testVerifierVoteDataLength31Reverts() external {
        bytes memory votedData = new bytes(31);
        vm.prank(address(vote));
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.InvalidVoteDataLength.selector, 31, 32));
        executor.onProposalVoted(address(token), 2, ACTION_ID, MEMBER2_ID, 1, votedData);
    }

    function testVerifierVoteDataLength33Reverts() external {
        bytes memory votedData = new bytes(33);
        vm.prank(address(vote));
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.InvalidVoteDataLength.selector, 33, 32));
        executor.onProposalVoted(address(token), 2, ACTION_ID, MEMBER2_ID, 1, votedData);
    }

    function testVerifierVoteDataLength64Reverts() external {
        bytes memory votedData = new bytes(64);
        vm.prank(address(vote));
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.InvalidVoteDataLength.selector, 64, 32));
        executor.onProposalVoted(address(token), 2, ACTION_ID, MEMBER2_ID, 1, votedData);
    }

    function testVerifierStakeNeedsBalanceAndAllowance() external {
        memberNFT.setOwner(VERIFIER2_ID, VERIFIER2);
        stake.setGovPower(address(token), VERIFIER2_ID, 100e18);

        vm.prank(VERIFIER2);
        token.approve(address(executor), VERIFIER_STAKE);
        vm.prank(VERIFIER2);
        vm.expectRevert(abi.encodeWithSignature("Panic(uint256)", 0x11));
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER2_ID, "v2");
        require(executor.verifierStake(address(token), ACTION_ID, VERIFIER2_ID) == 0, "nothing recorded");
        _assertNotListed(2, VERIFIER2_ID);

        token.mint(VERIFIER2, VERIFIER_STAKE);
        vm.prank(VERIFIER2);
        token.approve(address(executor), 0);
        vm.prank(VERIFIER2);
        vm.expectRevert(abi.encodeWithSignature("Panic(uint256)", 0x11));
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER2_ID, "v2");
        _assertNotListed(2, VERIFIER2_ID);

        vm.prank(VERIFIER2);
        token.approve(address(executor), VERIFIER_STAKE);
        vm.prank(VERIFIER2);
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER2_ID, "v2");
        require(
            executor.verifierStake(address(token), ACTION_ID, VERIFIER2_ID) == VERIFIER_STAKE, "staked after approval"
        );
    }

    function testVerifierStakeRefundFollowsTheMemberNFT() external {
        _joinVerifierCandidate();

        address nextHolder = address(0x2001);
        memberNFT.setOwner(VERIFIER_ID, nextHolder);
        uint256 before = token.balanceOf(nextHolder);
        vm.prank(nextHolder);
        executor.exitVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID);
        vm.prank(nextHolder);
        executor.withdrawVerifierStake(address(token), ACTION_ID, VERIFIER_ID);
        require(token.balanceOf(nextHolder) - before == VERIFIER_STAKE, "refund to the current holder");
    }

    function testCandidateRegistrationGuardsDoNotCharge() external {
        uint256 before = token.balanceOf(VERIFIER);

        string memory longDescription = string(new bytes(1025));
        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, VERIFIER_ID));
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID, longDescription);

        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.DescriptionTooLong.selector, 1025, 1024));
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID, longDescription);

        // Registration for an unknown action reverts before any charge.
        _atPhase(3);
        vm.prank(VERIFIER);
        vm.expectRevert(
            abi.encodeWithSelector(IActionExecutorErrors.ActionNotCreated.selector, address(token), ACTION_2)
        );
        executor.joinVerifierCandidate(address(token), ACTION_2, VERIFIER_ID, "v");

        require(token.balanceOf(VERIFIER) == before, "rejected registrations leave the balance intact");
        require(executor.verifierStake(address(token), ACTION_ID, VERIFIER_ID) == 0, "nothing staked");
        _assertNotListed(3, VERIFIER_ID);
    }

    function testCandidateCanRegisterWithoutGovernancePower() external {
        stake.setGovPower(address(token), VERIFIER_ID, 0);

        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID, "v");

        (bool listed,) = executor.verifierCandidateByRound(address(token), 2, ACTION_ID, VERIFIER_ID);
        require(listed, "zero-governance candidate is listed");
    }

    function testCandidateDescriptionLimit() external {
        bytes memory longDescription = new bytes(1025);
        for (uint256 i = 0; i < longDescription.length; i++) {
            longDescription[i] = 0x61;
        }
        uint256 before = token.balanceOf(VERIFIER);
        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.DescriptionTooLong.selector, 1025, 1024));
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID, string(longDescription));
        require(token.balanceOf(VERIFIER) == before, "no charge above the limit");

        bytes memory limitDescription = new bytes(1024);
        for (uint256 i = 0; i < limitDescription.length; i++) {
            limitDescription[i] = 0x61;
        }
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID, string(limitDescription));
        require(executor.verifierStake(address(token), ACTION_ID, VERIFIER_ID) == VERIFIER_STAKE, "staked at limit");
        require(token.balanceOf(VERIFIER) == before - VERIFIER_STAKE, "charged at limit");
    }

    function testCandidateRegistrationChecksDescriptionBeforeActionExistence() external {
        bytes memory longDescription = new bytes(1025);
        for (uint256 i = 0; i < longDescription.length; i++) {
            longDescription[i] = 0x61;
        }
        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.DescriptionTooLong.selector, 1025, 1024));
        executor.joinVerifierCandidate(address(token), uint256(99), VERIFIER_ID, string(longDescription));
    }

    function testVerifierStakeWithdrawalWithoutAnOutstandingStakeReverts() external {
        uint256 before = token.balanceOf(VERIFIER);
        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, VERIFIER_ID));
        executor.withdrawVerifierStake(address(token), ACTION_ID, VERIFIER_ID);
        _expectWithdrawalBlocked(VerifierStakeWithdrawalBlocker.NoOutstandingVerifierStake, 0);
        require(token.balanceOf(VERIFIER) == before, "balance stays intact without a stake");
    }

    function testVerifierStakeIsPerMember() external {
        memberNFT.setOwner(VERIFIER2_ID, VERIFIER2);
        stake.setGovPower(address(token), VERIFIER2_ID, 100e18);
        _fundVerifierStakeFor(VERIFIER2);

        _joinVerifierCandidate();
        vm.prank(VERIFIER2);
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER2_ID, "v2");
        require(token.balanceOf(address(executor)) == VERIFIER_STAKE * 2, "both stakes held");

        vm.prank(VERIFIER2);
        executor.exitVerifierCandidate(address(token), ACTION_ID, VERIFIER2_ID);
        vm.prank(VERIFIER2);
        executor.withdrawVerifierStake(address(token), ACTION_ID, VERIFIER2_ID);
        require(token.balanceOf(address(executor)) == VERIFIER_STAKE, "only the cancelling member is refunded");
        require(executor.verifierStake(address(token), ACTION_ID, VERIFIER_ID) == VERIFIER_STAKE, "other stake intact");
        require(executor.verifierStake(address(token), ACTION_ID, VERIFIER2_ID) == 0, "cancelled stake cleared");

        _exitCandidate();
        _withdrawStake();
        require(token.balanceOf(address(executor)) == 0, "executor emptied after both cancel");
    }

    function testVerifierStakeIsPerAction() external {
        _createActionWith(
            ACTION_2, _targetDataWith(address(joinToken), ACTIVATION_STAKE, PRECISION, VERIFIER_STAKE * 2)
        );
        _fundTokenFor(VERIFIER, VERIFIER_STAKE * 2);

        _joinVerifierCandidate();
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), ACTION_2, VERIFIER_ID, "v");
        require(executor.requiredVerifierStake(address(token), ACTION_2) == VERIFIER_STAKE * 2, "second action config");
        require(executor.verifierStake(address(token), ACTION_ID, VERIFIER_ID) == VERIFIER_STAKE, "action 1 stake");
        require(executor.verifierStake(address(token), ACTION_2, VERIFIER_ID) == VERIFIER_STAKE * 2, "action 2 stake");
        require(token.balanceOf(address(executor)) == VERIFIER_STAKE * 3, "both action stakes held");

        vm.prank(VERIFIER);
        executor.exitVerifierCandidate(address(token), ACTION_2, VERIFIER_ID);
        vm.prank(VERIFIER);
        executor.withdrawVerifierStake(address(token), ACTION_2, VERIFIER_ID);
        require(executor.verifierStake(address(token), ACTION_ID, VERIFIER_ID) == VERIFIER_STAKE, "action 1 intact");
        require(executor.verifierStake(address(token), ACTION_2, VERIFIER_ID) == 0, "action 2 cleared");
        require(token.balanceOf(address(executor)) == VERIFIER_STAKE, "only action 2 refunded");
    }

    function testVerifierVotersKeepOneRowPerVoter() external {
        _joinVerifierCandidate();
        _castVotesFrom(MEMBER2_ID, VERIFIER_ID, 30e18);
        _castVotesFrom(PROVIDER_ID, VERIFIER_ID, 20e18);
        _castVotesFrom(MEMBER2_ID, VERIFIER_ID, 10e18);

        (uint256[] memory voterIds, uint256[] memory votes, uint256 total) =
            executor.voterIdsByVerifierId(address(token), 2, ACTION_ID, VERIFIER_ID, 0, 10, false);
        require(total == 2, "one row per voter");
        require(voterIds[0] == MEMBER2_ID && voterIds[1] == PROVIDER_ID, "first-vote order");
        require(votes[0] == 40e18 && votes[1] == 20e18, "repeat votes accumulate on the voter row");

        (uint256 electedId, uint256 electedVotes,) = executor.verifierElectionByRound(address(token), 2, ACTION_ID);
        require(electedId == VERIFIER_ID && electedVotes == votes[0] + votes[1], "voter totals match election");

        (voterIds, votes, ) = executor.voterIdsByVerifierId(address(token), 2, ACTION_ID, VERIFIER_ID, 0, 10, true);
        require(voterIds[0] == PROVIDER_ID && voterIds[1] == MEMBER2_ID, "reverse is first-vote reverse");
        require(votes[1] == 40e18, "votes follow their voter");

        (voterIds, votes, total) = executor.voterIdsByVerifierId(address(token), 2, ACTION_ID, VERIFIER_ID, 2, 10, false);
        require(voterIds.length == 0 && votes.length == 0 && total == 2, "out of range returns the true total");

        (, , total) = executor.voterIdsByVerifierId(address(token), 2, ACTION_ID, VERIFIER_ID, 0, 0, false);
        require(total == 2, "limit 0 is the count entry");

        (, , total) = executor.voterIdsByVerifierId(address(token), 2, ACTION_ID, 99, 0, 10, false);
        require(total == 0, "unknown candidate has no voters");
    }

    function testVerifierVotersFollowTheRound() external {
        _joinVerifierCandidate();
        _castVotesFrom(MEMBER2_ID, VERIFIER_ID, 100e18);

        _atPhase(4);
        _castVotesFromAt(PROVIDER_ID, VERIFIER_ID, 60e18, 4);

        (uint256[] memory voterIds, uint256[] memory votes, uint256 total) = executor.voterIdsByVerifierId(
            address(token), 2, ACTION_ID, VERIFIER_ID, 0, 10, false
        );
        require(total == 1 && voterIds[0] == MEMBER2_ID && votes[0] == 100e18, "round 2 keeps its own voters");

        (voterIds, votes, total) = executor.voterIdsByVerifierId(
            address(token), 4, ACTION_ID, VERIFIER_ID, 0, 10, false
        );
        require(total == 1 && voterIds[0] == PROVIDER_ID && votes[0] == 60e18, "round 4 keeps only round-4 votes");

        _atPhase(7);
        _exitCandidate();
        _withdrawStake();
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID, "round 7");
        (voterIds, votes, total) = executor.voterIdsByVerifierId(
            address(token), 7, ACTION_ID, VERIFIER_ID, 0, 10, false
        );
        require(total == 0 && voterIds.length == 0 && votes.length == 0, "a new vote round starts empty");

        (, , total) = executor.voterIdsByVerifierId(
            address(token), 4, ACTION_ID, VERIFIER_ID, 0, 10, false
        );
        require(total == 1, "the earlier vote round preserves its roster");

        (, , total) = executor.voterIdsByVerifierId(
            address(token), 2, ACTION_ID, MEMBER1_ID, 0, 10, false
        );
        require(total == 0, "a member without votes has no voter roster");
    }

    function testVoterRostersStayPerVerifier() external {
        _joinVerifierCandidate();
        memberNFT.setOwner(VERIFIER2_ID, VERIFIER2);
        stake.setGovPower(address(token), VERIFIER2_ID, 100e18);
        _fundVerifierStakeFor(VERIFIER2);
        vm.prank(VERIFIER2);
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER2_ID, "v2");

        _castVotesFrom(MEMBER2_ID, VERIFIER_ID, 70e18);
        _castVotesFrom(MEMBER2_ID, VERIFIER2_ID, 90e18);
        _castVotesFrom(PROVIDER_ID, VERIFIER2_ID, 10e18);

        (uint256[] memory voterIds, uint256[] memory votes, uint256 total) =
            executor.voterIdsByVerifierId(address(token), 2, ACTION_ID, VERIFIER_ID, 0, 10, false);
        require(total == 1 && voterIds[0] == MEMBER2_ID && votes[0] == 70e18, "verifier one keeps its own roster");

        (voterIds, votes, total) = executor.voterIdsByVerifierId(address(token), 2, ACTION_ID, VERIFIER2_ID, 0, 10, false);
        require(total == 2 && votes[0] == 90e18 && votes[1] == 10e18, "verifier two keeps both voters");

        (uint256 electedId, uint256 electedVotes,) = executor.verifierElectionByRound(address(token), 2, ACTION_ID);
        require(electedId == VERIFIER2_ID && electedVotes == 100e18, "separate vote totals");
    }

    function _scores(uint256 a, uint256 b) internal pure returns (uint256[] memory out) {
        out = new uint256[](2);
        out[0] = a;
        out[1] = b;
    }

    function _scores(uint256 a) internal pure returns (uint256[] memory out) {
        out = new uint256[](1);
        out[0] = a;
    }
}

contract GroupActionVerifyRoundGuardTest is GroupActionExecutorTestBase {
    function testCandidateRegistrationRejectsBeforeTheFirstRound() external {
        phase.setCurrentPhase(0);

        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, 1, 0));
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID, "v");
    }
}
