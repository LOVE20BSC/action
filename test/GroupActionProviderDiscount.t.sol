// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";
import {Vm} from "@forge-std/Vm.sol";

contract GroupActionProviderDiscountTest is GroupActionExecutorTestBase {
    uint256 private constant SCORED_ACTION_ID = ACTION_ID + 1;

    function testAlternatingProvidersUseTheirOwnCapWithinOneBatch() external {
        _openDiscountAction(1);
        _selfFund(GROUP_ID, PROVIDER_ID, 2e18);
        _selfFund(GROUP_ID, VERIFIER_ID, 3e18);
        uint256[] memory scores = new uint256[](6);
        for (uint256 i; i < 4; ++i) {
            memberNFT.setOwner(100 + i, MEMBER1);
            _sponsor(i % 2 == 0 ? PROVIDER_ID : VERIFIER_ID, 100 + i, 5e18);
            scores[i + 2] = i + 1;
        }
        _openVerification(CREATION_PHASE, 50);
        _verify(GROUP_ID, 0, scores);
        _assertLayer(CREATION_PHASE, PROVIDER_ID, 0, 8e18, 8);
        _assertLayer(CREATION_PHASE, VERIFIER_ID, 0, 18e18, 18);
        _assertLayer(CREATION_PHASE, GROUP_ID, 0, 24e18, 24);
        _assertConserved(CREATION_PHASE, GROUP_ID, 50e18);
    }

    function testLayerCapsAreIndependentAndOnlyTheSourceGroupGetsTheRemainder() external {
        _openDiscountAction(2);
        _activateOtherGroup();
        _selfFund(GROUP_ID, VERIFIER_ID, 7e18);
        _sponsor(VERIFIER_ID, PROVIDER_ID, 1e18);
        _selfFund(GROUP_ID, PROVIDER_ID, 2e18);
        _sponsor(PROVIDER_ID, MEMBER1_ID, 1e18);
        _selfFund(GROUP_ID, MEMBER1_ID, 9e18);
        _selfFund(GROUP_B_ID, MEMBER2_ID, 2e18);

        _openVerification(CREATION_PHASE, 400);
        uint256[] memory scores = new uint256[](3);
        scores[2] = 3;
        _verify(GROUP_ID, 0, scores);
        _verify(GROUP_B_ID, 0, _ids(5));

        _assertLayer(CREATION_PHASE, PROVIDER_ID, 0, 6e18, 60);
        _assertLayer(CREATION_PHASE, VERIFIER_ID, 1, 21e18, 210);
        _assertLayer(CREATION_PHASE, GROUP_ID, 0, 24e18, 240);
        _assertLayer(CREATION_PHASE, GROUP_ID, 1, 9e18, 90);
        _assertLayer(CREATION_PHASE, GROUP_ID, 2, 30e18, 300);
        require(executor.totalActionFinalScore(address(token), CREATION_PHASE, SCORED_ACTION_ID) == 40e18);
        _assertConserved(CREATION_PHASE, GROUP_ID, 30e18);
        _assertConserved(CREATION_PHASE, GROUP_B_ID, 10e18);
    }

    function testZeroOwnCapOmitsIndexesButDoesNotStopTheUpstreamProvider() external {
        _openDiscountAction(type(uint256).max);
        _selfFund(GROUP_ID, VERIFIER_ID, 2e18);
        _sponsor(VERIFIER_ID, PROVIDER_ID, 1e18);
        _sponsor(PROVIDER_ID, MEMBER1_ID, 5e18);

        _openVerification(CREATION_PHASE, 23);
        uint256[] memory scores = new uint256[](3);
        scores[1] = 3;
        scores[2] = 4;
        _verify(GROUP_ID, 0, scores);

        _assertLayer(CREATION_PHASE, PROVIDER_ID, 0, 0, 0);
        _assertLayer(CREATION_PHASE, VERIFIER_ID, 0, 3e18, 3);
        _assertLayer(CREATION_PHASE, VERIFIER_ID, 1, 8e18, 8);
        _assertLayer(CREATION_PHASE, GROUP_ID, 0, 20e18, 20);
        _assertLayer(CREATION_PHASE, GROUP_ID, 1, 15e18, 15);
        _assertLayer(CREATION_PHASE, GROUP_ID, 2, 23e18, 23);
        _assertLayer(CREATION_PHASE, GROUP_ID, type(uint256).max, 23e18, 23);
        (uint256 depth, uint256[] memory rewards) = executor.providerGeneratedActionRewardsByGroupId(
            address(token), CREATION_PHASE, SCORED_ACTION_ID, GROUP_ID, VERIFIER_ID
        );
        require(depth == type(uint256).max && rewards.length == 3, "only the real path is materialized");
        require(rewards[0] == 3 && rewards[1] == 8 && rewards[2] == 0);
        _assertReverseIndex(CREATION_PHASE, PROVIDER_ID, 0);
        _assertReverseIndex(CREATION_PHASE, GROUP_ID, 0);
        _assertReverseIndex(CREATION_PHASE, VERIFIER_ID, 1);
        require(_positiveCount(CREATION_PHASE) == 2, "exactly owner and positive upstream indexed");
        _assertConserved(CREATION_PHASE, GROUP_ID, 23e18);
    }

    function testZeroTraceDepthGivesAllImplicitLayersToTheOwner() external {
        _openDiscountAction(0);
        _selfFund(GROUP_ID, PROVIDER_ID, 2e18);
        _sponsor(PROVIDER_ID, MEMBER1_ID, 3e18);
        _openVerification(CREATION_PHASE, 24);
        _verify(GROUP_ID, 0, _pair(0, 4));

        for (uint256 layer; layer < 3; ++layer) {
            _assertLayer(CREATION_PHASE, GROUP_ID, layer, 12e18, 24);
            _assertLayer(CREATION_PHASE, PROVIDER_ID, layer, 0, 0);
        }
        require(_positiveCount(CREATION_PHASE) == 1);
        _assertReverseIndex(CREATION_PHASE, PROVIDER_ID, 0);
        _assertConserved(CREATION_PHASE, GROUP_ID, 12e18);
    }

    function testSelfFundedAndOwnerScoresKeepTheirFullWeightAtEveryLayer() external {
        _openDiscountAction(type(uint256).max);
        _selfFund(GROUP_ID, GROUP_ID, 1e18);
        _selfFund(GROUP_ID, MEMBER1_ID, 3e18);
        _openVerification(CREATION_PHASE, 17);
        _verify(GROUP_ID, 0, _pair(5, 4));
        for (uint256 layer; layer < 3; ++layer) {
            _assertLayer(CREATION_PHASE, GROUP_ID, layer, 17e18, 17);
        }
        require(_positiveCount(CREATION_PHASE) == 1);
        _assertReverseIndex(CREATION_PHASE, GROUP_ID, 0);
        _assertConserved(CREATION_PHASE, GROUP_ID, 17e18);
    }

    function testProviderExitBeforeCloseZeroesCapEvenWhenQuotaIsUsedAfterExit() external {
        _openDiscountAction(1);
        _selfFund(GROUP_ID, PROVIDER_ID, 2e18);
        _grant(PROVIDER_ID, MEMBER1_ID, 3e18);
        _exitOn(address(token), SCORED_ACTION_ID, PROVIDER_ID);
        _spend(PROVIDER_ID, MEMBER1_ID, 3e18);
        _openVerification(CREATION_PHASE, 24);
        _verify(GROUP_ID, 0, _ids(4));

        _assertLayer(CREATION_PHASE, PROVIDER_ID, 0, 0, 0);
        _assertLayer(CREATION_PHASE, GROUP_ID, 0, 12e18, 24);
        _assertReverseIndex(CREATION_PHASE, PROVIDER_ID, 0);
        _assertConserved(CREATION_PHASE, GROUP_ID, 12e18);
    }

    function testProviderSwitchAfterClosePreservesOldCapAndZeroesNextRoundCap() external {
        _openDiscountAction(1);
        _activateOtherGroup();
        _voteForVerification(CREATION_PHASE + 1);
        _selfFund(GROUP_ID, PROVIDER_ID, 2e18);
        _sponsor(PROVIDER_ID, MEMBER1_ID, 3e18);

        _openVerification(CREATION_PHASE, 24);
        _exitOn(address(token), SCORED_ACTION_ID, PROVIDER_ID);
        _selfFund(GROUP_B_ID, PROVIDER_ID, 10e18);
        _verify(GROUP_ID, 0, _pair(0, 4));
        _assertLayer(CREATION_PHASE, PROVIDER_ID, 0, 8e18, 16);
        _assertLayer(CREATION_PHASE, GROUP_ID, 0, 4e18, 8);
        _assertConserved(CREATION_PHASE, GROUP_ID, 12e18);

        _openVerification(CREATION_PHASE + 1, 24);
        _verify(GROUP_ID, 0, _ids(4));
        _verify(GROUP_B_ID, 0, _ids(0));
        _assertLayer(CREATION_PHASE + 1, PROVIDER_ID, 0, 0, 0);
        _assertLayer(CREATION_PHASE + 1, GROUP_ID, 0, 12e18, 24);
        _assertReverseIndex(CREATION_PHASE + 1, PROVIDER_ID, 0);
        _assertConserved(CREATION_PHASE + 1, GROUP_ID, 12e18);
        _assertLayer(CREATION_PHASE, PROVIDER_ID, 0, 8e18, 16);
    }

    function testSplittingBatchesAroundANewAttributionPreservesScoresAndRewards() external {
        _openDiscountAction(2);
        _voteForVerification(CREATION_PHASE + 1);
        _selfFund(GROUP_ID, PROVIDER_ID, 1e18);
        _sponsor(PROVIDER_ID, MEMBER1_ID, 3e18);
        _sponsor(PROVIDER_ID, MEMBER2_ID, 3e18);
        _openVerification(CREATION_PHASE, 24);

        Vm forgeVm = Vm(address(vm));
        uint256 snapshot = forgeVm.snapshotState();
        uint256[] memory scores = new uint256[](3);
        scores[1] = 4;
        scores[2] = 4;
        _verify(GROUP_ID, 0, scores);
        bytes32 singleBatch = _batchResult();
        require(forgeVm.revertToState(snapshot));

        _verify(GROUP_ID, 0, _pair(0, 4));
        (uint256 firstProvider,) = groupMemberRelation.parentId(GROUP_ID, VERIFIER_ID);
        require(firstProvider == 0);
        _sponsor(PROVIDER_ID, VERIFIER_ID, 1e18);
        uint256 relationPhase;
        (firstProvider, relationPhase) = groupMemberRelation.parentId(GROUP_ID, VERIFIER_ID);
        require(
            firstProvider == PROVIDER_ID && relationPhase == phase.currentPhase(), "new edge between submissions"
        );
        _verify(GROUP_ID, 2, _ids(4));

        require(_batchResult() == singleBatch, "split and one-shot results match");
        _assertLayer(CREATION_PHASE, PROVIDER_ID, 0, 8e18, 8);
        _assertLayer(CREATION_PHASE, GROUP_ID, 0, 16e18, 16);
        _assertLayer(CREATION_PHASE, GROUP_ID, 1, 24e18, 24);
        _assertReverseIndex(CREATION_PHASE, PROVIDER_ID, 1);
        _assertReverseIndex(CREATION_PHASE, VERIFIER_ID, 0);
        _assertConserved(CREATION_PHASE, GROUP_ID, 24e18);
    }

    function testFuzzLayerCapAndRewardFollowTheClosedAmounts(
        uint8 actorInput,
        uint8 providerInput,
        uint8 scoreInput,
        uint256 traceDepth
    ) external {
        uint256 actorAmount = (uint256(actorInput) + 1) * 1e18;
        uint256 providerOwn = uint256(providerInput) * 1e18;
        uint256 origin = scoreInput % 101;
        _openDiscountAction(traceDepth);
        _sponsor(GROUP_ID, PROVIDER_ID, 1e18);
        if (providerOwn != 0) _selfFund(GROUP_ID, PROVIDER_ID, providerOwn);
        _sponsor(PROVIDER_ID, MEMBER1_ID, actorAmount);

        uint256 weighted = actorAmount * origin;
        uint256 reward = 2 * weighted + 1;
        _openVerification(CREATION_PHASE, reward);
        _verify(GROUP_ID, 0, _pair(0, origin));

        uint256 expectedCap = traceDepth == 0 ? 0 : (providerOwn < actorAmount ? providerOwn : actorAmount);
        uint256 providerScore = expectedCap * origin;
        _assertLayer(CREATION_PHASE, PROVIDER_ID, 0, providerScore, _reward(reward, providerScore, weighted));
        _assertLayer(CREATION_PHASE, GROUP_ID, 0, weighted - providerScore, _reward(reward, weighted - providerScore, weighted));
        if (origin != 0) {
            (uint256 actual,) = executor.providerScoreAtLayer(address(token), CREATION_PHASE, SCORED_ACTION_ID, GROUP_ID, PROVIDER_ID, 0);
            require(actual / origin <= actorAmount, "provider cap cannot exceed actor amount");
        }
        _assertReverseIndex(CREATION_PHASE, PROVIDER_ID, providerScore == 0 ? 0 : 1);
        _assertConserved(CREATION_PHASE, GROUP_ID, weighted);
    }

    function _openDiscountAction(uint256 traceDepth) private {
        _createActionWith(SCORED_ACTION_ID, _targetDataWithTraceDepth(traceDepth));
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), SCORED_ACTION_ID, VERIFIER_ID, "verifier");
        _voteForVerification(CREATION_PHASE);
        _atPhase(CREATION_PHASE + 1);
        _fundTokenFor(GROUP_OWNER, 2 * ACTIVATION_STAKE);
        _activateGroupOn(address(token), SCORED_ACTION_ID, GROUP_ID);
    }

    function _voteForVerification(uint256 round) private {
        vote.setVotesNum(address(token), round, 1000e18);
        vote.setVotesNumByProposalId(address(token), round, SCORED_ACTION_ID, 1000e18);
        _castVotesForActionAt(SCORED_ACTION_ID, MEMBER1_ID, VERIFIER_ID, 100e18, round);
    }

    function _activateOtherGroup() private {
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        _activateGroupOn(address(token), SCORED_ACTION_ID, GROUP_B_ID);
    }

    function _selfFund(uint256 groupId, uint256 memberId, uint256 amount) private {
        _fundJoinTokenFor(memberNFT.ownerOf(memberId), amount);
        _joinOn(address(token), SCORED_ACTION_ID, groupId, memberId, amount);
    }

    function _grant(uint256 providerId, uint256 memberId, uint256 amount) private {
        address funder = memberNFT.ownerOf(providerId);
        _fundJoinTokenFor(funder, amount);
        vm.prank(funder);
        groupJoin.addProviderQuotas(address(joinToken), GROUP_ID, providerId, _ids(memberId), _ids(amount));
    }

    function _spend(uint256 providerId, uint256 memberId, uint256 amount) private {
        vm.prank(memberNFT.ownerOf(memberId));
        groupJoin.join(address(token), SCORED_ACTION_ID, GROUP_ID, memberId, amount, providerId, new string[](0));
    }

    function _sponsor(uint256 providerId, uint256 memberId, uint256 amount) private {
        _grant(providerId, memberId, amount);
        _spend(providerId, memberId, amount);
    }

    function _openVerification(uint256 round, uint256 reward) private {
        _atPhase(round + 2);
        _setProposalReward(address(token), round, SCORED_ACTION_ID, reward);
    }

    function _verify(uint256 groupId, uint256 start, uint256[] memory scores) private {
        uint256 round = executor.currentVerifyRound();
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), SCORED_ACTION_ID, VERIFIER_ID, groupId, start, scores, round);
    }

    function _pair(uint256 first, uint256 second) private pure returns (uint256[] memory scores) {
        scores = new uint256[](2);
        scores[0] = first;
        scores[1] = second;
    }

    function _reward(uint256 reward, uint256 score, uint256 weighted) private pure returns (uint256) {
        return weighted == 0 ? 0 : reward * score / weighted;
    }

    function _layerReward(uint256 round, uint256 providerId, uint256 layer) private view returns (uint256) {
        return executor.providerGeneratedActionRewardByGroupIdByLayer(address(token), round, SCORED_ACTION_ID, GROUP_ID, providerId, layer);
    }

    function _assertLayer(uint256 round, uint256 providerId, uint256 layer, uint256 expectedScore, uint256 expectedAmount)
        private view
    {
        (uint256 score,) = executor.providerScoreAtLayer(address(token), round, SCORED_ACTION_ID, GROUP_ID, providerId, layer);
        require(score == expectedScore, "provider and owner receive the expected layer scores");
        require(_layerReward(round, providerId, layer) == expectedAmount, "score yields expected layer amount");
    }

    function _positiveCount(uint256 round) private view returns (uint256 count) {
        (, count) = executor.providerIdsWithPositiveScoreByActionIdByGroupId(address(token), round, SCORED_ACTION_ID, GROUP_ID, 0, 0, false);
    }

    function _assertReverseIndex(uint256 round, uint256 providerId, uint256 expectedCount) private view {
        (uint256[] memory groups, uint256 groupCount) = executor.groupIdsWithProviderRewardByProviderId(address(token), round, providerId, 0, 2, false);
        (uint256[] memory actions, uint256 actionCount) = executor.actionIdsWithProviderRewardByGroupIdByProviderId(address(token), round, GROUP_ID, providerId, 0, 2, false);
        require(groupCount == expectedCount && actionCount == expectedCount, "both reverse indexes have the expected size");
        if (expectedCount != 0) require(groups[0] == GROUP_ID && actions[0] == SCORED_ACTION_ID, "indexed reward source");
    }

    function _assertConserved(uint256 round, uint256 groupId, uint256 expected) private view {
        (uint256[] memory ids, uint256 total) = executor.providerIdsWithPositiveScoreByActionIdByGroupId(address(token), round, SCORED_ACTION_ID, groupId, 0, 10, false);
        require(ids.length == total, "complete provider set for this fixture");
        for (uint256 i; i < ids.length; ++i) {
            for (uint256 j; j < i; ++j) require(ids[i] != ids[j], "provider indexed once across layers");
        }
        for (uint256 layer; layer < 3; ++layer) {
            uint256 sum;
            for (uint256 i; i < ids.length; ++i) {
                (uint256 score, uint256 groupScore) = executor.providerScoreAtLayer(address(token), round, SCORED_ACTION_ID, groupId, ids[i], layer);
                require(groupScore == expected, "group's closed final score");
                sum += score;
            }
            require(sum == expected, "provider scores conserve the group final score in every layer");
        }
    }

    function _batchResult() private view returns (bytes32) {
        return keccak256(abi.encode(
            _layerReward(CREATION_PHASE, PROVIDER_ID, 0),
            _layerReward(CREATION_PHASE, GROUP_ID, 0),
            _layerReward(CREATION_PHASE, GROUP_ID, 1),
            _positiveCount(CREATION_PHASE),
            executor.verifiedMemberCount(address(token), CREATION_PHASE, SCORED_ACTION_ID, GROUP_ID)
        ));
    }
}
