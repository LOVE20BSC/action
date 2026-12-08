// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {ExecutorCoreIntegrationFixture} from "../integration/ExecutorCoreIntegration.t.sol";
import {GroupActionExecutor} from "../../src/GroupActionExecutor.sol";
import {GroupServiceExecutor} from "../../src/GroupServiceExecutor.sol";
import {MAX_PROVIDER_LAYERS} from "../../src/ProviderIncentives.sol";
import {GroupActionCreationParams} from "../../src/interfaces/IGroupActionExecutor.sol";
import {GroupServiceCreationParams} from "../../src/interfaces/IGroupServiceExecutor.sol";
import {GroupConfig} from "../../src/interfaces/IGroupActionManager.sol";
import {MemberRewardStatus} from "../../src/interfaces/IMemberRewardExecutor.sol";

contract GroupActionTenThousandMembershipsTest is ExecutorCoreIntegrationFixture {
    uint256 private constant OWNER_ID = 1;
    uint256 private constant VERIFIER_ID = 2;
    uint256 private constant FIRST_PROVIDER_ID = 3;
    uint256 private constant LAYERS = MAX_PROVIDER_LAYERS;
    uint256 private constant FIRST_SPONSORED_ID = FIRST_PROVIDER_ID + LAYERS;
    uint256 private constant SPONSORED_COUNT = 8_000;
    uint256 private constant PARTNER_ID = FIRST_SPONSORED_ID + SPONSORED_COUNT;
    uint256 private constant PARTICIPANT_COUNT = 10_000;
    uint256 private constant ACTION_COUNT = 10;
    uint256 private constant BATCH_SIZE = 100;
    uint256 private constant SEVEN_LAYER_ACTION_INDEX = 2;
    uint256 private constant VERIFICATION_GAS_BUDGET = 8_000_000;
    uint256 private constant OWNER_CLAIM_GAS_BUDGET = 1_000_000;
    uint256 private constant SCORE = 100;
    uint256 private constant INITIAL_SUPPLY = 2_000_000;
    uint256 private constant PROPOSAL_REWARD = 10_000_000;
    uint256 private constant OWNER_BUDGET = PROPOSAL_REWARD / 2;

    struct Rewards {
        uint256 owner;
        uint256 partner;
        uint256[LAYERS] providers;
    }

    event log_named_uint(
        string name,
        uint256 value
    );

    GroupActionExecutor private group;
    GroupServiceExecutor private service;
    uint256 private round;
    uint256 private serviceActionId;
    uint256[] private actionIds;

    function testTenThousandParticipantsJoinTenActionsAndSettleLayeredProviderRewards() external {
        // A 10% proposal pool, split equally among ten actions and one service.
        _setUpProtocol(1, 0, INITIAL_SUPPLY, INITIAL_SUPPLY + 10 * (ACTION_COUNT + 1) * PROPOSAL_REWARD);
        group = _newGroupActionExecutor();
        service = new GroupServiceExecutor(address(group));
        round = phase.currentPhase();

        // The representative verification batch and owner claim have their own gas budgets.
        vm.pauseGasMetering();
        vm.pauseTracing();
        this.createParticipantsAndProposals();
        _advancePhase();
        this.joinActions();
        _advancePhase();
        vm.resumeTracing();
        vm.resumeGasMetering();
        _verifyFirstSevenLayerBatch();
        vm.pauseGasMetering();
        vm.pauseTracing();
        this.verifyActions();
        _advancePhase();
        vm.resumeTracing();
        vm.resumeGasMetering();

        Rewards memory expected = _assertSourceAndServiceRewards();
        _claimRewards(expected);
    }

    // Batch the fixture calls so Foundry's isolation mode snapshots the state
    // once per stage instead of once per participant and action.
    function createParticipantsAndProposals() external {
        _createParticipants();
        _createProposals();
    }

    function _createParticipants() private {
        for (uint256 id = 1; id <= PARTICIPANT_COUNT; ++id) {
            address participant = _participant(id);
            uint256 funds = ACTION_COUNT;
            if (id == FIRST_PROVIDER_ID) funds += SPONSORED_COUNT;
            if (id == OWNER_ID || (id > FIRST_PROVIDER_ID && id < FIRST_SPONSORED_ID)) ++funds;
            vm.prank(distributor);
            token.transfer(participant, funds);
            vm.startPrank(participant);
            if (id > VERIFIER_ID) {
                (uint256 mintedId,) = memberNFT.mint(string.concat("participant", vm.toString(id)));
                require(mintedId == id, "one MemberNFT per participant");
            }
            token.approve(address(group), type(uint256).max);
            token.approve(address(groupManager), type(uint256).max);
            vm.stopPrank();
        }

        // Submit allows one proposal per identity per round. The fixture already
        // stakes the owner and the verifier, and the owner funds nine more authors.
        vm.startPrank(member1);
        for (uint256 id = FIRST_PROVIDER_ID; id < FIRST_PROVIDER_ID + ACTION_COUNT - 1; ++id) {
            stake.stakeLiquidity(address(token), 100, 100, PROMISED_WAITING_PHASES, id, type(uint256).max);
        }
        vm.stopPrank();
    }

    function _createProposals() private {
        for (uint256 i; i < ACTION_COUNT; ++i) {
            uint256 proposerId = i == 0 ? OWNER_ID : i + 2;
            bytes memory actionData = abi.encode(GroupActionCreationParams({
                joinTokenAddress: address(token),
                activationStakeAmount: 0,
                maxJoinAmountRatio: 1e18,
                activationMinGovRatio: 0,
                verifierStakeAmount: 0,
                verifierPunishmentRatio: 0.9e18,
                providerTraceDepth: _traceDepth(i),
                verificationKeys: new string[](0),
                verificationDescriptions: new string[](0)
            }));
            uint256 actionId = _submitActionProposal(proposerId, "Group action", address(group), actionData);
            actionIds.push(actionId);
            vm.prank(member2);
            group.joinVerifierCandidate(address(token), actionId, VERIFIER_ID, "Verifier");
            _voteOne(OWNER_ID, actionId, 1, abi.encode(VERIFIER_ID));
        }

        uint256[] memory ratios = new uint256[](LAYERS);
        for (uint256 layer; layer < LAYERS; ++layer) ratios[layer] = (layer + 2) * 0.02e18;
        bytes memory serviceData = abi.encode(GroupServiceCreationParams(address(token), 0, 0.5e18, ratios));
        serviceActionId = _submitActionProposal(VERIFIER_ID, "Group service", address(service), serviceData);
        _voteOne(OWNER_ID, serviceActionId, 1, "");
    }

    function joinActions() external {
        GroupConfig memory config = GroupConfig("Group", 0, 1, 0, PARTICIPANT_COUNT);
        string[] memory values = new string[](0);
        for (uint256 i; i < ACTION_COUNT; ++i) {
            uint256 actionId = actionIds[i];
            vm.prank(member1);
            groupManager.activateGroup(address(token), actionId, OWNER_ID, abi.encode(config));
            if (i == 0) _grantFirstActionQuotas(actionId);
            for (uint256 id = 1; id <= PARTICIPANT_COUNT; ++id) {
                if (i == 0 && id >= FIRST_PROVIDER_ID && id < FIRST_SPONSORED_ID) continue;
                // The cohort keeps its first-join attribution even when it self-funds later actions.
                uint256 providerId = i == 0 ? _firstJoinProvider(id) : 0;
                vm.prank(_participant(id));
                group.join(address(token), actionId, OWNER_ID, id, 1, providerId, values);
            }
        }
    }

    function _grantFirstActionQuotas(uint256 actionId) private {
        uint256 topProviderId = FIRST_SPONSORED_ID - 1;
        vm.prank(_participant(topProviderId));
        group.join(address(token), actionId, OWNER_ID, topProviderId, 1, 0, new string[](0));
        for (uint256 providerId = topProviderId; providerId > FIRST_PROVIDER_ID; --providerId) {
            uint256 memberId = providerId - 1;
            vm.prank(_participant(providerId));
            group.addProviderQuota(address(token), actionId, OWNER_ID, providerId, _one(memberId), _one(1));
            vm.prank(_participant(memberId));
            group.join(address(token), actionId, OWNER_ID, memberId, 1, providerId, new string[](0));
        }

        uint256[] memory ids = new uint256[](BATCH_SIZE);
        uint256[] memory amounts = new uint256[](BATCH_SIZE);
        for (uint256 i; i < BATCH_SIZE; ++i) amounts[i] = 1;
        for (uint256 offset; offset < SPONSORED_COUNT; offset += BATCH_SIZE) {
            for (uint256 i; i < BATCH_SIZE; ++i) ids[i] = FIRST_SPONSORED_ID + offset + i;
            vm.prank(_participant(FIRST_PROVIDER_ID));
            group.addProviderQuota(address(token), actionId, OWNER_ID, FIRST_PROVIDER_ID, ids, amounts);
        }
    }

    function verifyActions() external {
        vm.prank(member1);
        service.setPartners(address(token), actionIds[0], OWNER_ID, _one(PARTNER_ID), _one(0.5e18), new string[](1));
        uint256[] memory scores = _scoreBatch();
        vm.startPrank(member2);
        for (uint256 i; i < ACTION_COUNT; ++i) {
            uint256 firstIndex = i == SEVEN_LAYER_ACTION_INDEX ? BATCH_SIZE : 0;
            for (uint256 start = firstIndex; start < PARTICIPANT_COUNT; start += BATCH_SIZE) {
                group.submitOriginScores(address(token), actionIds[i], VERIFIER_ID, OWNER_ID, start, scores);
            }
        }
        vm.stopPrank();
    }

    function _verifyFirstSevenLayerBatch() private {
        uint256 actionId = actionIds[SEVEN_LAYER_ACTION_INDEX];
        require(group.providerTraceDepth(address(token), actionId) == LAYERS, "measure a seven-layer action");
        uint256[] memory scores = _scoreBatch();
        vm.cool(address(group));
        vm.prank(member2);
        uint256 beforeGas = gasleft();
        group.submitOriginScores{gas: VERIFICATION_GAS_BUDGET}(address(token), actionId, VERIFIER_ID, OWNER_ID, 0, scores);
        uint256 gasUsed = beforeGas - gasleft();
        emit log_named_uint("seven-layer 100-member verification gas", gasUsed);
        require(gasUsed < VERIFICATION_GAS_BUDGET, "verification batch fits the gas budget");
    }

    function _scoreBatch() private pure returns (uint256[] memory scores) {
        scores = new uint256[](BATCH_SIZE);
        for (uint256 i; i < BATCH_SIZE; ++i) scores[i] = SCORE;
    }

    function _assertSourceAndServiceRewards() private view returns (Rewards memory expected) {
        (, uint256 uniqueParticipants) = group.joinedMemberIds(0, 0, false);
        require(uniqueParticipants == PARTICIPANT_COUNT, "same cohort across all actions");
        (uint256 budget, bool minted) = _proposalReward(address(token), round, serviceActionId);
        require(budget == PROPOSAL_REWARD && !minted, "service budget matches the vote split");

        uint256 providerRewards;
        for (uint256 i; i < ACTION_COUNT; ++i) {
            uint256 actionId = actionIds[i];
            require(group.verifiedMemberCount(address(token), round, actionId, OWNER_ID) == PARTICIPANT_COUNT);
            require(group.isRoundVerified(address(token), round, actionId), "full action verified");
            require(group.generatedActionRewardByGroupId(address(token), round, actionId, OWNER_ID) == PROPOSAL_REWARD);
            providerRewards += _assertActionShares(actionId, _traceDepth(i), i == 0, expected.providers);
        }
        // The partner gets half of the owner share from the first (one-layer) action.
        uint256 firstActionProviderRewards = 2; // Only the top provider backs one score on action 0.
        expected.partner = (OWNER_BUDGET / ACTION_COUNT - firstActionProviderRewards) / 2;
        expected.owner = OWNER_BUDGET - providerRewards - expected.partner;
    }

    function _assertActionShares(
        uint256 actionId,
        uint256 depth,
        bool onlyTopSelfFunds,
        uint256[LAYERS] memory totals
    ) private view returns (uint256 actionProviderRewards)
    {
        uint256[LAYERS] memory shares;
        for (uint256 layer; layer < LAYERS; ++layer) {
            uint256 externalCount;
            for (uint256 provider; provider < LAYERS; ++provider) {
                uint256 count;
                if (layer < depth && (!onlyTopSelfFunds || provider == LAYERS - 1)) {
                    // Descendants of the first Provider share its seven-hop chain.
                    if (provider == layer) count = SPONSORED_COUNT;
                    if (provider > layer) count = 1;
                }
                _assertScore(actionId, layer, FIRST_PROVIDER_ID + provider, count);
                externalCount += count;
                // The chosen pool and ratios pay 2, 3, ... 8 units per score of 100.
                shares[provider] += count * (layer + 2);
            }
            _assertScore(actionId, layer, OWNER_ID, PARTICIPANT_COUNT - externalCount);
        }
        for (uint256 provider; provider < LAYERS; ++provider) {
            (uint256 quote, bool minted) = service.providerRewardBySourceActionIdByGroupId(
                address(token), round, serviceActionId, actionId, OWNER_ID, FIRST_PROVIDER_ID + provider
            );
            require(quote == shares[provider] && !minted, "exact per-source Provider quote");
            totals[provider] += quote;
            actionProviderRewards += quote;
        }
    }

    function _assertScore(uint256 actionId, uint256 layer, uint256 providerId, uint256 count) private view {
        (uint256 score, uint256 groupScore) = group.providerScoreAtLayer(
            address(token), round, actionId, OWNER_ID, providerId, layer
        );
        require(score == count * SCORE && groupScore == PARTICIPANT_COUNT * SCORE, "exact attribution at layer");
    }

    function _claimRewards(Rewards memory expected) private {
        for (uint256 provider; provider < LAYERS; ++provider) {
            uint256 providerId = FIRST_PROVIDER_ID + provider;
            uint256 amount = expected.providers[provider];
            (uint256 pending, uint256 minted, MemberRewardStatus status) =
                service.providerReward(address(token), round, serviceActionId, providerId);
            require(amount > 0 && pending == amount && minted == 0 && status == MemberRewardStatus.Pending);
            address holder = _participant(providerId);
            uint256 balance = token.balanceOf(holder);
            vm.prank(holder);
            require(service.mintProviderReward(address(token), round, serviceActionId, providerId) == amount);
            require(token.balanceOf(holder) - balance == amount, "Provider paid across source actions and layers");
            (pending, minted, status) = service.providerReward(address(token), round, serviceActionId, providerId);
            require(pending == 0 && minted == amount && status == MemberRewardStatus.Settled);
        }
        vm.prank(_participant(PARTNER_ID));
        require(service.mintPartnerReward(address(token), round, serviceActionId, PARTNER_ID) == expected.partner);
        vm.cool(address(group));
        vm.cool(address(service));
        vm.prank(member1);
        uint256 beforeGas = gasleft();
        uint256 ownerPaid = service.mintGroupOwnerReward{gas: OWNER_CLAIM_GAS_BUDGET}(
            address(token), round, serviceActionId, OWNER_ID
        );
        emit log_named_uint("direct owner claim gas", beforeGas - gasleft());
        require(ownerPaid == expected.owner, "owner claims directly");
        vm.prank(member2);
        require(service.mintVerifierReward(address(token), round, serviceActionId, VERIFIER_ID) == PROPOSAL_REWARD / 2);
        require(token.balanceOf(address(service)) == 0, "all four roles reconcile to the service budget");
    }

    function _firstJoinProvider(uint256 memberId) private pure returns (uint256) {
        if (memberId >= FIRST_PROVIDER_ID && memberId < FIRST_SPONSORED_ID - 1) return memberId + 1;
        if (memberId >= FIRST_SPONSORED_ID && memberId < PARTNER_ID) return FIRST_PROVIDER_ID;
        return 0;
    }

    function _participant(uint256 memberId) private view returns (address) {
        if (memberId == OWNER_ID) return member1;
        if (memberId == VERIFIER_ID) return member2;
        return address(uint160(0x10000 + memberId));
    }

    function _traceDepth(uint256 actionIndex) private pure returns (uint256) {
        uint256[3] memory depths = [uint256(1), 3, LAYERS];
        return depths[actionIndex % depths.length];
    }

    function _one(uint256 value) private pure returns (uint256[] memory values) {
        values = new uint256[](1);
        values[0] = value;
    }
}
