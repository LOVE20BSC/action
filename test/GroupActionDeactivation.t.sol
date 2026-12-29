// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupActionExecutorTestBase, GroupActionExecutorVm} from "./GroupActionExecutorTestBase.sol";
import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {VerifierElectionStatus, IGroupActionVerifyErrors, IGroupActionVerifyEvents} from "../src/interfaces/IGroupActionVerify.sol";
import {IGroupManagerExecutor} from "../src/interfaces/IGroupManagerExecutor.sol";
import {IGroupManagerErrors, IGroupManagerEvents} from "../src/interfaces/IGroupManager.sol";
import {
    IGroupJoinExecutor,
    IGroupJoinCallback,
    IGroupExitCallback,
    IGroupWithdrawCallback
} from "../src/interfaces/IGroupJoinExecutor.sol";
import {IGroupJoinErrors, IGroupJoinEvents, ProviderQuotaInfo} from "../src/interfaces/IGroupJoin.sol";
import {ExhaustedGroupCallbacks} from "./mocks/GroupActionExecutorMocks.sol";

contract GroupActionDeactivationTest is GroupActionExecutorTestBase {
    function setUp() public override {
        super.setUp();
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE * 2);
        _activateGroup();
        _joinVerifierCandidate();
        _castVerifierVotes();
        _setProposalReward(address(token), 2, ACTION_ID, PROPOSAL_REWARD);
        _atPhase(3);
        _fundJoinTokenFor(MEMBER1, 2e18);
        _join(MEMBER1_ID, 1e18, 0);
    }

    function _joinSecondGroup() private {
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        _activateGroupWith(GROUP_B_ID, "B");
        _fundJoinTokenFor(MEMBER2, 1e18);
        _joinAt(GROUP_B_ID, MEMBER2_ID, 1e18, 0);
    }

    function _assertRoster(uint256 round, uint256 expectedGroupId) private view {
        (uint256[] memory groupIds, uint256 count) =
            executor.verificationGroupIdsByActionId(address(token), round, ACTION_ID, 0, 10, false);
        require(groupIds.length == count, "full page");
        if (expectedGroupId == 0) require(count == 0, "empty roster");
        else require(count == 1 && groupIds[0] == expectedGroupId, "expected group only");
    }

    function _assertExempt() private view {
        _assertRoster(2, 0);
        (,, VerifierElectionStatus status) = executor.verifierElectionByRound(address(token), 2, ACTION_ID);
        require(status == VerifierElectionStatus.NotRequired, "no duty");
        require(!executor.isRoundVerified(address(token), 2, ACTION_ID), "no scores submitted");
        require(executor.totalGeneratedActionReward(address(token), 2) == 0, "no reward");
    }

    function testDeactivationExcludesOnlyThatGroupAndKeepsItsBalances() external {
        _joinSecondGroup();
        _fundJoinTokenFor(GROUP_OWNER, 3e18);
        _grantQuota(GROUP_ID, MEMBER1_ID, 3e18);
        _join(MEMBER1_ID, 2e18, GROUP_ID);
        _deactivateGroup(GROUP_ID);
        _atPhase(4);
        _assertRoster(2, GROUP_B_ID);
        (, uint256 joined) = groupJoin.groupIdsByActionId(address(token), 2, ACTION_ID, 0, 0, false);
        require(joined == 2 && executor.isJoined(address(token), ACTION_ID, MEMBER1_ID), "participation retained");
        ProviderQuotaInfo memory quota = groupJoin.providerQuota(address(joinToken), GROUP_ID, GROUP_ID, MEMBER1_ID);
        require(quota.usedAmount == 2e18 && quota.boundActionId == ACTION_ID, "grant retained");
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.GroupVerificationNotRequired.selector, GROUP_ID, 2));
        _submitScores(_ids(100), 2);
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_B_ID, 0, _ids(100), 2);
        require(executor.isRoundVerified(address(token), 2, ACTION_ID), "other group completes action");
        require(!executor.isGroupVerified(address(token), 2, ACTION_ID, GROUP_ID), "excluded group");
        require(executor.isGroupVerified(address(token), 2, ACTION_ID, GROUP_B_ID), "verified group");
        require(executor.totalActionFinalScore(address(token), 2, ACTION_ID) == 100e18, "only B scored");
        (uint256 score, bool verified) = executor.finalScore(address(token), 2, ACTION_ID, MEMBER1_ID);
        require(!verified && score == 0, "skipped member");
        require(executor.generatedActionRewardByGroupId(address(token), 2, ACTION_ID, GROUP_ID) == 0, "no contribution");
        require(executor.generatedActionRewardByGroupId(address(token), 2, ACTION_ID, GROUP_B_ID) == PROPOSAL_REWARD, "full B share");
        _exit(MEMBER1_ID);
        quota = groupJoin.providerQuota(address(joinToken), GROUP_ID, GROUP_ID, MEMBER1_ID);
        require(quota.unusedAmount == 3e18 && joinToken.balanceOf(MEMBER1) == 2e18, "refund and restore on exit");
        _atPhase(5);
        _fundExecutor(PROPOSAL_REWARD);
        require(_settle(2, MEMBER2_ID) == PROPOSAL_REWARD, "full member share");
    }

    function testNoActiveGroupsMeansNoDutyAndReactivationRestoresExistingMembers() external {
        _castVotesForAt(VERIFIER_ID, 100e18, 3);
        _deactivateGroup(GROUP_ID);
        _atPhase(4);
        _assertExempt();
        _activateGroup();
        _assertExempt();
        _assertRoster(3, GROUP_ID);
        _atPhase(5);
        _assertExempt();
        _submitScores(_ids(100), 3);
        require(executor.isRoundVerified(address(token), 3, ACTION_ID), "carried participation scores again");
        require(executor.verifierStakeWithdrawalStatus(address(token), ACTION_ID, VERIFIER_ID).failedRounds.length == 0, "no penalty");
    }

    function testSamePhaseReactivationAndLaterDeactivationRespectCloseOfJoining() external {
        _deactivateGroup(GROUP_ID);
        _assertRoster(2, 0);
        _activateGroup();
        _assertRoster(2, GROUP_ID);
        _atPhase(4);
        _deactivateGroup(GROUP_ID);
        _assertRoster(2, GROUP_ID);
        _assertRoster(3, 0);
        _submitScores(_ids(100), 2);
        require(executor.isRoundVerified(address(token), 2, ACTION_ID), "previous round remains eligible");
        _atPhase(5);
        _fundExecutor(PROPOSAL_REWARD);
        require(_settle(2, MEMBER1_ID) == PROPOSAL_REWARD, "earlier reward remains claimable after deactivation");
    }

    function testReactivationAfterLastMemberExitsKeepsGroupOutOfVerification() external {
        _deactivateGroup(GROUP_ID);
        _exit(MEMBER1_ID);
        _activateGroup();
        require(groupManager.isGroupActive(address(token), ACTION_ID, GROUP_ID), "active again");
        _assertRoster(2, 0);
        _atPhase(4);
        _assertExempt();
    }

    function testLastExitAfterRoundChangeAndPaging() external {
        _joinSecondGroup();
        (uint256[] memory page, uint256 count) =
            executor.verificationGroupIdsByActionId(address(token), 2, ACTION_ID, 0, 1, true);
        require(count == 2 && page.length == 1 && page[0] == GROUP_B_ID, "reverse");
        (page, count) = executor.verificationGroupIdsByActionId(address(token), 2, ACTION_ID, 2, 1, false);
        require(count == 2 && page.length == 0, "past end");
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, 3, 2));
        executor.verificationGroupIdsByActionId(address(token), 3, ACTION_ID, 0, 1, false);
        _atPhase(4);
        _exit(MEMBER1_ID);
        _assertRoster(3, GROUP_B_ID);
        _withdraw(MEMBER2_ID, 1e18);
        _assertRoster(3, 0);
        (page, count) = executor.verificationGroupIdsByActionId(address(token), 2, ACTION_ID, 0, 0, false);
        require(count == 2 && page.length == 0, "previous count");
    }

    function testLastQuotaRevokedRemovesGroupOnlyWhenEmpty() external {
        _fundJoinTokenFor(GROUP_OWNER, 2e18);
        _grantQuota(GROUP_ID, MEMBER2_ID, 2e18);
        _join(MEMBER2_ID, 1e18, GROUP_ID);
        _exit(MEMBER1_ID);
        _assertRoster(2, GROUP_ID);
        _quotaRemove(GROUP_ID, MEMBER2_ID);
        _atPhase(4);
        _assertExempt();
    }

    function testNonLastExitAndQuotaRemovalSkipExitNotifications() external {
        _fundJoinTokenFor(GROUP_OWNER, 1e18);
        _grantQuota(GROUP_ID, MEMBER2_ID, 1e18);
        _join(MEMBER2_ID, 1e18, GROUP_ID);
        vm.expectCall(address(executor), abi.encodePacked(IGroupExitCallback.onGroupActionExited.selector), 0);
        _exit(MEMBER1_ID);
        _assertRoster(2, GROUP_ID);
        _join(MEMBER1_ID, 1e18, 0);
        _quotaRemove(GROUP_ID, MEMBER2_ID);
        _assertRoster(2, GROUP_ID);
        require(joinToken.balanceOf(GROUP_OWNER) == 1e18, "provider refunded");
    }

    function testNonFirstJoinAndAppendOnlyQueryTheCapAndWithdrawalSkipsTheExecutor() external {
        vm.expectCall(address(executor), abi.encodePacked(IGroupJoinCallback.onGroupActionJoined.selector), 0);
        vm.expectCall(address(executor), abi.encodeCall(IGroupJoinExecutor.maxJoinAmount, (address(token), ACTION_ID)), 2);
        _fundJoinTokenFor(MEMBER2, 1e18);
        _join(MEMBER2_ID, 1e18, 0);
        _join(MEMBER1_ID, 1e18, 0);
        vm.expectCall(address(executor), abi.encodePacked(IGroupExitCallback.onGroupActionExited.selector), 0);
        vm.expectCall(address(executor), abi.encodePacked(IGroupWithdrawCallback.onGroupActionWithdrawn.selector), 0);
        _withdraw(MEMBER1_ID, 1e18);
        vm.prank(MEMBER1);
        groupJoin.withdraw{gas: 700_000}(address(token), ACTION_ID, MEMBER1_ID, 1e18);
        require(!groupJoin.isJoined(address(token), ACTION_ID, MEMBER1_ID), "member exited");
        _assertRoster(2, GROUP_ID);
    }

    function testUnavailableCapBlocksDepositsButAllowsWithdrawalsExitsAndRevocation() external {
        _join(MEMBER1_ID, 1e18, 0);
        _fundJoinTokenFor(GROUP_OWNER, 4e18);
        _grantQuota(GROUP_ID, MEMBER1_ID, 2e18);
        _grantQuota(GROUP_ID, MEMBER2_ID, 2e18);
        _join(MEMBER1_ID, 1e18, GROUP_ID);
        _join(MEMBER2_ID, 1e18, GROUP_ID);

        bytes memory capQuery = abi.encodeCall(IGroupJoinExecutor.maxJoinAmount, (address(token), ACTION_ID));
        vm.mockCallRevert(address(executor), capQuery, abi.encodeWithSignature("Error(string)", "cap offline"));
        vm.expectCall(address(executor), capQuery, 1);
        vm.expectRevert(bytes("cap offline"));
        _join(MEMBER1_ID, 1, GROUP_ID);
        ProviderQuotaInfo memory quota = groupJoin.providerQuota(address(joinToken), GROUP_ID, GROUP_ID, MEMBER1_ID);
        require(quota.usedAmount == 1e18, "deposit rolled back");

        _withdraw(MEMBER1_ID, 1e18);
        _withdraw(MEMBER1_ID, 1e18);
        require(joinToken.balanceOf(MEMBER1) == 2e18, "own tokens refunded");
        require(groupJoin.isJoined(address(token), ACTION_ID, MEMBER1_ID), "grant still in use");
        _exit(MEMBER1_ID);
        quota = groupJoin.providerQuota(address(joinToken), GROUP_ID, GROUP_ID, MEMBER1_ID);
        require(quota.unusedAmount == 2e18 && joinToken.balanceOf(GROUP_OWNER) == 0, "grant restored in escrow");

        vm.prank(GROUP_OWNER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, GROUP_ID, _ids(MEMBER1_ID), _ids(2e18));
        _quotaRemove(GROUP_ID, MEMBER2_ID);
        _assertRoster(2, 0);
        require(joinToken.balanceOf(GROUP_OWNER) == 4e18 && joinToken.balanceOf(address(groupJoin)) == 0, "grants refunded");
    }

    function testDeactivationNotificationFailureStillRefundsStake() external {
        uint256 beforeBalance = token.balanceOf(GROUP_OWNER);
        vm.mockCallRevert(address(executor), abi.encodePacked(IGroupManagerExecutor.onGroupDeactivated.selector), hex"01");
        _expectDeactivationFailure(hex"01");
        _deactivateGroup(GROUP_ID);
        vm.clearMockedCalls();
        require(!groupManager.isGroupActive(address(token), ACTION_ID, GROUP_ID), "deactivated");
        require(token.balanceOf(GROUP_OWNER) == beforeBalance + ACTIVATION_STAKE, "stake refunded");
        _atPhase(4);
        _assertRoster(2, GROUP_ID);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.OriginScoresEmpty.selector));
        _submitScores(new uint256[](0), 2);
        _submitScores(_ids(100), 2);
        require(executor.isRoundVerified(address(token), 2, ACTION_ID), "listed members still require scores");
        require(executor.generatedActionRewardByGroupId(address(token), 2, ACTION_ID, GROUP_ID) == PROPOSAL_REWARD);
    }

    function testDeactivationFailureKeepsAtMostTheFirst256Bytes() external {
        bytes memory callback = abi.encodePacked(IGroupManagerExecutor.onGroupDeactivated.selector);
        bytes memory prefix = new bytes(256);
        prefix[0] = 0x12;
        prefix[255] = 0x34;
        vm.mockCallRevert(address(executor), callback, prefix);
        _expectDeactivationFailure(prefix);
        _deactivateGroup(GROUP_ID);

        _activateGroup();
        _atPhase(4);
        vm.mockCallRevert(address(executor), callback, bytes.concat(prefix, hex"56"));
        _expectDeactivationFailure(prefix);
        _deactivateGroup(GROUP_ID);
        require(token.balanceOf(GROUP_OWNER) == ACTIVATION_STAKE * 2, "both stakes refunded");
    }

    function _exitWithFailedNotification() private {
        vm.mockCallRevert(address(executor), abi.encodePacked(IGroupExitCallback.onGroupActionExited.selector), hex"01");
        _expectExitFailure(hex"01");
        _exit(MEMBER1_ID);
        vm.clearMockedCalls();
        require(!groupJoin.isJoined(address(token), ACTION_ID, MEMBER1_ID), "membership cleared");
        require(joinToken.balanceOf(MEMBER1) == 2e18, "own tokens refunded");
    }

    function testListedEmptyGroupCanFinishRoundAndRegisterRewardsOnce() external {
        _joinSecondGroup();
        _exitWithFailedNotification();
        _atPhase(4);
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_B_ID, 0, _ids(100), 2);
        require(!executor.isRoundVerified(address(token), 2, ACTION_ID), "empty group still pending");
        require(executor.totalGeneratedActionReward(address(token), 2) == 0);

        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.ScoreCountExceeded.selector, 0, 1, 0));
        _submitScores(_ids(0), 2);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.StartIndexMismatch.selector, 0, 1));
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 1, new uint256[](0), 2);

        vm.expectEmit(true, true, true, true, address(executor));
        emit IGroupActionVerifyEvents.OriginScoresSubmitted({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            groupId: GROUP_ID,
            round: 2,
            verifierId: VERIFIER_ID,
            startIndex: 0,
            totalActionFinalScore: 100e18,
            verifiedGroupCount: 2,
            roundVerified: true,
            groupVerified: true,
            submittedMemberCount: 0
        });
        _submitScores(new uint256[](0), 2);
        require(executor.verifiedMemberCount(address(token), 2, ACTION_ID, GROUP_ID) == 0);
        require(executor.isRoundVerified(address(token), 2, ACTION_ID), "empty group completed the round");
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.GroupVerificationAlreadyComplete.selector, GROUP_ID, 2));
        _submitScores(new uint256[](0), 2);
        require(executor.totalGeneratedActionReward(address(token), 2) == PROPOSAL_REWARD);
        require(executor.generatedActionRewardByGroupId(address(token), 2, ACTION_ID, GROUP_ID) == 0);
        require(executor.generatedActionRewardByGroupId(address(token), 2, ACTION_ID, GROUP_B_ID) == PROPOSAL_REWARD);
        _atPhase(5);
        _fundExecutor(PROPOSAL_REWARD);
        require(_settle(2, MEMBER2_ID) == PROPOSAL_REWARD, "scored member can settle");
    }

    function testEmptySubmissionCannotReplaceAnotherGroupOrChangeTheRoster() external {
        _joinSecondGroup();
        _exitWithFailedNotification();
        _atPhase(4);
        require(!executor.isGroupVerified(address(token), 2, ACTION_ID, GROUP_ID), "empty group pending");
        _submitScores(new uint256[](0), 2);
        require(executor.isGroupVerified(address(token), 2, ACTION_ID, GROUP_ID), "empty group confirmed");
        require(!executor.isGroupVerified(address(token), 2, ACTION_ID, GROUP_B_ID), "other group pending");
        require(!executor.isGroupVerified(address(token), 3, ACTION_ID, GROUP_ID), "confirmation is per round");
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.GroupVerificationAlreadyComplete.selector, GROUP_ID, 2));
        _submitScores(new uint256[](0), 2);
        require(!executor.isRoundVerified(address(token), 2, ACTION_ID), "B still pending");
        for (uint256 round = 2; round <= 3; ++round) {
            (uint256[] memory ids, uint256 count) = executor.verificationGroupIdsByActionId(address(token), round, ACTION_ID, 0, 2, false);
            require(count == 2 && ids[0] == GROUP_ID && ids[1] == GROUP_B_ID, "roster preserved");
        }
    }

    function testGroupCompletionTracksFrozenMembersAcrossBatches() external {
        _fundJoinTokenFor(MEMBER2, 1e18);
        _join(MEMBER2_ID, 1e18, 0);
        _atPhase(4);
        _exit(MEMBER2_ID);
        _submitScores(_ids(0), 2);
        require(!executor.isGroupVerified(address(token), 2, ACTION_ID, GROUP_ID), "only one member scored");
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 1, _ids(0), 2);
        require(executor.isGroupVerified(address(token), 2, ACTION_ID, GROUP_ID), "all zero scores submitted");
    }

    function testEmptyGroupConfirmationIsBoundToItsVerificationRound() external {
        _castVotesForAt(VERIFIER_ID, 100e18, 3);
        _exitWithFailedNotification();
        _atPhase(4);
        uint256[] memory empty = new uint256[](0);
        _submitScores(empty, 2);

        _atPhase(5);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.RoundNotCurrent.selector, 2, 3));
        _submitScores(empty, 2);
        require(!executor.isGroupVerified(address(token), 3, ACTION_ID, GROUP_ID), "new confirmation required");
        _submitScores(empty, 3);
        require(executor.isRoundVerified(address(token), 3, ACTION_ID), "current empty group confirmed");
    }

    function testOnlyEmptyGroupRequiresSubmissionAndHasNoContribution() external {
        _exitWithFailedNotification();
        _atPhase(4);
        (,, VerifierElectionStatus status) = executor.verifierElectionByRound(address(token), 2, ACTION_ID);
        require(status == VerifierElectionStatus.Pending);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.GroupVerificationNotRequired.selector, GROUP_B_ID, 2));
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_B_ID, 0, new uint256[](0), 2);
        _submitScores(new uint256[](0), 2);
        _atPhase(5);
        (,, status) = executor.verifierElectionByRound(address(token), 2, ACTION_ID);
        require(status == VerifierElectionStatus.Completed && executor.isRoundVerified(address(token), 2, ACTION_ID));
        require(executor.totalGeneratedActionReward(address(token), 2) == 0);
        require(executor.verifierStakeWithdrawalStatus(address(token), ACTION_ID, VERIFIER_ID).failedRounds.length == 0);
    }

    function testHigherGasLimitReachesLastExitAndDeactivation() external {
        vm.expectCall(address(executor), abi.encodePacked(IGroupWithdrawCallback.onGroupActionWithdrawn.selector), 0);
        vm.expectCallMinGas(
            address(executor), 0, 3_000_000, abi.encodePacked(IGroupExitCallback.onGroupActionExited.selector)
        );
        vm.prank(MEMBER1);
        groupJoin.withdraw{gas: 4_000_000}(address(token), ACTION_ID, MEMBER1_ID, 1e18);
        _assertRoster(2, 0);
        vm.expectCallMinGas(
            address(executor), 0, 3_000_000, abi.encodePacked(IGroupManagerExecutor.onGroupDeactivated.selector)
        );
        vm.prank(GROUP_OWNER);
        groupManager.deactivateGroup{gas: 4_000_000}(address(token), ACTION_ID, GROUP_ID);
    }

    function testGasExhaustedCallbackStillAllowsExitAndDeactivation() external {
        uint256 beforeBalance = token.balanceOf(GROUP_OWNER);
        ExhaustedGroupCallbacks exhausted = new ExhaustedGroupCallbacks();
        vm.etch(address(executor), address(exhausted).code);
        _expectExitFailure(hex"");
        vm.prank(MEMBER1);
        groupJoin.exit{gas: 1_500_000}(address(token), ACTION_ID, MEMBER1_ID);
        require(!groupJoin.isJoined(address(token), ACTION_ID, MEMBER1_ID), "membership cleared");
        require(joinToken.balanceOf(MEMBER1) == 2e18, "own tokens refunded");
        _expectDeactivationFailure(hex"");
        vm.prank(GROUP_OWNER);
        groupManager.deactivateGroup{gas: 3_000_000}(address(token), ACTION_ID, GROUP_ID);
        require(!groupManager.isGroupActive(address(token), ACTION_ID, GROUP_ID), "deactivated");
        require(token.balanceOf(GROUP_OWNER) == beforeBalance + ACTIVATION_STAKE, "stake refunded");
    }

    function _expectDeactivationFailure(bytes memory reason) private {
        vm.expectEmit(true, true, true, true, address(groupManager));
        emit IGroupManagerEvents.GroupDeactivationCallbackFailed({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            groupId: GROUP_ID,
            executor: address(executor),
            reason: reason
        });
    }

    function _expectExitFailure(bytes memory reason) private {
        vm.expectEmit(true, true, true, true, address(groupJoin));
        emit IGroupJoinEvents.GroupJoinCallbackFailed({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            memberId: MEMBER1_ID,
            round: 2,
            callbackSelector: IGroupExitCallback.onGroupActionExited.selector,
            errorLength: reason.length,
            errorPrefix: bytes32(reason)
        });
    }

    function testUnderfundedDeactivationRollsBackAndRetryClearsDuty() external {
        uint256 beforeBalance = token.balanceOf(GROUP_OWNER);
        vm.prank(GROUP_OWNER);
        (bool success, bytes memory reason) = address(groupManager).call{gas: 700_000}(
            abi.encodeCall(groupManager.deactivateGroup, (address(token), ACTION_ID, GROUP_ID))
        );
        require(!success, "underfunded deactivation");
        this.assertGasError(reason, IGroupManagerErrors.InsufficientCallbackGas.selector, 850_000);
        require(token.balanceOf(GROUP_OWNER) == beforeBalance, "stake refund rolled back");
        require(groupManager.isGroupActive(address(token), ACTION_ID, GROUP_ID), "still active");
        _assertRoster(2, GROUP_ID);
        vm.prank(GROUP_OWNER);
        groupManager.deactivateGroup{gas: 1_500_000}(address(token), ACTION_ID, GROUP_ID);
        _atPhase(4);
        _assertExempt();
    }

    function testUnderfundedExitRollsBackAndRetryClearsDuty() external {
        vm.prank(MEMBER1);
        (bool success, bytes memory reason) = address(groupJoin).call{gas: 700_000}(
            abi.encodeCall(groupJoin.exit, (address(token), ACTION_ID, MEMBER1_ID))
        );
        require(!success, "underfunded exit");
        this.assertGasError(reason, IGroupJoinErrors.InsufficientCallbackGas.selector, 850_000);
        require(joinToken.balanceOf(MEMBER1) == 1e18, "refund rolled back");
        require(groupJoin.isJoined(address(token), ACTION_ID, MEMBER1_ID), "membership intact");
        _assertRoster(2, GROUP_ID);
        vm.prank(MEMBER1);
        groupJoin.exit{gas: 1_500_000}(address(token), ACTION_ID, MEMBER1_ID);
        _atPhase(5);
        _assertExempt();
        require(executor.verifierStakeWithdrawalStatus(address(token), ACTION_ID, VERIFIER_ID).failedRounds.length == 0, "no penalty");
    }

    function assertGasError(bytes calldata reason, bytes4 selector, uint256 expectedGas) external pure {
        require(reason.length == 68 && bytes4(reason[:4]) == selector, "gas error");
        (uint256 requiredGas, uint256 availableGas) = abi.decode(reason[4:], (uint256, uint256));
        require(requiredGas == expectedGas && availableGas > 0 && availableGas < requiredGas, "gas budget");
    }

    function testBatchReservesOneLastExitAndRetriesAtomically() external {
        _exit(MEMBER1_ID);
        _fundJoinTokenFor(GROUP_OWNER, 2e18);
        uint256[] memory memberIds = new uint256[](2);
        memberIds[0] = MEMBER1_ID;
        memberIds[1] = MEMBER2_ID;
        for (uint256 i = 0; i < memberIds.length; ++i) {
            _grantQuota(GROUP_ID, memberIds[i], 1e18);
            _join(memberIds[i], 1e18, GROUP_ID);
        }
        bytes memory request = abi.encodeCall(
            groupJoin.removeProviderQuotas, (address(joinToken), GROUP_ID, GROUP_ID, memberIds)
        );
        vm.prank(GROUP_OWNER);
        (bool success, bytes memory reason) = address(groupJoin).call{gas: 1_000_000}(request);
        require(!success, "underfunded last exit");
        this.assertGasError(reason, IGroupJoinErrors.InsufficientCallbackGas.selector, 850_000);
        require(joinToken.balanceOf(GROUP_OWNER) == 0, "refund rolled back");
        require(groupJoin.joinedAmountByGroupId(address(token), 2, ACTION_ID, GROUP_ID) == 2e18, "both grants intact");

        vm.expectCall(address(executor), abi.encodePacked(IGroupExitCallback.onGroupActionExited.selector), 1);
        vm.prank(GROUP_OWNER);
        groupJoin.removeProviderQuotas{gas: 2_000_000}(address(joinToken), GROUP_ID, GROUP_ID, memberIds);
        require(joinToken.balanceOf(GROUP_OWNER) == 2e18, "single aggregate refund on retry");
        require(groupJoin.joinedAmountByGroupId(address(token), 2, ACTION_ID, GROUP_ID) == 0, "both grants cleared");
        _assertRoster(2, 0);
    }

    function testBatchRevocationEmitsEveryExitEvenWhenLastExitNotificationExhaustsGas() external {
        _exit(MEMBER1_ID);
        uint256[] memory memberIds = new uint256[](10);
        _fundJoinTokenFor(GROUP_OWNER, memberIds.length * 1e18);
        for (uint256 i = 0; i < memberIds.length; ++i) {
            memberIds[i] = 100 + i;
            memberNFT.setOwner(memberIds[i], MEMBER1);
            _grantQuota(GROUP_ID, memberIds[i], 1e18);
            vm.prank(MEMBER1);
            groupJoin.join(address(token), ACTION_ID, GROUP_ID, memberIds[i], 1e18, GROUP_ID, new string[](0));
        }
        _atPhase(4);
        ExhaustedGroupCallbacks exhausted = new ExhaustedGroupCallbacks();
        vm.etch(address(executor), address(exhausted).code);
        vm.recordLogs();
        vm.prank(GROUP_OWNER);
        groupJoin.removeProviderQuotas{gas: 10_000_000}(address(joinToken), GROUP_ID, GROUP_ID, memberIds);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();
        uint256 failures;
        uint256 exits;
        for (uint256 i = 0; i < logs.length; ++i) {
            if (logs[i].emitter != address(groupJoin)) continue;
            if (logs[i].topics[0] == IGroupJoinEvents.GroupActionExited.selector) {
                require(logs[i].topics[3] == bytes32(memberIds[exits]), "exit order");
                ++exits;
            } else if (logs[i].topics[0] == IGroupJoinEvents.GroupJoinCallbackFailed.selector) {
                require(logs[i].topics[3] == bytes32(memberIds[memberIds.length - 1]), "only last exit notified");
                ++failures;
            }
        }
        require(exits == memberIds.length && failures == 1, "one notification and all exit events");
        require(joinToken.balanceOf(GROUP_OWNER) == memberIds.length * 1e18, "entire batch refunded");
        require(groupJoin.joinedAmountByGroupId(address(token), 3, ACTION_ID, GROUP_ID) == 0, "all members exited");
    }
}
