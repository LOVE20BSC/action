// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {ExecutorCoreIntegrationFixture} from "../integration/ExecutorCoreIntegration.t.sol";
import {GroupActionExecutor} from "../../src/GroupActionExecutor.sol";
import {GroupServiceExecutor} from "../../src/GroupServiceExecutor.sol";
import {MAX_PROVIDER_LAYERS} from "../../src/ProviderIncentives.sol";
import {GroupActionCreationParams, IGroupActionExecutor, IGroupActionExecutorEvents} from "../../src/interfaces/IGroupActionExecutor.sol";
import {GroupServiceCreationParams} from "../../src/interfaces/IGroupServiceExecutor.sol";
import {IActionExecutorErrors} from "../../src/interfaces/IActionExecutor.sol";
import {IMemberRewardExecutor, MemberRewardStatus} from "../../src/interfaces/IMemberRewardExecutor.sol";
import {DistributorMode} from "@core/interfaces/ILaunch.sol";
import {LOVE20Token} from "@core/LOVE20Token.sol";
import {ExecutorMode, ProposalBody} from "@core/interfaces/ISubmit.sol";

contract GroupServiceClaimGasTest is ExecutorCoreIntegrationFixture {
    uint256 private constant MEMBER_ID = 1;
    uint256 private constant PROVIDER_ID = 2;
    uint256 private constant COMPARISON_ACTION_COUNT = 10;
    // Core's Submit caps one round at 200 proposals (Submit.SUBMIT_ROUND_LIMIT). Use
    // that protocol ceiling as the stress size so the fixture stays submittable.
    uint256 private constant SUBMIT_ROUND_LIMIT = 200;
    uint256 private constant SINGLE_ACTION_CLAIM_BUDGET = 500_000;
    // At the 200-action protocol ceiling the full-round owner claim costs ~8.47M gas, while the
    // member entry point costs ~2.86M. Keep the local budget between the two so the direct claim
    // still exhausts it and preparation remains testable.
    uint256 private constant FULL_ROUND_CLAIM_BUDGET = 5_000_000;
    uint256 private constant PREPARED_CLAIM_BUDGET = 2_000_000;
    uint256 private constant PREPARATION_BATCH_BUDGET = 6_000_000;
    uint256 private constant SMALL_PREPARATION_BUDGET = 500_000;
    uint256 private constant PREPARATION_BATCH_SIZE = 128;
    uint256 private constant FULL_ROUND_BATCH_MEASUREMENT_BUDGET = 25_000_000;
    uint160 private constant FIRST_PARTNER = 0x2000;

    GroupActionExecutor private group;
    GroupServiceExecutor private service;
    LOVE20Token private sourceToken;

    event log_named_uint(
        string name,
        uint256 value
    );

    function setUp() public {
        // A one-vote submit threshold and zero reward threshold let all 200 actions earn a share.
        _setUpProtocol(1, 0);
        group = _newGroupActionExecutor();
        service = new GroupServiceExecutor(address(group));
        vm.prank(address(mint));
        launch.addLaunchCount(address(token), MEMBER_ID, 1);
        vm.prank(member1);
        sourceToken = LOVE20Token(
            launch.launchToken("GASC", address(token), MEMBER_ID, member1, DistributorMode.NoCallback, "")
        );
        vm.prank(distributor);
        token.transfer(member1, 10_000);
        vm.startPrank(member1);
        sourceToken.approve(address(stake), type(uint256).max);
        sourceToken.approve(address(group), type(uint256).max);
        sourceToken.approve(address(groupJoin), type(uint256).max);
        token.approve(address(groupManager), type(uint256).max);
        sourceToken.approve(address(groupManager), type(uint256).max);
        token.approve(address(stake), type(uint256).max);
        stake.stakeLiquidity(address(sourceToken), 5_000, 5_000, 1, MEMBER_ID, type(uint256).max);
        vm.stopPrank();
    }

    function testOwnerClaimIgnoresFourHundredPastParticipations() external {
        vm.pauseGasMetering();
        uint256[] memory proposers = _createProposers(SUBMIT_ROUND_LIMIT);
        uint256[] memory firstActions = _createAndVoteOnActions(proposers, SUBMIT_ROUND_LIMIT, false, 0);
        _advancePhase();
        _joinActions(firstActions, MEMBER_ID, member1);
        uint256[] memory secondActions = _createAndVoteOnActions(proposers, SUBMIT_ROUND_LIMIT, false, 0);
        _advancePhase();
        _joinActions(secondActions, MEMBER_ID, member1);

        uint256[] memory sourceActionIds = _createAndVoteOnActions(proposers, 1, true, 0);
        uint256 round = phase.currentPhase();
        uint256[] memory serviceActionIds = _createServiceActions(1, new uint256[](0));
        _finishServiceRound(sourceActionIds, new uint256[](0), false);
        (, uint256 participationCount) = groupJoin.actionIdsByGroupId(address(sourceToken), round, MEMBER_ID, 0, 0, false);
        require(participationCount == 2 * SUBMIT_ROUND_LIMIT + 1, "historical positions carry forward");
        vm.resumeGasMetering();

        _assertClaim(round, serviceActionIds[0], SINGLE_ACTION_CLAIM_BUDGET, 0);
    }

    function testOwnerClaimWithTwoHundredRewardedActionsAndFullPartnerLists() external {
        vm.pauseGasMetering();
        uint256[] memory proposers = _createProposers(SUBMIT_ROUND_LIMIT);
        uint256[] memory sourceActionIds = _createAndVoteOnActions(proposers, SUBMIT_ROUND_LIMIT, true, 0);
        uint256 round = phase.currentPhase();
        uint256[] memory serviceActionIds = _createServiceActions(1, new uint256[](0));
        _finishServiceRound(sourceActionIds, proposers, false);
        vm.resumeGasMetering();

        uint256 serviceActionId = serviceActionIds[0];
        uint256 perPartner = _partnerReward(round, 1);
        uint256 distributed = perPartner * _partnerCount();
        _assertClaim(round, serviceActionId, FULL_ROUND_CLAIM_BUDGET, distributed);
        _assertPartnerBalances(0);
    }

    function testBatchClaimWithTwoServicesSharingOwnerWeight() external {
        vm.pauseGasMetering();
        uint256[] memory proposers = _createProposers(SUBMIT_ROUND_LIMIT);
        uint256[] memory sourceActionIds = _createAndVoteOnActions(proposers, SUBMIT_ROUND_LIMIT, true, 0);
        uint256 round = phase.currentPhase();
        uint256[] memory serviceActionIds = _createServiceActions(2, new uint256[](0));
        _finishServiceRound(sourceActionIds, proposers, false);
        vm.resumeGasMetering();

        _assertBatchClaim(round, serviceActionIds, FULL_ROUND_BATCH_MEASUREMENT_BUDGET);
        _assertPartnerBalances(0);
    }

    function testPartialProviderClaimsCanPrepareAndReuseSourceStatsAcrossServices() external {
        uint256[] memory proposers = _createProposers(3);

        uint256[] memory sourceActionIds =
            _createAndVoteOnActions(proposers, proposers.length, true, MAX_PROVIDER_LAYERS);
        uint256 round = phase.currentPhase();
        uint256[] memory ratios = new uint256[](1);
        ratios[0] = 0.2e18;
        uint256[] memory serviceActionIds = _createServiceActions(2, ratios);
        _finishServiceRound(sourceActionIds, new uint256[](0), true);

        _claimAroundPreparedPrefix(round, serviceActionIds[0], sourceActionIds);

        (uint256 expected,,) = service.providerReward(address(token), round, serviceActionIds[1], PROVIDER_ID);
        require(expected != 0, "the second service has its own payable Provider reward");
        vm.prank(member2);
        require(service.mintProviderReward(address(token), round, serviceActionIds[1], PROVIDER_ID) == expected);
        (uint256 processed, uint256 total) = group.prepareGeneratedGroupActionRewardStats(
            address(sourceToken), round, MEMBER_ID, PROVIDER_ID, 0
        );
        require(processed == 2 && total == 3, "the second service does not need to prepare the source again");
    }

    function _claimAroundPreparedPrefix(uint256 round, uint256 serviceActionId, uint256[] memory sourceActionIds)
        private
    {
        (uint256 beforeClaims,,) = service.providerReward(address(token), round, serviceActionId, PROVIDER_ID);
        uint256 earlyClaims;
        for (uint256 i; i < sourceActionIds.length; i += 2) {
            vm.prank(member2);
            earlyClaims += service.mintProviderRewardBySourceActionIdByGroupId(
                address(token), round, serviceActionId, sourceActionIds[i], MEMBER_ID, PROVIDER_ID
            );
        }
        (uint256 pending, uint256 paid,) = service.providerReward(address(token), round, serviceActionId, PROVIDER_ID);
        require(earlyClaims == paid && pending != 0 && pending + paid == beforeClaims, "only B is unpaid");

        (uint256 processed, uint256 total) = group.prepareGeneratedGroupActionRewardStats(
            address(sourceToken), round, MEMBER_ID, PROVIDER_ID, 2
        );
        require(processed == 2 && total == 3, "prepare visits A and B even after A and C were paid");

        vm.prank(member2);
        require(service.mintProviderReward(address(token), round, serviceActionId, PROVIDER_ID) == pending);
        (uint256 stillPending, uint256 totalPaid, MemberRewardStatus status) =
            service.providerReward(address(token), round, serviceActionId, PROVIDER_ID);
        require(stillPending == 0 && totalPaid == beforeClaims && status == MemberRewardStatus.Settled);
    }

    function testOwnerCanPrepareRewardStatsWhenDirectClaimExceedsGasBudget() external {
        vm.pauseGasMetering();
        uint256[] memory proposers = _createProposers(SUBMIT_ROUND_LIMIT);
        uint256[] memory sourceActionIds = _createAndVoteOnActions(proposers, SUBMIT_ROUND_LIMIT, true, MAX_PROVIDER_LAYERS);
        uint256 round = phase.currentPhase();
        (uint256 singleLayerServiceId, uint256 allLayersServiceId) = _createLayerComparisonServices();
        _finishServiceRound(sourceActionIds, proposers, true);
        vm.resumeGasMetering();

        _assertDirectClaimExceedsGasBudget(round, allLayersServiceId);
        uint256 oneLayerGas = _measureOwnerClaim(round, singleLayerServiceId, "one-layer direct gas at 200 actions");
        uint256 allLayersGas = _measureOwnerClaim(round, allLayersServiceId, "all-layer direct gas at 200 actions");
        require(oneLayerGas < allLayersGas, "reading one layer uses less gas before preparation");

        _prepareSourceRewardStats(round, allLayersServiceId, _expectedOwnerClaim(round, allLayersServiceId));
        require(
            _measureOwnerClaim(round, singleLayerServiceId, "one-layer prepared gas at 200 actions") < oneLayerGas,
            "preparation reduces the one-layer claim cost"
        );
        require(
            _measureOwnerClaim(round, allLayersServiceId, "all-layer prepared gas at 200 actions") < PREPARED_CLAIM_BUDGET,
            "preparation keeps the all-layer claim within budget"
        );
    }

    function testOwnerClaimGasForOneAndAllProviderLayersAcrossTenActions() external {
        vm.pauseGasMetering();
        uint256[] memory proposers = _createProposers(COMPARISON_ACTION_COUNT);
        uint256[] memory sourceActionIds = _createAndVoteOnActions(proposers, proposers.length, true, MAX_PROVIDER_LAYERS);
        uint256 round = phase.currentPhase();
        (uint256 singleLayerServiceId, uint256 allLayersServiceId) = _createLayerComparisonServices();
        _finishServiceRound(sourceActionIds, new uint256[](0), true);
        vm.resumeGasMetering();

        uint256 oneLayerGas = _measureOwnerClaim(round, singleLayerServiceId, "one-layer direct gas at 10 actions");
        uint256 allLayersGas = _measureOwnerClaim(round, allLayersServiceId, "all-layer direct gas at 10 actions");
        require(oneLayerGas < allLayersGas, "reading one layer uses less gas before preparation");
        (uint256 processed, uint256 total) = group.prepareGeneratedGroupActionRewardStats(
            address(sourceToken), round, MEMBER_ID, MEMBER_ID, COMPARISON_ACTION_COUNT
        );
        require(processed == total && total == COMPARISON_ACTION_COUNT);
        require(
            _measureOwnerClaim(round, singleLayerServiceId, "one-layer prepared gas at 10 actions") < oneLayerGas
        );
        require(
            _measureOwnerClaim(round, allLayersServiceId, "all-layer prepared gas at 10 actions") < allLayersGas
        );
    }

    function _createLayerComparisonServices() private returns (uint256 singleLayerServiceId, uint256 allLayersServiceId) {
        uint256[] memory singleLayer = new uint256[](1);
        singleLayer[0] = 0.1e18;
        singleLayerServiceId = _createServiceAction(MEMBER_ID, singleLayer);
        uint256[] memory allLayers = new uint256[](MAX_PROVIDER_LAYERS);
        for (uint256 layer; layer < allLayers.length; ++layer) allLayers[layer] = singleLayer[0];
        allLayersServiceId = _createServiceAction(PROVIDER_ID, allLayers);
    }

    function _assertDirectClaimExceedsGasBudget(uint256 round, uint256 serviceActionId) private {
        bytes memory callData = abi.encodeCall(
            GroupServiceExecutor.mintGroupOwnerReward, (address(token), round, serviceActionId, MEMBER_ID)
        );
        _coolClaimContracts();
        vm.prank(member1);
        (bool success, bytes memory result) = address(service).call{gas: FULL_ROUND_CLAIM_BUDGET}(callData);
        require(!success && result.length == 0, "the direct call exhausts its gas budget");
    }

    function _expectedOwnerClaim(uint256 round, uint256 serviceActionId) private view returns (uint256 pending) {
        uint256 minted;
        MemberRewardStatus status;
        (pending, minted, status) = service.groupOwnerReward(address(token), round, serviceActionId, MEMBER_ID);
        require(pending != 0 && minted == 0 && status == MemberRewardStatus.Pending, "owner has an unpaid quote");
    }

    function _measureOwnerClaim(uint256 round, uint256 serviceActionId, string memory label)
        private returns (uint256 gasUsed)
    {
        uint256 expected = _expectedOwnerClaim(round, serviceActionId);
        uint256 snapshot = vm.snapshotState();
        uint256 balanceBefore = token.balanceOf(member1);
        _coolClaimContracts();
        vm.prank(member1);
        uint256 beforeGas = gasleft();
        uint256 paid = service.mintGroupOwnerReward(address(token), round, serviceActionId, MEMBER_ID);
        gasUsed = beforeGas - gasleft();
        require(paid == expected && token.balanceOf(member1) - balanceBefore == paid, "owner payment matches preview");
        require(vm.revertToStateAndDelete(snapshot), "restore the same unclaimed quote for the next measurement");
        emit log_named_uint(label, gasUsed);
    }

    function _prepareSourceRewardStats(uint256 round, uint256 serviceActionId, uint256 ownerQuote) private {
        _assertLargePreparationBatchExceedsSmallBudget(round);
        _assertPreparationProgress(round, 0);

        uint256 processed;
        uint256 maxGas;
        while (processed < SUBMIT_ROUND_LIMIT) {
            uint256 maxActions = processed == 0 ? 1 : PREPARATION_BATCH_SIZE;
            uint256 gasBudget = processed == 0 ? SMALL_PREPARATION_BUDGET : PREPARATION_BATCH_BUDGET;
            uint256 expectedProcessed = processed + maxActions;
            if (expectedProcessed >= SUBMIT_ROUND_LIMIT) {
                expectedProcessed = SUBMIT_ROUND_LIMIT;
                maxActions = type(uint256).max;
            }
            vm.expectEmit(true, true, true, true, address(group));
            emit IGroupActionExecutorEvents.GroupActionRewardStatsPrepared({
                tokenAddress: address(sourceToken),
                groupId: MEMBER_ID,
                round: round,
                providerId: MEMBER_ID,
                processedActionCount: expectedProcessed,
                totalActionCount: SUBMIT_ROUND_LIMIT
            });
            vm.cool(address(group));
            vm.prank(member2);
            uint256 beforeGas = gasleft();
            (uint256 next, uint256 total) = group.prepareGeneratedGroupActionRewardStats{gas: gasBudget}(
                address(sourceToken), round, MEMBER_ID, MEMBER_ID, maxActions
            );
            uint256 gasUsed = beforeGas - gasleft();
            if (gasUsed > maxGas) maxGas = gasUsed;
            require(total == SUBMIT_ROUND_LIMIT && next == expectedProcessed, "preparation advances by the requested batch");
            processed = next;
            if (processed == 1) {
                emit log_named_uint("single action preparation gas", gasUsed);
                _assertPreparationProgress(round, processed);
                require(_expectedOwnerClaim(round, serviceActionId) == ownerQuote, "partial preparation preserves the quote");
            }
        }
        emit log_named_uint("maximum preparation batch gas", maxGas);
        require(maxGas < PREPARATION_BATCH_BUDGET);
        (uint256 done, uint256 actionCount) =
            group.prepareGeneratedGroupActionRewardStats(address(sourceToken), round, MEMBER_ID, MEMBER_ID, 1);
        require(done == SUBMIT_ROUND_LIMIT && done == actionCount, "completed preparation can be retried");
        require(_expectedOwnerClaim(round, serviceActionId) == ownerQuote, "full preparation preserves the quote");
    }

    function _assertLargePreparationBatchExceedsSmallBudget(uint256 round) private {
        bytes memory callData = abi.encodeCall(
            IGroupActionExecutor.prepareGeneratedGroupActionRewardStats,
            (address(sourceToken), round, MEMBER_ID, MEMBER_ID, PREPARATION_BATCH_SIZE)
        );
        vm.cool(address(group));
        vm.prank(member2);
        (bool success, bytes memory result) = address(group).call{gas: SMALL_PREPARATION_BUDGET}(callData);
        require(!success && result.length == 0, "the large preparation batch exhausts its gas budget");
    }

    function _assertPreparationProgress(uint256 round, uint256 expectedProcessed) private {
        vm.recordLogs();
        (uint256 processed, uint256 total) =
            group.prepareGeneratedGroupActionRewardStats(address(sourceToken), round, MEMBER_ID, MEMBER_ID, 0);
        require(processed == expectedProcessed && total == SUBMIT_ROUND_LIMIT, "zero limit reads the current progress");
        require(vm.getRecordedLogs().length == 0, "reading progress does not emit an event");
    }

    function testOwnerClaimGasIgnoresOtherGroupsVerifiedActions() external {
        vm.pauseGasMetering();
        uint256[] memory proposers = _createProposers(SUBMIT_ROUND_LIMIT);
        uint256[] memory allActions = _createAndVoteOnActions(proposers, SUBMIT_ROUND_LIMIT, true, 1);
        uint256 round = phase.currentPhase();
        uint256[] memory ratios = new uint256[](1);
        ratios[0] = 0.5e18;
        uint256 serviceActionId = _createServiceActions(1, ratios)[0];
        uint256[] memory ownActions = new uint256[](1);
        ownActions[0] = allActions[0];
        uint256[] memory otherActions = new uint256[](allActions.length - 1);
        for (uint256 i; i < otherActions.length; ++i) {
            otherActions[i] = allActions[i + 1];
        }

        vm.prank(member1);
        sourceToken.transfer(member2, otherActions.length);
        vm.prank(member2);
        sourceToken.approve(address(group), type(uint256).max);
        vm.prank(member2);
        sourceToken.approve(address(groupJoin), type(uint256).max);
        _advancePhase();
        _joinActions(ownActions, MEMBER_ID, member1);
        _joinActions(otherActions, PROVIDER_ID, member2);
        _advancePhase();
        _verifyActions(ownActions, MEMBER_ID, false);
        _verifyActions(otherActions, PROVIDER_ID, false);
        _advancePhase();
        vm.resumeGasMetering();

        uint256 communityWeight = group.totalGeneratedActionReward(address(sourceToken), round);
        uint256 ownWeight = group.generatedActionRewardByGroupId(address(sourceToken), round, ownActions[0], MEMBER_ID);
        require(ownWeight != 0 && communityWeight == ownWeight * SUBMIT_ROUND_LIMIT, "all actions earned rewards");
        uint256 totalGroupReward = group.totalGeneratedActionRewardByGroupId(address(sourceToken), round, MEMBER_ID);
        require(totalGroupReward == ownWeight, "own list");
        uint256 ownerBudget = mint.proposalReward(address(token), round) / (2 * SUBMIT_ROUND_LIMIT);
        _coolClaimContracts();
        vm.prank(member1);
        uint256 beforeGas = gasleft();
        uint256 paid = service.mintGroupOwnerReward{gas: SINGLE_ACTION_CLAIM_BUDGET}(
            address(token), round, serviceActionId, MEMBER_ID
        );
        emit log_named_uint("single group claim gas", beforeGas - gasleft());
        require(paid == ownerBudget && paid != 0, "owner paid for one verified action");
    }

    function _createProposers(uint256 count) private returns (uint256[] memory proposerIds) {
        proposerIds = new uint256[](count);
        vm.startPrank(member1);
        for (uint256 i; i < proposerIds.length; ++i) {
            (uint256 proposerId,) = memberNFT.mint(string.concat("proposer", vm.toString(i)));
            stake.stakeLiquidity(address(sourceToken), 1, 1, 1, proposerId, type(uint256).max);
            proposerIds[i] = proposerId;
        }
        vm.stopPrank();
    }

    function _createAndVoteOnActions(
        uint256[] memory proposers,
        uint256 count,
        bool electVerifier,
        uint256 traceDepth
    ) private returns (uint256[] memory actionIds) {
        bytes memory creationData = abi.encode(GroupActionCreationParams({
            joinTokenAddress: address(sourceToken),
            activationStakeAmount: 0,
            minJoinAmount: 1,
            maxJoinAmountRatio: 1e18,
            verifierStakeAmount: 0,
            verifierPunishmentRatio: 9e17,
            providerTraceDepth: traceDepth,
            verificationKeys: new string[](0),
            verificationDescriptions: new string[](0)
        }));

        bytes[] memory voteData = new bytes[](1);
        if (electVerifier) {
            voteData[0] = abi.encode(MEMBER_ID);
        }

        uint256[] memory proposalIds = new uint256[](1);
        uint256[] memory voteAmounts = new uint256[](1);
        voteAmounts[0] = 1;
        actionIds = new uint256[](count);
        uint256 round = phase.currentPhase();
        vm.startPrank(member1);
        for (uint256 i; i < count; ++i) {
            uint256 actionId = submit.submitNewProposal(
                address(sourceToken),
                proposers[i],
                ProposalBody({
                    title: "Chain group action",
                    details: "",
                    executor: address(group),
                    executorMode: ExecutorMode.Callback,
                    creationData: creationData
                }),
                "",
                round
            );
            if (electVerifier) group.joinVerifierCandidate(address(sourceToken), actionId, MEMBER_ID, "");
            actionIds[i] = actionId;
            proposalIds[0] = actionId;
            vote.vote(address(sourceToken), MEMBER_ID, proposalIds, voteAmounts, voteData, round);
        }
        vm.stopPrank();
    }

    function _joinActions(uint256[] memory actionIds, uint256 groupId, address groupOwner) private {
        string memory config = "Group";
        vm.startPrank(groupOwner);
        for (uint256 i; i < actionIds.length; ++i) {
            groupManager.activateGroup(address(sourceToken), actionIds[i], groupId, config);
            groupJoin.join(address(sourceToken), actionIds[i], groupId, groupId, 1, 0, new string[](0));
        }
        vm.stopPrank();
    }

    function _createServiceActions(uint256 count, uint256[] memory ratios)
        private returns (uint256[] memory serviceActionIds)
    {
        serviceActionIds = new uint256[](count);
        for (uint256 i; i < count; ++i) {
            serviceActionIds[i] = _createServiceAction(i + 1, ratios);
        }
    }

    function _createServiceAction(uint256 proposerId, uint256[] memory ratios) private returns (uint256 serviceActionId) {
        bytes memory serviceData = abi.encode(GroupServiceCreationParams(address(sourceToken), 0, 5e17, ratios));
        serviceActionId = _submitActionProposal(proposerId, "Group service", address(service), serviceData);
        _voteOne(proposerId, serviceActionId, 1, "");
    }

    function _finishServiceRound(
        uint256[] memory sourceActionIds,
        uint256[] memory partnerCandidates,
        bool withProvider
    ) private {
        _advancePhase();
        _joinActions(sourceActionIds, MEMBER_ID, member1);
        if (withProvider) _joinProviderActors(sourceActionIds);
        _advancePhase();
        if (partnerCandidates.length != 0) _setFullPartnerLists(sourceActionIds, partnerCandidates);
        _verifyActions(sourceActionIds, MEMBER_ID, withProvider);
        if (withProvider) {
            uint256 verifyRound = phase.currentPhase() - 2;
            vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, 1, 0));
            group.prepareGeneratedGroupActionRewardStats(address(sourceToken), verifyRound, MEMBER_ID, MEMBER_ID, 1);
        }
        _advancePhase();
    }

    function _verifyActions(uint256[] memory sourceActionIds, uint256 groupId, bool withProvider) private {
        uint256[] memory scores = new uint256[](withProvider ? MAX_PROVIDER_LAYERS + 2 : 1);
        scores[0] = 100;
        if (withProvider) scores[scores.length - 1] = 100;
        uint256 round = group.currentVerifyRound();
        vm.startPrank(member1);
        for (uint256 i; i < sourceActionIds.length; ++i) {
            group.submitOriginScores(address(sourceToken), sourceActionIds[i], MEMBER_ID, groupId, 0, scores, round);
        }
        vm.stopPrank();
    }

    function _joinProviderActors(uint256[] memory sourceActionIds) private {
        uint256[MAX_PROVIDER_LAYERS] memory providers;
        providers[0] = PROVIDER_ID;
        vm.prank(member1);
        sourceToken.transfer(member2, 2 * sourceActionIds.length);
        vm.startPrank(member2);
        (uint256 actorId,) = memberNFT.mint("ProviderActor");
        sourceToken.approve(address(group), type(uint256).max);
        sourceToken.approve(address(groupJoin), type(uint256).max);
        vm.stopPrank();
        vm.startPrank(member1);
        for (uint256 layer = 1; layer < MAX_PROVIDER_LAYERS; ++layer) {
            (providers[layer],) = memberNFT.mint(string.concat("UpstreamProvider", vm.toString(layer)));
        }
        vm.stopPrank();

        _joinFirstProviderChain(sourceActionIds[0], providers);
        uint256[] memory actorIds = new uint256[](1);
        actorIds[0] = actorId;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 1;
        vm.startPrank(member2);
        groupJoin.addProviderQuotas(address(sourceToken), MEMBER_ID, PROVIDER_ID, actorIds, amounts);
        groupJoin.join(address(sourceToken), sourceActionIds[0], MEMBER_ID, actorId, 1, PROVIDER_ID, new string[](0));
        vm.stopPrank();

        // The first action establishes the whole path. Later actions reuse it with self-funded participation.
        for (uint256 i = 1; i < sourceActionIds.length; ++i) {
            uint256 sourceActionId = sourceActionIds[i];
            for (uint256 layer = MAX_PROVIDER_LAYERS; layer != 0; --layer) {
                vm.prank(layer == 1 ? member2 : member1);
                groupJoin.join(address(sourceToken), sourceActionId, MEMBER_ID, providers[layer - 1], 1, 0, new string[](0));
            }
            vm.prank(member2);
            groupJoin.join(address(sourceToken), sourceActionId, MEMBER_ID, actorId, 1, 0, new string[](0));
        }
    }

    function _joinFirstProviderChain(uint256 sourceActionId, uint256[MAX_PROVIDER_LAYERS] memory providers) private {
        vm.prank(member1);
        groupJoin.join(address(sourceToken), sourceActionId, MEMBER_ID, providers[MAX_PROVIDER_LAYERS - 1], 1, 0, new string[](0));
        uint256[] memory memberIds = new uint256[](1);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 1;
        for (uint256 layer = MAX_PROVIDER_LAYERS - 1; layer != 0; --layer) {
            memberIds[0] = providers[layer - 1];
            vm.prank(member1);
            groupJoin.addProviderQuotas(address(sourceToken), MEMBER_ID, providers[layer], memberIds, amounts);
            vm.startPrank(layer == 1 ? member2 : member1);
            groupJoin.join(address(sourceToken), sourceActionId, MEMBER_ID, memberIds[0], 1, providers[layer], new string[](0));
            groupJoin.join(address(sourceToken), sourceActionId, MEMBER_ID, memberIds[0], 1, 0, new string[](0));
            vm.stopPrank();
        }
    }

    function _setFullPartnerLists(uint256[] memory sourceActionIds, uint256[] memory partnerCandidates) private {
        uint256 actionLimit = service.MAX_PARTNER_ACTIONS_PER_TOKEN_GROUP();
        uint256 partnerLimit = service.MAX_PARTNERS_PER_ACTION();
        uint256[] memory partners = new uint256[](partnerLimit);
        uint256[] memory ratios = new uint256[](partnerLimit);
        vm.startPrank(member1);
        for (uint256 i; i < actionLimit; ++i) {
            for (uint256 j; j < partnerLimit; ++j) {
                uint256 index = i * partnerLimit + j;
                uint256 partnerId = partnerCandidates[index];
                memberNFT.transferFrom(member1, address(FIRST_PARTNER + uint160(index)), partnerId);
                partners[j] = partnerId;
                ratios[j] = 1e18 / partnerLimit;
            }
            service.setPartners(address(sourceToken), sourceActionIds[i], MEMBER_ID, partners, ratios);
        }
        vm.stopPrank();
    }

    function _partnerCount() private view returns (uint256) {
        return service.MAX_PARTNER_ACTIONS_PER_TOKEN_GROUP() * service.MAX_PARTNERS_PER_ACTION();
    }

    function _partnerReward(uint256 round, uint256 serviceCount) private view returns (uint256 perPartner) {
        uint256 serviceReward = mint.proposalReward(address(token), round) / serviceCount;
        perPartner = serviceReward / 2 / SUBMIT_ROUND_LIMIT / service.MAX_PARTNERS_PER_ACTION();
        require(perPartner > 0, "every partner earns a positive amount");
    }

    function _assertPartnerBalances(uint256 amount) private view {
        uint256 count = _partnerCount();
        for (uint256 i; i < count; ++i) {
            require(token.balanceOf(address(FIRST_PARTNER + uint160(i))) == amount, "partner was paid");
        }
    }

    function _assertClaim(
        uint256 round,
        uint256 serviceActionId,
        uint256 gasBudget,
        uint256 expectedDistributed
    ) private {
        uint256 expected = 2 * (mint.proposalReward(address(token), round) / 2);
        require(expected > 0, "positive service reward");
        uint256 beforeBalance = token.balanceOf(member1);

        _coolClaimContracts();
        vm.prank(member1);
        uint256 beforeGas = gasleft();
        uint256 paid =
            service.mintMemberReward{gas: gasBudget}(address(token), round, serviceActionId, MEMBER_ID);
        uint256 gasUsed = beforeGas - gasleft();
        emit log_named_uint("claim gas", gasUsed);
        require(gasUsed < gasBudget, "claim exceeds the local gas budget");
        require(paid == expected - expectedDistributed, "owner and verifier receive their shares");
        require(token.balanceOf(member1) - beforeBalance == paid, "claim pays the owner's balance");
    }

    function _assertBatchClaim(uint256 round, uint256[] memory serviceActionIds, uint256 gasBudget) private {
        uint256[] memory rounds = new uint256[](serviceActionIds.length);
        for (uint256 i; i < rounds.length; ++i) {
            rounds[i] = round;
        }
        uint256 reservedPerService = _partnerReward(round, serviceActionIds.length) * _partnerCount();
        uint256 expectedPerService =
            2 * (mint.proposalReward(address(token), round) / serviceActionIds.length / 2) - reservedPerService;
        uint256 beforeBalance = token.balanceOf(member1);
        _coolClaimContracts();
        vm.prank(member1);
        uint256 beforeGas = gasleft();
        uint256[] memory paid =
            service.mintMemberRewards{gas: gasBudget}(address(token), rounds, serviceActionIds, MEMBER_ID);
        uint256 gasUsed = beforeGas - gasleft();
        emit log_named_uint("batch claim gas", gasUsed);
        require(gasUsed < gasBudget, "batch exceeds its measurement budget");
        for (uint256 i; i < paid.length; ++i) {
            require(paid[i] == expectedPerService, "both services paid once");
        }
        require(
            token.balanceOf(member1) - beforeBalance == paid.length * expectedPerService,
            "batch pays the owner's balance"
        );
    }

    function _coolClaimContracts() private {
        vm.cool(address(service));
        vm.cool(address(group));
        vm.cool(address(mint));
        vm.cool(address(vote));
        vm.cool(address(submit));
        vm.cool(address(launch));
        vm.cool(address(phase));
        vm.cool(address(memberNFT));
        vm.cool(address(token));
    }

    function _advancePhase() internal override {
        vm.roll(block.number + BLOCKS_PER_PHASE);
    }
}
