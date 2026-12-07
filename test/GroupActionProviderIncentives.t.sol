// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";
import {IGroupActionExecutorEvents} from "../src/interfaces/IGroupActionExecutor.sol";
import {MAX_PROVIDER_LAYERS} from "../src/ProviderIncentives.sol";
import {IGroupActionJoinErrors} from "../src/interfaces/IGroupActionJoin.sol";
import {MockGroupActionToken} from "./mocks/GroupActionExecutorMocks.sol";

contract GroupActionProviderIncentivesTest is GroupActionExecutorTestBase {
    uint256 private constant DISTINCT_PROVIDER_ACTOR_COUNT = 20;
    uint256 private constant VERIFICATION_RETRY_GAS_LIMIT = 2_000_000;

    function testSevenProviderLayersFollowTheJoinSnapshot() external {
        uint256 actionId = ACTION_ID + 2;
        uint256[MAX_PROVIDER_LAYERS] memory chain;
        chain[0] = PROVIDER_ID;
        chain[1] = VERIFIER_ID;
        _fundJoinTokenFor(PROVIDER, 2e18);
        _fundJoinTokenFor(VERIFIER, 2e18);
        for (uint256 i = 2; i < chain.length; ++i) {
            uint256 providerId = 100 + i;
            address owner = address(uint160(0x1000 + providerId));
            chain[i] = providerId;
            memberNFT.setOwner(providerId, owner);
            _fundJoinTokenFor(owner, 2e18);
        }

        bytes memory creationData = _targetDataWithTraceDepth(chain.length);
        _createActionWith(actionId, creationData);
        vote.setVotesNumByProposalId(address(token), CREATION_PHASE, actionId, 1000e18);
        vm.prank(VERIFIER);
        executor.submitVerifierApplication(address(token), actionId, VERIFIER_ID, "verifier");
        _castVotesForActionAt(actionId, MEMBER1_ID, VERIFIER_ID, 100e18, CREATION_PHASE);

        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        _fundJoinTokenFor(GROUP_OWNER, 1e18);
        vm.prank(GROUP_OWNER);
        executor.activateGroup(address(token), actionId, GROUP_ID, _defaultConfig());
        _joinOn(address(token), actionId, GROUP_ID, GROUP_OWNER_ID, 1e18);

        for (uint256 reverseIndex = chain.length; reverseIndex > 0; --reverseIndex) {
            uint256 index = reverseIndex - 1;
            uint256 providerId = chain[index];
            if (index + 1 == chain.length) {
                _joinSelfFunded(actionId, providerId, 1e18);
            } else {
                _joinWithProvider(actionId, providerId, 1e18, chain[index + 1]);
                _joinSelfFunded(actionId, providerId, 1e18);
            }
        }
        _joinWithProvider(actionId, MEMBER1_ID, 1e18, chain[0]);

        _atPhase(4);
        _setProposalReward(address(token), 2, actionId, PROPOSAL_REWARD);
        uint256[] memory scores = new uint256[](chain.length + 2);
        for (uint256 i; i < scores.length; ++i) scores[i] = i >= 2 && i <= chain.length ? 50 : 100;
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), actionId, VERIFIER_ID, GROUP_ID, 0, scores);

        require(executor.providerTraceDepth(address(token), actionId) == chain.length, "action depth stored");
        for (uint256 layer; layer < chain.length; ++layer) {
            (uint256 score, uint256 groupScore) = executor.providerScoreAtLayer(
                address(token), 2, actionId, GROUP_ID, chain[layer], layer
            );
            require(score == 100e18 && groupScore == scores.length * 100e18, "expected depth score");
            (uint256 traceDepth, uint256[] memory rewards) =
                executor.providerGeneratedActionRewardsByGroupId(address(token), 2, actionId, GROUP_ID, chain[layer]);
            require(
                traceDepth == chain.length && rewards.length == traceDepth
                    && rewards[layer] == PROPOSAL_REWARD / scores.length,
                "all layers and their configured depth are queryable together"
            );
        }
        (uint256 unsupportedScore,) =
            executor.providerScoreAtLayer(address(token), 2, actionId, GROUP_ID, GROUP_ID, chain.length);
        require(unsupportedScore == 0, "layers beyond the protocol cap have no score");
    }

    function _joinWithProvider(uint256 actionId, uint256 memberId, uint256 amount, uint256 providerId) private {
        uint256[] memory memberIds = _ids(memberId);
        uint256[] memory amounts = _ids(amount);
        vm.prank(memberNFT.ownerOf(providerId));
        executor.addProviderQuota(address(token), actionId, GROUP_ID, providerId, memberIds, amounts);
        vm.prank(memberNFT.ownerOf(memberId));
        executor.join(address(token), actionId, GROUP_ID, memberId, amount, providerId, new string[](0));
    }

    function _joinSelfFunded(uint256 actionId, uint256 memberId, uint256 amount) private {
        vm.prank(memberNFT.ownerOf(memberId));
        executor.join(address(token), actionId, GROUP_ID, memberId, amount, 0, new string[](0));
    }

    function testDistinctExitedProvidersHaveZeroCapAndNoPositiveIndexes() external {
        uint256 actionId = ACTION_ID + 1;
        _createActionWith(actionId, _targetDataWithTraceDepth(MAX_PROVIDER_LAYERS));
        vote.setVotesNumByProposalId(address(token), CREATION_PHASE, actionId, 1000e18);
        vm.prank(VERIFIER);
        executor.submitVerifierApplication(address(token), actionId, VERIFIER_ID, "verifier");
        _castVotesForActionAt(actionId, MEMBER1_ID, VERIFIER_ID, 100e18, CREATION_PHASE);

        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        _activateGroupOn(address(token), actionId, GROUP_ID);
        _joinDistinctProviderActors(actionId);

        _atPhase(4);
        _setProposalReward(address(token), CREATION_PHASE, actionId, PROPOSAL_REWARD);
        uint256[] memory scores = new uint256[](DISTINCT_PROVIDER_ACTOR_COUNT / 2);
        for (uint256 i; i < scores.length; ++i) scores[i] = 100;
        for (uint256 start; start < DISTINCT_PROVIDER_ACTOR_COUNT; start += scores.length) {
            vm.prank(VERIFIER);
            executor.submitOriginScores{gas: VERIFICATION_RETRY_GAS_LIMIT}(
                address(token), actionId, VERIFIER_ID, GROUP_ID, start, scores
            );
        }
        require(executor.verifiedMemberCount(address(token), CREATION_PHASE, actionId, GROUP_ID) == DISTINCT_PROVIDER_ACTOR_COUNT);
        _assertNoDistinctProviderRewards(actionId);
    }

    function _joinDistinctProviderActors(uint256 actionId) private {
        for (uint256 i; i < DISTINCT_PROVIDER_ACTOR_COUNT; ++i) {
            uint256 actorId = _distinctProviderActorId(i);
            uint256 providerId = actorId + MAX_PROVIDER_LAYERS;
            for (uint256 id = actorId; id <= providerId; ++id) {
                address owner = address(uint160(0x2000 + id));
                memberNFT.setOwner(id, owner);
                if (id != actorId) _fundJoinTokenFor(owner, 1e18);
            }
            _joinSelfFunded(actionId, providerId, 1e18);
            vm.prank(memberNFT.ownerOf(providerId));
            executor.exit(address(token), actionId, providerId);
            for (uint256 id = providerId; id > actorId + 1; --id) {
                _joinWithProvider(actionId, id - 1, 1e18, id);
                vm.prank(memberNFT.ownerOf(id - 1));
                executor.exit(address(token), actionId, id - 1);
            }
            _joinWithProvider(actionId, actorId, 1e18, actorId + 1);
        }
    }

    function _assertNoDistinctProviderRewards(uint256 actionId) private view {
        (uint256[] memory providers, uint256 providerCount) = executor.providerIdsWithPositiveScoreByActionIdByGroupId(
            address(token), CREATION_PHASE, actionId, GROUP_ID, 0, 1, false
        );
        require(providerCount == 1 && providers[0] == GROUP_ID, "only the owner is indexed");
        for (uint256 layer; layer < MAX_PROVIDER_LAYERS; ++layer) {
            require(
                executor.providerGeneratedActionRewardByGroupIdByLayer(
                    address(token), CREATION_PHASE, actionId, GROUP_ID, GROUP_ID, layer
                ) == PROPOSAL_REWARD,
                "all uncredited scores accrue to the owner"
            );
            for (uint256 i; i < DISTINCT_PROVIDER_ACTOR_COUNT; ++i) {
                uint256 providerId = _distinctProviderActorId(i) + layer + 1;
                require(
                    executor.providerGeneratedActionRewardByGroupIdByLayer(
                        address(token), CREATION_PHASE, actionId, GROUP_ID, providerId, layer
                    ) == 0,
                    "exited provider has no layer reward"
                );
            }
        }
    }

    function _distinctProviderActorId(uint256 index) private pure returns (uint256) {
        return 100 + index * (MAX_PROVIDER_LAYERS + 1);
    }

    function testPositiveProviderScoreRegistersGroupAndActionIndexes() external {
        _prepareRound();
        _fundAndRejoinProvider(PROVIDER_QUOTA);
        _atPhase(4);
        _setProposalReward(address(token), 2, ACTION_ID, PROPOSAL_REWARD);

        _submitScores(_ids(100));
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 1, _pair(50, 0));

        _assertProviderScores(7500e18, 7500e18, 17500e18);

        (uint256[] memory groupIds, uint256 groupCount) =
            executor.groupIdsWithProviderRewardByProviderId(address(token), 2, PROVIDER_ID, 0, 1, false);
        require(groupCount == 1 && groupIds[0] == GROUP_ID, "positive Provider score adds a group");
        (uint256[] memory actionIds, uint256 actionCount) = executor.actionIdsWithProviderRewardByGroupIdByProviderId(
            address(token), 2, GROUP_ID, PROVIDER_ID, 0, 1, false
        );
        require(actionCount == 1 && actionIds[0] == ACTION_ID, "positive Provider score adds an action");

        _assertOwnerAndExternalProviderPages();
        uint256 attributed = PROPOSAL_REWARD * 3 / 7;
        (, uint256[] memory rewards) =
            executor.providerGeneratedActionRewardsByGroupId(address(token), 2, ACTION_ID, GROUP_ID, PROVIDER_ID);
        require(rewards[0] == attributed && rewards[1] == 0, "source attribution uses the total action score");
        require(
            executor.totalGeneratedActionRewardByProviderIdByLayer(address(token), 2, PROVIDER_ID, 0) == attributed,
            "round attribution matches the indexed source"
        );
        uint256 groupReward = executor.totalGeneratedActionRewardByGroupId(address(token), 2, GROUP_ID);
        uint256[] memory ownerRewards =
            executor.totalProviderGeneratedActionRewardsByGroupId(address(token), 2, GROUP_ID, GROUP_ID);
        require(groupReward == PROPOSAL_REWARD && ownerRewards.length == MAX_PROVIDER_LAYERS, "bounded totals");
        require(ownerRewards[0] == PROPOSAL_REWARD * 4 / 7, "owner attribution is tracked separately");
        require(ownerRewards[1] == groupReward && ownerRewards[2] == groupReward, "unused layers accrue to owner");
    }

    function _assertOwnerAndExternalProviderPages() private view {
        (uint256[] memory forward, uint256 forwardCount) = executor.providerIdsWithPositiveScoreByActionIdByGroupId(
            address(token), 2, ACTION_ID, GROUP_ID, 0, 2, false
        );
        (uint256[] memory reverse, uint256 reverseCount) = executor.providerIdsWithPositiveScoreByActionIdByGroupId(
            address(token), 2, ACTION_ID, GROUP_ID, 0, 2, true
        );
        require(forwardCount == 2 && reverseCount == 2, "both directions enumerate the complete set");
        require(
            (forward[0] == PROVIDER_ID && forward[1] == GROUP_ID)
                || (forward[0] == GROUP_ID && forward[1] == PROVIDER_ID),
            "owner and external provider are both present"
        );
        require(reverse[0] == forward[1] && reverse[1] == forward[0], "reverse traverses the same list");
    }

    function testIndirectProviderUsesTheClosedJoinRoundAcrossBatches() external {
        _openJoinPhase();
        _castVotesForAt(VERIFIER_ID, 100e18, 3);
        vote.setVotesNum(address(token), 3, 100e18);
        vote.setVotesNumByProposalId(address(token), 3, ACTION_ID, 100e18);
        _fundJoinTokenFor(PROVIDER, 25e18);
        _fundJoinTokenFor(VERIFIER, 26e18);
        _join(VERIFIER_ID, 25e18, 0);
        _grantQuota(VERIFIER_ID, PROVIDER_ID, 1e18);
        _join(PROVIDER_ID, 1e18, VERIFIER_ID);
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 10e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 15e18);
        _join(MEMBER1_ID, 10e18, PROVIDER_ID);
        _join(MEMBER2_ID, 15e18, PROVIDER_ID);

        _atPhase(4);
        _setProposalReward(address(token), 2, ACTION_ID, PROPOSAL_REWARD);
        uint256[] memory scores = new uint256[](3);
        scores[2] = 100;
        _submitScores(scores);
        _withdraw(VERIFIER_ID, 24e18);
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 3, _ids(100));
        require(_indirectReward(2, VERIFIER_ID) == PROPOSAL_REWARD, "both batches use the same closed-round cap");
        require(_indirectReward(2, GROUP_ID) == 0, "the owner has no remainder at the indirect layer");

        _atPhase(5);
        _setProposalReward(address(token), 3, ACTION_ID, PROPOSAL_REWARD);
        scores = new uint256[](4);
        scores[2] = 100;
        scores[3] = 100;
        _submitScores(scores);
        uint256 upstreamReward = PROPOSAL_REWARD * 2 / 25;
        require(_indirectReward(3, VERIFIER_ID) == upstreamReward, "new own amount applies in the next round");
        require(_indirectReward(3, GROUP_ID) == PROPOSAL_REWARD - upstreamReward, "new shortfall accrues to owner");
        require(_indirectReward(2, VERIFIER_ID) == PROPOSAL_REWARD, "completed round stays fixed");
        require(
            executor.totalGeneratedActionRewardByProviderIdByLayer(address(token), 3, VERIFIER_ID, 0) == 0,
            "direct totals exclude the indirect share"
        );
        require(
            executor.totalGeneratedActionRewardByProviderIdByLayer(address(token), 3, VERIFIER_ID, 1) == upstreamReward,
            "the round total includes the indirect share at its layer"
        );
        (uint256[] memory groupIds, uint256 total) =
            executor.groupIdsWithProviderRewardByProviderId(address(token), 3, VERIFIER_ID, 0, 1, false);
        require(total == 1 && groupIds[0] == GROUP_ID, "indirect-only Provider is indexed");
    }

    function testRewardStatsStayConsistentAcrossProviderBatches() external {
        uint256 untracedAction = ACTION_ID + 1;
        uint256 untracedReward = PROPOSAL_REWARD / 2;
        _createActionWith(untracedAction, _targetDataWithTraceDepth(0));
        vote.setVotesNumByProposalId(address(token), CREATION_PHASE, untracedAction, 1000e18);
        _fundVerifierStakeFor(VERIFIER);
        vm.prank(VERIFIER);
        executor.submitVerifierApplication(address(token), untracedAction, VERIFIER_ID, "Verifier");
        _castVotesForActionAt(untracedAction, MEMBER1_ID, VERIFIER_ID, 100e18, CREATION_PHASE);
        _prepareRound();
        _fundAndRejoinProvider(PROVIDER_QUOTA);
        _activateGroupOn(address(token), untracedAction, GROUP_ID);
        _fundJoinTokenFor(MEMBER1, 1e18);
        _joinOn(address(token), untracedAction, GROUP_ID, MEMBER1_ID, 1e18);

        _atPhase(4);
        _setProposalReward(address(token), CREATION_PHASE, untracedAction, untracedReward);
        _setProposalReward(address(token), CREATION_PHASE, ACTION_ID, PROPOSAL_REWARD);
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), untracedAction, VERIFIER_ID, GROUP_ID, 0, _ids(100));
        uint256[] memory scores = new uint256[](3);
        scores[0] = 100;
        scores[1] = 100;
        _submitScores(scores);
        _atPhase(5);

        _assertUntracedActionRewards(untracedAction, untracedReward);
        _assertRewardStats(untracedReward);
        vm.expectEmit(true, true, true, true, address(executor));
        emit IGroupActionExecutorEvents.GroupActionRewardStatsPrepared({
            tokenAddress: address(token),
            groupId: GROUP_ID,
            round: CREATION_PHASE,
            providerId: PROVIDER_ID,
            processedActionCount: 1,
            totalActionCount: 2
        });
        _assertPrepareProgress(PROVIDER_ID, 1, 1);
        _assertPrepareProgress(GROUP_ID, 0, 0);
        _assertRewardStats(untracedReward);
        _assertPrepareProgress(GROUP_ID, 1, 1);
        _assertRewardStats(untracedReward);
        _assertPrepareProgress(GROUP_ID, type(uint256).max, 2);
        _assertRewardStats(untracedReward);
        _assertPrepareProgress(PROVIDER_ID, 1, 2);
        _assertPrepareProgress(PROVIDER_ID, 1, 2);
        _assertRewardStats(untracedReward);
    }

    function _assertUntracedActionRewards(uint256 actionId, uint256 expected) private view {
        (uint256 depth, uint256[] memory rewards) = executor.providerGeneratedActionRewardsByGroupId(
            address(token), CREATION_PHASE, actionId, GROUP_ID, GROUP_ID
        );
        require(depth == 0 && rewards.length == MAX_PROVIDER_LAYERS, "array includes untraced layers");
        for (uint256 layer; layer < rewards.length; ++layer) {
            uint256 amount = executor.providerGeneratedActionRewardByGroupIdByLayer(
                address(token), CREATION_PHASE, actionId, GROUP_ID, GROUP_ID, layer
            );
            require(rewards[layer] == expected && amount == expected, "untraced layer belongs to the owner");
        }
        uint256 lastLayer = MAX_PROVIDER_LAYERS - 1;
        uint256[] memory selected = executor.providerGeneratedActionRewardsByGroupIdByLayers(
            address(token), CREATION_PHASE, actionId, GROUP_ID, GROUP_ID, _selectedLayers()
        );
        require(
            selected.length == 4 && selected[0] == rewards[lastLayer] && selected[1] == rewards[0]
                && selected[2] == 0 && selected[3] == rewards[lastLayer],
            "selected action rewards follow requested positions"
        );
        (uint256[] memory providerIds, uint256 count) = executor.providerIdsWithPositiveScoreByActionIdByGroupId(
            address(token), CREATION_PHASE, actionId, GROUP_ID, 0, 1, false
        );
        require(count == 1 && providerIds[0] == GROUP_ID, "owner is indexed for fallback layers");
    }

    function _assertRewardStats(uint256 untracedReward) private view {
        uint256 groupReward = PROPOSAL_REWARD + untracedReward;
        require(executor.totalGeneratedActionRewardByGroupId(address(token), CREATION_PHASE, GROUP_ID) == groupReward);
        _assertProviderRewardStats(GROUP_ID, PROPOSAL_REWARD * 2 / 5 + untracedReward, groupReward);
        _assertProviderRewardStats(PROVIDER_ID, PROPOSAL_REWARD * 3 / 5, 0);
    }

    function _assertProviderRewardStats(uint256 providerId, uint256 direct, uint256 upstream) private view {
        uint256[] memory rewards = executor.totalProviderGeneratedActionRewardsByGroupId(
            address(token), CREATION_PHASE, GROUP_ID, providerId
        );
        require(rewards.length == MAX_PROVIDER_LAYERS, "one total per protocol layer");
        for (uint256 layer; layer < rewards.length; ++layer) {
            uint256 amount = executor.totalProviderGeneratedActionRewardByGroupIdByLayer(
                address(token), CREATION_PHASE, GROUP_ID, providerId, layer
            );
            require(rewards[layer] == (layer == 0 ? direct : upstream) && amount == rewards[layer], "exact layer total");
        }
        uint256[] memory selected = executor.totalProviderGeneratedActionRewardsByGroupIdByLayers(
            address(token), CREATION_PHASE, GROUP_ID, providerId, _selectedLayers()
        );
        require(
            selected.length == 4 && selected[0] == upstream && selected[1] == direct
                && selected[2] == 0 && selected[3] == upstream,
            "selected round totals follow requested positions"
        );
    }

    function _selectedLayers() private pure returns (uint256[] memory layers) {
        layers = new uint256[](4);
        layers[0] = MAX_PROVIDER_LAYERS - 1;
        layers[1] = 0;
        layers[2] = MAX_PROVIDER_LAYERS;
        layers[3] = layers[0];
    }

    function _assertPrepareProgress(uint256 providerId, uint256 limit, uint256 expected) private {
        vm.prank(MEMBER2);
        (uint256 processed, uint256 total) = executor.prepareGeneratedGroupActionRewardStats(
            address(token), CREATION_PHASE, GROUP_ID, providerId, limit
        );
        require(processed == expected && total == 2, "each Provider advances on the same group action list");
    }

    function testIndirectProviderStopsAtGroupOwnerAfterReciprocalFunding() external {
        _openJoinPhase();
        _fundJoinTokenFor(GROUP_OWNER, 1e18);
        _fundJoinTokenFor(PROVIDER, 2e18);
        _fundJoinTokenFor(MEMBER1, 2e18);
        _fundJoinTokenFor(MEMBER2, 1e18);
        _join(GROUP_ID, 1e18, 0);
        _join(PROVIDER_ID, 1e18, 0);
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 1e18);
        _join(MEMBER1_ID, 1e18, PROVIDER_ID);
        // Self-fund after the sponsored first join, so a zero cap cannot mask the "no cycle" result.
        _join(MEMBER1_ID, 1e18, 0);
        _grantQuota(MEMBER1_ID, PROVIDER_ID, 1e18);
        _join(PROVIDER_ID, 1e18, MEMBER1_ID);
        _join(MEMBER2_ID, 1e18, 0);
        _assertAttribution(GROUP_ID, PROVIDER_ID, GROUP_ID, executor.currentJoinRound());
        _assertAttribution(GROUP_ID, MEMBER1_ID, PROVIDER_ID, executor.currentJoinRound());

        _atPhase(4);
        _setProposalReward(address(token), 2, ACTION_ID, PROPOSAL_REWARD);
        uint256[] memory scores = new uint256[](4);
        for (uint256 i; i < scores.length; ++i) scores[i] = 100;
        _submitScores(scores);

        require(_indirectReward(2, MEMBER1_ID) == 0, "reciprocal funding does not create an edge back to the actor");
        require(_indirectReward(2, PROVIDER_ID) == 0, "provider remains in the first layer only");
        require(_indirectReward(2, VERIFIER_ID) == 0, "the group owner terminates the chain");
        require(_indirectReward(2, GROUP_ID) == PROPOSAL_REWARD, "all missing shares are grouped for distribution");

        (uint256 directScore,) =
            executor.providerScoreAtLayer(address(token), 2, ACTION_ID, GROUP_ID, PROVIDER_ID, 0);
        require(directScore > 0, "the paying provider still earns at the direct layer");
    }

    function testProviderGetsOneSourceWhenDirectScorePrecedesIndirectScore() external {
        _openJoinPhase();
        _fundJoinTokenFor(PROVIDER, 2e18);
        _fundJoinTokenFor(VERIFIER, 2e18);
        _join(VERIFIER_ID, 1e18, 0);
        _grantQuota(VERIFIER_ID, PROVIDER_ID, 1e18);
        _join(PROVIDER_ID, 1e18, VERIFIER_ID);
        _join(PROVIDER_ID, 1e18, 0);
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 1e18);
        _join(MEMBER1_ID, 1e18, PROVIDER_ID);

        _atPhase(4);
        _setProposalReward(address(token), 2, ACTION_ID, PROPOSAL_REWARD);
        _submitScores(_pair(0, 50));
        require(_indirectReward(2, VERIFIER_ID) == 0, "upstream layer has not been scored yet");
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 2, _ids(100));

        require(_indirectReward(2, VERIFIER_ID) == PROPOSAL_REWARD / 2, "the second hop is credited");
        (uint256[] memory actionIds, uint256 total) = executor.actionIdsWithProviderRewardByGroupIdByProviderId(
            address(token), 2, GROUP_ID, VERIFIER_ID, 0, 2, false
        );
        require(total == 1 && actionIds.length == 1 && actionIds[0] == ACTION_ID, "tiers share one candidate");
    }

    function testProviderRoundTotalIncludesOwnAndOtherGroups() external {
        _openJoinPhase();
        _fundTokenFor(PROVIDER, ACTIVATION_STAKE);
        vm.prank(PROVIDER);
        executor.activateGroup(address(token), ACTION_ID, PROVIDER_ID, _defaultConfig());
        _fundJoinTokenFor(MEMBER1, 100e18);
        _fundJoinTokenFor(PROVIDER, 2 * PROVIDER_QUOTA);
        _join(PROVIDER_ID, PROVIDER_QUOTA, 0);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, PROVIDER_QUOTA);
        _joinAt(PROVIDER_ID, MEMBER1_ID, 100e18, 0);
        _join(MEMBER2_ID, PROVIDER_QUOTA, PROVIDER_ID);

        _atPhase(4);
        _setProposalReward(address(token), 2, ACTION_ID, PROPOSAL_REWARD);
        _submitScores(_pair(0, 100));
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, PROVIDER_ID, 0, _ids(100));

        uint256 ownGroupAttribution =
            executor.totalProviderGeneratedActionRewardByGroupIdByLayer(address(token), 2, PROVIDER_ID, PROVIDER_ID, 0);
        uint256 otherGroupAttribution =
            executor.totalProviderGeneratedActionRewardByGroupIdByLayer(address(token), 2, GROUP_ID, PROVIDER_ID, 0);
        require(ownGroupAttribution == PROPOSAL_REWARD * 2 / 5, "own group attribution");
        require(otherGroupAttribution == PROPOSAL_REWARD * 3 / 5, "external provider attribution");
        require(
            executor.totalGeneratedActionRewardByProviderIdByLayer(address(token), 2, PROVIDER_ID, 0)
                == ownGroupAttribution + otherGroupAttribution,
            "round total counts both groups once"
        );
    }

    function testProviderGroupAndActionIndexesAreRegisteredOnceAcrossPositiveBatches() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 2 * PROVIDER_QUOTA);
        _grantQuota(PROVIDER_ID, MEMBER1_ID, PROVIDER_QUOTA);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, PROVIDER_QUOTA);
        _join(MEMBER1_ID, 10e18, PROVIDER_ID);
        _join(MEMBER2_ID, 15e18, PROVIDER_ID);
        _fundAndRejoinProvider(15e18);
        _atPhase(4);
        _setProposalReward(address(token), 2, ACTION_ID, PROPOSAL_REWARD);

        (, uint256 count) = executor.groupIdsWithProviderRewardByProviderId(address(token), 2, PROVIDER_ID, 0, 0, false);
        require(count == 0, "members must first be verified");
        _submitScores(_ids(100));
        (, count) = executor.groupIdsWithProviderRewardByProviderId(address(token), 2, PROVIDER_ID, 0, 0, false);
        require(count == 1, "first positive score adds group");
        (, count) = executor.actionIdsWithProviderRewardByGroupIdByProviderId(
            address(token), 2, GROUP_ID, PROVIDER_ID, 0, 0, false
        );
        require(count == 1, "first positive score adds action");
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 1, _pair(50, 0));

        (uint256[] memory groupIds, uint256 total) =
            executor.groupIdsWithProviderRewardByProviderId(address(token), 2, PROVIDER_ID, 0, 1, true);
        require(total == 1 && groupIds.length == 1 && groupIds[0] == GROUP_ID, "two scored members share one group");
        (uint256[] memory actionIds, uint256 actionTotal) = executor.actionIdsWithProviderRewardByGroupIdByProviderId(
            address(token), 2, GROUP_ID, PROVIDER_ID, 0, 1, false
        );
        require(actionTotal == 1 && actionIds.length == 1 && actionIds[0] == ACTION_ID, "one action index");
        (groupIds, total) = executor.groupIdsWithProviderRewardByProviderId(address(token), 2, PROVIDER_ID, 1, 1, false);
        require(total == 1 && groupIds.length == 0, "out-of-range group page preserves count");
        (actionIds, actionTotal) = executor.actionIdsWithProviderRewardByGroupIdByProviderId(
            address(token), 2, GROUP_ID, PROVIDER_ID, 1, 1, false
        );
        require(actionTotal == 1 && actionIds.length == 0, "out-of-range action page preserves count");
    }

    function testScoreQueriesExposeDiscountedScoreAndRemainderAfterVerification() external {
        _prepareRound();
        _fundJoinTokenFor(MEMBER2, 25e18);
        _join(MEMBER2_ID, 25e18, 0);
        _fundAndRejoinProvider(100e18);
        _atPhase(4);
        _setProposalReward(address(token), 2, ACTION_ID, PROPOSAL_REWARD);
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 0, _ids(100));
        _assertProviderScores(0, 0, 0);
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 1, _pair(20, 0));
        _assertProviderScores(2000e18, 2000e18, 13500e18);
        (uint256 ownerScore, uint256 groupScore) =
            executor.providerScoreAtLayer(address(token), 2, ACTION_ID, GROUP_ID, GROUP_ID, 0);
        require(ownerScore == 11500e18 && groupScore == 13500e18, "owner score includes the discount remainder");
    }

    function testFirstSuccessfulJoinKeepsItsProviderAfterExit() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, PROVIDER_QUOTA);
        _grantQuota(PROVIDER_ID, MEMBER1_ID, PROVIDER_QUOTA);
        (uint256 providerId, uint256 joinedRound) = executor.providerAttribution(GROUP_ID, MEMBER1_ID);
        require(providerId == 0 && joinedRound == 0, "quota is not attribution");

        uint256 firstRound = executor.currentJoinRound();
        _join(MEMBER1_ID, 100e18, PROVIDER_ID);
        _exit(MEMBER1_ID);
        _atPhase(firstRound + 2); // next join round: a later join must not rewrite the first attribution
        uint256 nextRound = executor.currentJoinRound();
        vote.setVotesNum(address(token), nextRound, 1000e18);
        vote.setVotesNumByProposalId(address(token), nextRound, ACTION_ID, 1000e18);
        _fundJoinTokenFor(MEMBER1, 100e18);
        _join(MEMBER1_ID, 100e18, 0);
        _assertAttribution(GROUP_ID, MEMBER1_ID, PROVIDER_ID, firstRound);
    }

    function testOwnerQuotaFirstJoinSetsAttributionAfterRevertedSelfFundedJoin() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);
        joinToken.setTransferFeeBps(1000);
        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.InexactJoinTokenTransfer.selector, 100e18, 90e18));
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 100e18, 0, new string[](0));
        _assertAttribution(GROUP_ID, MEMBER1_ID, 0, 0);

        joinToken.setTransferFeeBps(0);
        _fundJoinTokenFor(GROUP_OWNER, PROVIDER_QUOTA);
        _grantQuota(GROUP_OWNER_ID, MEMBER1_ID, PROVIDER_QUOTA);
        _join(MEMBER1_ID, 100e18, GROUP_OWNER_ID);
        _assertAttribution(GROUP_ID, MEMBER1_ID, GROUP_ID, executor.currentJoinRound());
        _join(MEMBER1_ID, 2e18, 0);
        _assertAttribution(GROUP_ID, MEMBER1_ID, GROUP_ID, executor.currentJoinRound());
    }

    function testFirstAttributionSurvivesDifferentActionAndCommunityForSameGroup() external {
        uint256 otherActionId = ACTION_ID + 1;
        MockGroupActionToken otherToken = new MockGroupActionToken();
        vote.setVotesNum(address(otherToken), 2, 1000e18);
        vote.setVotesNumByProposalId(address(otherToken), 2, otherActionId, 1000e18);
        _createActionOn(address(otherToken), otherActionId, _targetData());

        _openJoinPhase();
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        otherToken.mint(GROUP_OWNER, 2 * ACTIVATION_STAKE);
        vm.prank(GROUP_OWNER);
        otherToken.approve(address(executor), type(uint256).max);
        _activateGroupOn(address(otherToken), otherActionId, GROUP_ID);
        _activateGroupOn(address(otherToken), otherActionId, GROUP_B_ID);

        // The group owner's funding restriction is scoped to its NFT, not its wallet.
        _fundJoinTokenFor(GROUP_OWNER, PROVIDER_QUOTA + 2e18);
        _join(GROUP_ID, 1e18, 0);
        _joinSelfFunded(ACTION_ID, GROUP_B_ID, 1e18);
        _assertAttribution(GROUP_ID, GROUP_ID, GROUP_ID, executor.currentJoinRound());
        _assertAttribution(GROUP_ID, GROUP_B_ID, GROUP_ID, executor.currentJoinRound());
        vm.prank(GROUP_OWNER);
        executor.addProviderQuota(
            address(token), ACTION_ID, GROUP_ID, GROUP_B_ID, _ids(MEMBER1_ID), _ids(PROVIDER_QUOTA)
        );
        uint256 firstRound = executor.currentJoinRound();
        _join(MEMBER1_ID, 100e18, GROUP_B_ID);
        _quotaRemoveFromSameWallet();
        _assertAttribution(GROUP_ID, MEMBER1_ID, GROUP_B_ID, firstRound);

        uint256 nextRound = firstRound + 1;
        _atPhase(nextRound + 1);
        vote.setVotesNum(address(otherToken), nextRound, 1000e18);
        vote.setVotesNumByProposalId(address(otherToken), nextRound, otherActionId, 1000e18);
        _fundJoinTokenFor(MEMBER1, 2e18);
        _joinOn(address(otherToken), otherActionId, GROUP_ID, MEMBER1_ID, 1e18);
        _assertAttribution(GROUP_ID, MEMBER1_ID, GROUP_B_ID, firstRound);

        _exitOn(address(otherToken), otherActionId, MEMBER1_ID);
        _joinOn(address(otherToken), otherActionId, GROUP_B_ID, MEMBER1_ID, 1e18);
        _assertAttribution(GROUP_B_ID, MEMBER1_ID, GROUP_B_ID, nextRound);
        memberNFT.setOwner(MEMBER1_ID, MEMBER2);
        _assertAttribution(GROUP_ID, MEMBER1_ID, GROUP_B_ID, firstRound);
    }

    function _fundAndRejoinProvider(uint256 amount) private {
        _fundJoinTokenFor(PROVIDER, amount);
        _join(PROVIDER_ID, amount, 0);
    }

    function _pair(uint256 first, uint256 second) private pure returns (uint256[] memory scores) {
        scores = new uint256[](2);
        scores[0] = first;
        scores[1] = second;
    }

    function _quotaRemoveFromSameWallet() private {
        vm.prank(GROUP_OWNER);
        executor.removeProviderQuota(address(token), ACTION_ID, GROUP_ID, GROUP_B_ID, _ids(MEMBER1_ID));
    }

    function _indirectReward(uint256 round, uint256 providerId) private view returns (uint256) {
        return executor.providerGeneratedActionRewardByGroupIdByLayer(address(token), round, ACTION_ID, GROUP_ID, providerId, 1);
    }

    function _assertAttribution(uint256 groupId, uint256 memberId, uint256 expectedProvider, uint256 expectedRound)
        private
        view
    {
        (uint256 providerId, uint256 joinedRound) = executor.providerAttribution(groupId, memberId);
        require(providerId == expectedProvider && joinedRound == expectedRound, "first join attribution");
    }

    function _assertProviderScores(uint256 provider, uint256 externalTotal, uint256 groupTotal) private view {
        (uint256 score, uint256 groupScore) =
            executor.providerScoreAtLayer(address(token), 2, ACTION_ID, GROUP_ID, PROVIDER_ID, 0);
        require(score == provider && groupScore == groupTotal, "individual score and group final score");
        (score, groupScore) = executor.providerScoreAtLayer(address(token), 2, ACTION_ID, GROUP_ID, GROUP_ID, 0);
        require(score == groupTotal - externalTotal && groupScore == groupTotal, "owner score and group final score");
    }
}
