// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupJoinStorage} from "../src/GroupJoinStorage.sol";
import {GroupJoin} from "../src/GroupJoin.sol";
import {GroupJoinContext} from "../src/interfaces/IGroupJoinExecutor.sol";
import {GroupManager} from "../src/GroupManager.sol";
import {MockMint} from "./mocks/MockMint.sol";
import {GroupActionStorage} from "../src/GroupActionStorage.sol";
import {GroupActionVerify} from "../src/GroupActionVerify.sol";
import {IGroupActionVerifyErrors, IGroupActionVerifyEvents} from "../src/interfaces/IGroupActionVerify.sol";
import {ProposalRewardStatus} from "@core/interfaces/IMint.sol";
import {RoundHistoryUint256} from "@libs/RoundHistoryUint256.sol";
import {RoundHistoryUint256Set} from "@libs/RoundHistoryUint256Set.sol";
import {MockGroupActionMemberNFT, MockGroupActionPhase} from "./mocks/GroupActionMocks.sol";

interface GroupActionVerifyVm {
    function expectRevert(bytes calldata revertData) external;
    function expectEmit(bool checkTopic1, bool checkTopic2, bool checkTopic3, bool checkData) external;
    function expectEmit(bool checkTopic1, bool checkTopic2, bool checkTopic3, bool checkData, address emitter) external;
}

contract VerificationRoster is GroupJoin {
    using RoundHistoryUint256 for RoundHistoryUint256.History;
    using RoundHistoryUint256Set for RoundHistoryUint256Set.Storage;

    // This fixture adds test-only roster mutations to the deployed GroupJoin implementation.
    bool public constant IS_TEST = true;

    constructor(address manager) GroupJoin(manager) {}

    function seed(address token, uint256 actionId, uint256 groupId, uint256 memberId, uint256 amount) external {
        GroupJoinStorage.registerMembership(_membership, token, 1, actionId, groupId, memberId);
        GroupJoinContext memory context;
        context.tokenAddress = token;
        context.round = 1;
        context.actionId = actionId;
        context.groupId = groupId;
        context.memberId = memberId;
        _increaseAmount(context, amount, 0);
    }

    function setGroup(address token, uint256 actionId, uint256 memberId, uint256 groupId) external {
        _membership.groupIdHistoryByMemberId[token][actionId][memberId].record(1, groupId);
    }

    function removeMember(address token, uint256 actionId, uint256 groupId, uint256 round, uint256 memberId) external {
        _membership.memberIdsByGroupId[token][actionId][groupId].remove(round, memberId);
    }

    function addMember(address token, uint256 actionId, uint256 groupId, uint256 memberId) external {
        _membership.memberIdsByGroupId[token][actionId][groupId].add(1, memberId);
    }

    function corruptSlot(address token, uint256 actionId, uint256 groupId) external {
        _membership.memberIdsByGroupId[token][actionId][groupId].slotHistory[0].record(1, 99);
    }
}

/// @dev Library-level suite: seeds the shared Layout directly and drives
///      GroupActionVerify through the real submission path with the verifier
///      pre-locked, bypassing only the election flow.
contract GroupActionVerifyTest is IGroupActionVerifyEvents {
    using RoundHistoryUint256 for RoundHistoryUint256.History;
    using RoundHistoryUint256Set for RoundHistoryUint256Set.Storage;

    GroupActionVerifyVm internal constant vm =
        GroupActionVerifyVm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address internal constant TOKEN = address(0x3001);
    uint256 internal constant ACTION_ID = 21;
    uint256 internal constant GROUP_A = 5;
    uint256 internal constant GROUP_B = 6;
    uint256 internal constant VERIFIER_ID = 1001;
    uint256 internal constant ROUND = 1;
    uint256 internal constant MEMBER_AMOUNT_A = 10e18;
    uint256 internal constant MEMBER_AMOUNT_B = 20e18;
    uint256 internal constant MEMBER_AMOUNT_C = 30e18;
    uint256 internal constant ACTION_REWARD = 120e18;

    VerificationRoster internal roster;
    GroupActionStorage.Layout internal _layout;
    GroupActionStorage.Protocol internal _protocol;
    MockGroupActionPhase internal phase;
    MockGroupActionMemberNFT internal memberNFT;

    constructor() {
        phase = new MockGroupActionPhase();
        phase.setCurrentPhase(3);
        phase.setPhaseInfo(3, 3000, 1000);
        phase.setPhaseInfo(4, 4000, 1000);
        memberNFT = new MockGroupActionMemberNFT();

        MockMint mint = new MockMint();
        mint.setPhaseAddress(address(phase));
        mint.setMemberNFTAddress(address(memberNFT));
        GroupManager manager = new GroupManager(address(mint));
        roster = new VerificationRoster(address(manager));
        _layout.GROUP_JOIN = roster;
        _protocol.mintAddress = address(this);
        _protocol.memberNFTAddress = address(memberNFT);
        _protocol.phaseAddress = address(phase);
        _layout.electedVerifierId[TOKEN][ACTION_ID][ROUND] = VERIFIER_ID;

        _seedMember(1, GROUP_A, MEMBER_AMOUNT_A);
        _seedMember(2, GROUP_A, MEMBER_AMOUNT_B);
        _seedMember(3, GROUP_A, MEMBER_AMOUNT_C);
        _seedMember(4, GROUP_B, 40e18);
    }

    function proposalRewardSettlement(address, uint256, uint256)
        external
        pure
        returns (uint256, ProposalRewardStatus)
    {
        return (ACTION_REWARD, ProposalRewardStatus.Unsettled);
    }

    function test_RevertIfOriginScoreAboveMax() external {
        _bindVerifier();
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.ScoreLimitExceeded.selector, 1, 101, 100));
        _submit(GROUP_A, 0, _scores(99, 101));
    }

    function test_RevertIfOriginScoreAtTypeMax() external {
        _bindVerifier();
        uint256[] memory scores = new uint256[](1);
        scores[0] = type(uint256).max;
        vm.expectRevert(abi.encodeWithSelector(IGroupActionVerifyErrors.ScoreLimitExceeded.selector, 0, type(uint256).max, 100));
        _submit(GROUP_A, 0, scores);
    }

    function test_AcceptsScoreAtMaxBoundary() external {
        _bindVerifier();
        _submit(GROUP_A, 0, _scores(100));

        (uint256 score, bool verified) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 1);
        require(score == 100 && verified, "origin score at max");
        (uint256 finalScore, bool finalVerified) = GroupActionVerify.finalScore(_layout, TOKEN, ROUND, ACTION_ID, 1);
        require(finalScore == MEMBER_AMOUNT_A * 100 && finalVerified, "final score at max");
        require(
            GroupActionVerify.totalActionFinalScore(_layout, TOKEN, ROUND, ACTION_ID) == MEMBER_AMOUNT_A * 100,
            "total accumulated"
        );
        require(GroupActionVerify.verifiedMemberCount(_layout, TOKEN, ROUND, ACTION_ID, GROUP_A) == 1, "cursor advanced");
    }

    function test_ScoreZeroVerifiesWithZeroContribution() external {
        _bindVerifier();
        _submit(GROUP_A, 0, _scores(0));

        (uint256 score, bool verified) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 1);
        require(score == 0 && verified, "zero score is verified");
        (uint256 finalScore, ) = GroupActionVerify.finalScore(_layout, TOKEN, ROUND, ACTION_ID, 1);
        require(finalScore == 0, "zero final score");
        require(GroupActionVerify.totalActionFinalScore(_layout, TOKEN, ROUND, ACTION_ID) == 0, "zero total");
        require(GroupActionVerify.verifiedMemberCount(_layout, TOKEN, ROUND, ACTION_ID, GROUP_A) == 1, "cursor advanced");
    }

    function test_ContinuousBatchesFollowSetOrder() external {
        _bindVerifier();
        _submit(GROUP_A, 0, _scores(100, 90));
        _submit(GROUP_A, 2, _scores(80));

        (uint256 score1, bool verified1) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 1);
        (uint256 score2, bool verified2) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 2);
        (uint256 score3, bool verified3) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 3);
        require(score1 == 100 && verified1, "member 1 first");
        require(score2 == 90 && verified2, "member 2 second");
        require(score3 == 80 && verified3, "member 3 third");
        require(
            GroupActionVerify.totalActionFinalScore(_layout, TOKEN, ROUND, ACTION_ID)
                == MEMBER_AMOUNT_A * 100 + MEMBER_AMOUNT_B * 90 + MEMBER_AMOUNT_C * 80,
            "total accumulated across batches"
        );
    }

    function test_VerificationHasNoProtocolBatchLimit() external {
        _bindVerifier();
        uint256 groupId = 7;
        uint256 memberCount = 101;
        uint256[] memory scores = new uint256[](memberCount);
        for (uint256 i; i < memberCount; ++i) {
            _seedMember(100 + i, groupId, 1e18);
            scores[i] = 100;
        }

        _submit(groupId, 0, scores);

        require(
            GroupActionVerify.verifiedMemberCount(_layout, TOKEN, ROUND, ACTION_ID, groupId) == memberCount,
            "101-member batch accepted"
        );
        require(
            GroupActionVerify.totalActionFinalScore(_layout, TOKEN, ROUND, ACTION_ID) == memberCount * 1e18 * 100,
            "all submitted scores counted"
        );
    }

    function test_RoundCompletesOnlyWhenAllGroupsVerified() external {
        _bindVerifier();
        _submit(GROUP_A, 0, _scores(100, 90));
        _submit(GROUP_A, 2, _scores(80));
        require(!GroupActionVerify.isRoundVerified(_layout, TOKEN, ROUND, ACTION_ID), "group B still pending");

        _submit(GROUP_B, 0, _scores(50));
        require(GroupActionVerify.isRoundVerified(_layout, TOKEN, ROUND, ACTION_ID), "round complete");
    }

    function test_PackedDeductionsFollowFrozenPositionsAcrossBatchesAndGroups() external {
        _bindVerifier();
        uint256 groupId = 7;
        for (uint256 i; i < 34; ++i) {
            _seedMember(100 + i, groupId, 1e18);
        }
        uint256[] memory first = new uint256[](31);
        for (uint256 i; i < first.length; ++i) first[i] = 100 - i;
        _submit(groupId, 0, first);
        (uint256 score, bool verified) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 131);
        require(!verified && score == 0, "next position is unverified");

        _submit(groupId, 31, _scores(0, 37, 100));
        _submit(GROUP_B, 0, _scores(42));
        for (uint256 i; i < 34; ++i) {
            (score, verified) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 100 + i);
            uint256 expected = 100 - i;
            if (i == 31) expected = 0;
            if (i == 32) expected = 37;
            if (i == 33) expected = 100;
            require(verified && score == expected, "packed score at frozen position");
        }
        (score, verified) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 4);
        require(verified && score == 42, "other group has its own first position");
    }

    function test_FullScoreHasZeroDeduction() external {
        _bindVerifier();
        _submit(GROUP_A, 0, _scores(100, 60));

        GroupActionStorage.GroupVerification storage verification = _layout.verificationByGroupId[TOKEN][ACTION_ID][ROUND][GROUP_A];
        require(verification.deductionsBySlot[0][0] == 0, "full score has zero deduction");
        require(verification.deductionsBySlot[0][1] == 40, "deduction stored");
        (uint256 score1, bool verified1) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 1);
        (uint256 score2, bool verified2) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 2);
        require(score1 == 100 && verified1, "full score decodes");
        require(score2 == 60 && verified2, "deduction decodes");
        require(
            GroupActionVerify.totalActionFinalScore(_layout, TOKEN, ROUND, ACTION_ID)
                == MEMBER_AMOUNT_A * 100 + MEMBER_AMOUNT_B * 60,
            "totals unchanged"
        );
    }

    function test_UnverifiedMemberBeyondCursorReturnsZero() external {
        _bindVerifier();
        _submit(GROUP_A, 0, _scores(100));

        (uint256 score, bool verified) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 2);
        require(score == 0 && !verified, "beyond cursor unverified");
        (uint256 finalScore, bool finalVerified) = GroupActionVerify.finalScore(_layout, TOKEN, ROUND, ACTION_ID, 2);
        require(finalScore == 0 && !finalVerified, "beyond cursor final zero");
    }

    function test_MemberOutsideMemberSetReturnsZero() external {
        _bindVerifier();
        _submit(GROUP_A, 0, _scores(100));
        roster.setGroup(TOKEN, ACTION_ID, 9, GROUP_A);

        (uint256 score, bool verified) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 9);
        require(score == 0 && !verified, "absent from member set is unverified");
    }

    function test_UnscoredGroupReturnsZero() external {
        _bindVerifier();

        (uint256 score, bool verified) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 4);
        require(score == 0 && !verified, "unscored group unverified");
    }

    function test_ScoredRoundSurvivesLaterRoundSetChurn() external {
        _bindVerifier();
        _submit(GROUP_A, 0, _scores(100, 60, 30));
        _submit(GROUP_B, 0, _scores(50));

        // Round 2: member 2 leaves, swap-and-pop displaces member 3 within the round-2 order.
        roster.removeMember(TOKEN, ACTION_ID, GROUP_A, ROUND + 1, 2);

        (uint256 score1, bool verified1) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 1);
        (uint256 score2, bool verified2) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 2);
        (uint256 score3, bool verified3) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 3);
        require(score1 == 100 && verified1, "member 1 keeps round score");
        require(score2 == 60 && verified2, "departing member keeps round score");
        require(score3 == 30 && verified3, "displaced member keeps round score");
        require(
            GroupActionVerify.totalActionFinalScore(_layout, TOKEN, ROUND, ACTION_ID)
                == MEMBER_AMOUNT_A * 100 + MEMBER_AMOUNT_B * 60 + MEMBER_AMOUNT_C * 30 + 40e18 * 50,
            "totals frozen across later rounds"
        );
        require(GroupActionVerify.isRoundVerified(_layout, TOKEN, ROUND, ACTION_ID), "round stays verified");
    }

    function test_RoundVerifiedTracksTheGroupCounter() external {
        _bindVerifier();
        _submit(GROUP_A, 0, _scores(100, 60, 30));
        require(!GroupActionVerify.isRoundVerified(_layout, TOKEN, ROUND, ACTION_ID), "partial round");
        require(_layout.verifiedGroupCountByRound[TOKEN][ACTION_ID][ROUND] == 1, "one group counted");

        _submit(GROUP_B, 0, _scores(50));
        require(GroupActionVerify.isRoundVerified(_layout, TOKEN, ROUND, ACTION_ID), "verified");
        require(
            _layout.verifiedGroupCountByRound[TOKEN][ACTION_ID][ROUND]
                == 2,
            "counter reaches the group count"
        );
    }

    /// 群游标与整轮游标必须分别报值：GROUP_A 收尾时本群完成但整轮仍开（`groupVerified = true`、
    /// `roundVerified = false`），GROUP_B 收尾时两者都为 true，两个布尔写反即失败。
    function test_OriginScoresSubmittedSeparatesGroupAndRoundVerified() external {
        _bindVerifier();
        vm.expectEmit(true, true, true, true, address(this));
        emit OriginScoresSubmitted({
            tokenAddress: TOKEN,
            actionId: ACTION_ID,
            groupId: GROUP_A,
            round: ROUND,
            verifierId: VERIFIER_ID,
            startIndex: 0,
            totalActionFinalScore: MEMBER_AMOUNT_A * 100 + MEMBER_AMOUNT_B * 90 + MEMBER_AMOUNT_C * 80,
            verifiedGroupCount: 1,
            roundVerified: false,
            groupVerified: true,
            submittedMemberCount: 3
        });
        _submit(GROUP_A, 0, _scores(100, 90, 80));
        require(_layout.totalGeneratedActionReward[TOKEN][ROUND] == 0, "one group does not complete the action");

        vm.expectEmit(true, true, true, true, address(this));
        emit OriginScoresSubmitted({
            tokenAddress: TOKEN,
            actionId: ACTION_ID,
            groupId: GROUP_B,
            round: ROUND,
            verifierId: VERIFIER_ID,
            startIndex: 0,
            totalActionFinalScore: MEMBER_AMOUNT_A * 100 + MEMBER_AMOUNT_B * 90 + MEMBER_AMOUNT_C * 80 + 40e18 * 50,
            verifiedGroupCount: 2,
            roundVerified: true,
            groupVerified: true,
            submittedMemberCount: 1
        });
        _submit(GROUP_B, 0, _scores(50));
        require(_layout.totalGeneratedActionReward[TOKEN][ROUND] == ACTION_REWARD, "whole action adds its reward once");
        require(
            _layout.totalGeneratedActionRewardByVerifierId[TOKEN][ROUND][VERIFIER_ID] == ACTION_REWARD,
            "elected verifier's action total"
        );
        require(_layout.actionIdsWithGeneratedActionReward[TOKEN][ROUND].length == 1, "one recorded action");
        require(_layout.actionIdsWithGeneratedActionReward[TOKEN][ROUND][0] == ACTION_ID, "recorded action id");
    }

    function test_SameRoundChurnKeepsFinalOrderVerifiable() external {
        _bindVerifier();
        // Member 2 leaves and re-joins within the round: the round keeps the final arrangement [1, 3, 2].
        roster.removeMember(TOKEN, ACTION_ID, GROUP_A, ROUND, 2);
        roster.setGroup(TOKEN, ACTION_ID, 2, 0);
        roster.addMember(TOKEN, ACTION_ID, GROUP_A, 2);
        roster.setGroup(TOKEN, ACTION_ID, 2, GROUP_A);

        _submit(GROUP_A, 0, _scores(100, 90, 80));

        (uint256 score1, bool verified1) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 1);
        (uint256 score2, bool verified2) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 2);
        (uint256 score3, bool verified3) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 3);
        require(score1 == 100 && verified1, "slot 0 scored first");
        require(score3 == 90 && verified3, "displaced member scored in new slot");
        require(score2 == 80 && verified2, "re-added member scored last");
        require(
            GroupActionVerify.totalActionFinalScore(_layout, TOKEN, ROUND, ACTION_ID)
                == MEMBER_AMOUNT_A * 100 + MEMBER_AMOUNT_C * 90 + MEMBER_AMOUNT_B * 80,
            "totals follow the final arrangement"
        );
        require(_layout.verificationByGroupId[TOKEN][ACTION_ID][ROUND][GROUP_A].deductionsBySlot[0][1] == 10, "deduction follows member 3");
    }

    function test_PartialBatchRemainderStaysUnverified() external {
        _bindVerifier();
        _submit(GROUP_A, 0, _scores(100));
        _submit(GROUP_A, 1, _scores(90));

        (uint256 score3, bool verified3) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 3);
        require(score3 == 0 && !verified3, "remainder stays unverified");
        require(
            GroupActionVerify.verifiedMemberCount(_layout, TOKEN, ROUND, ACTION_ID, GROUP_A) == 2,
            "cursor at batch boundary"
        );

        _submit(GROUP_A, 2, _scores(80));
        (score3, verified3) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 3);
        require(score3 == 80 && verified3, "remainder verified by final batch");
        (uint256 score1, bool verified1) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 1);
        require(score1 == 100 && verified1, "first batch untouched");
    }

    function test_SlotMismatchIsRejectedAsUnverified() external {
        _bindVerifier();
        _submit(GROUP_A, 0, _scores(100, 60));

        // Corrupt the slot lookup only: the member index still points at slot 0.
        roster.corruptSlot(TOKEN, ACTION_ID, GROUP_A);

        (uint256 score1, bool verified1) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 1);
        require(score1 == 0 && !verified1, "slot mismatch rejected");
        (uint256 final1, bool finalVerified1) = GroupActionVerify.finalScore(_layout, TOKEN, ROUND, ACTION_ID, 1);
        require(final1 == 0 && !finalVerified1, "slot mismatch final zero");
        (uint256 score2, bool verified2) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 2);
        require(score2 == 60 && verified2, "unrelated member unchanged");
    }

    function test_DeductionsIsolatedAcrossRounds() external {
        _bindVerifier();
        _submit(GROUP_A, 0, _scores(60));

        phase.setCurrentPhase(4);
        _layout.electedVerifierId[TOKEN][ACTION_ID][ROUND + 1] = VERIFIER_ID;
        GroupActionVerify.submitOriginScores(
            _layout, _protocol, TOKEN, ACTION_ID, VERIFIER_ID, GROUP_A, 0, _scores(100), ROUND + 1
        );

        (uint256 score1, bool verified1) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 1);
        (uint256 score2, bool verified2) = GroupActionVerify.originScore(_layout, TOKEN, ROUND + 1, ACTION_ID, 1);
        require(score1 == 60 && verified1, "round 1 deduction intact");
        require(score2 == 100 && verified2, "round 2 full score decodes from empty slot");
        require(_layout.verificationByGroupId[TOKEN][ACTION_ID][ROUND][GROUP_A].deductionsBySlot[0][0] == 40, "round 1 slot");
        require(_layout.verificationByGroupId[TOKEN][ACTION_ID][ROUND + 1][GROUP_A].deductionsBySlot[0][0] == 0, "round 2 no slot");
        require(
            GroupActionVerify.totalActionFinalScore(_layout, TOKEN, ROUND + 1, ACTION_ID) == MEMBER_AMOUNT_A * 100,
            "round 2 totals"
        );
    }

    function test_MemberWithoutGroupReturnsZero() external {
        _bindVerifier();
        _submit(GROUP_A, 0, _scores(100, 60, 30));

        (uint256 score, bool verified) = GroupActionVerify.originScore(_layout, TOKEN, ROUND, ACTION_ID, 99);
        require(score == 0 && !verified, "no group attribution is unverified");
    }

    function _seedMember(uint256 memberId, uint256 groupId, uint256 amount) internal {
        roster.seed(TOKEN, ACTION_ID, groupId, memberId, amount);
        GroupActionVerify.addVerificationGroup(_layout, TOKEN, ROUND, ACTION_ID, groupId);
    }

    function _bindVerifier() internal {
        // The library runs via delegatecall and inherits this frame's msg.sender, and the
        // cheatcode prank does not reach delegatecalls, so bind the owner at call time.
        memberNFT.setOwner(VERIFIER_ID, msg.sender);
    }

    function _submit(uint256 groupId, uint256 startIndex, uint256[] memory scores) internal {
        GroupActionVerify.submitOriginScores(_layout, _protocol, TOKEN, ACTION_ID, VERIFIER_ID, groupId, startIndex, scores, ROUND);
    }

    function _scores(uint256 a) internal pure returns (uint256[] memory out) {
        out = new uint256[](1);
        out[0] = a;
    }

    function _scores(uint256 a, uint256 b) internal pure returns (uint256[] memory out) {
        out = new uint256[](2);
        out[0] = a;
        out[1] = b;
    }

    function _scores(uint256 a, uint256 b, uint256 c) internal pure returns (uint256[] memory out) {
        out = new uint256[](3);
        out[0] = a;
        out[1] = b;
        out[2] = c;
    }
}
