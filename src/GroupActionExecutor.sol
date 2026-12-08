// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {MAX_PROVIDER_LAYERS as PROVIDER_LAYER_LIMIT} from "./ProviderIncentives.sol";
import {GroupActionStorage} from "./GroupActionStorage.sol";
import {GroupActionRoundAxis} from "./GroupActionRoundAxis.sol";
import {GroupActionRewards} from "./GroupActionRewards.sol";
import {GroupActionManager} from "./GroupActionManager.sol";
import {GroupActionJoin} from "./GroupActionJoin.sol";
import {GroupActionVerify} from "./GroupActionVerify.sol";
import {ExecutorBase} from "./ExecutorBase.sol";
import {IGroupActionExecutor, IGroupActionExecutorErrors} from "./interfaces/IGroupActionExecutor.sol";
import {GroupConfig} from "./interfaces/IGroupActionManager.sol";
import {VerifierElectionStatus, VerifierStakeWithdrawalStatus} from "./interfaces/IGroupActionVerify.sol";
import {MemberRewardStatus} from "./interfaces/IMemberRewardExecutor.sol";
import {JoinInfo} from "./interfaces/IGroupActionJoin.sol";
import {IPhase} from "@core/interfaces/IPhase.sol";
import {LowLevelCall} from "@openzeppelin/contracts/utils/LowLevelCall.sol";

contract GroupActionExecutor is IGroupActionExecutor, ExecutorBase {
    uint256 public constant MAX_PROVIDER_LAYERS = PROVIDER_LAYER_LIMIT;

    GroupActionStorage.Layout internal _layout;

    // forge-lint: disable-next-item(missing-zero-check)
    constructor(address mintAddress) ExecutorBase(mintAddress) {}

    function _protocol() internal view returns (GroupActionStorage.Protocol memory protocol) {
        protocol.mintAddress = MINT_ADDRESS;
        protocol.stakeAddress = STAKE_ADDRESS;
        protocol.memberNFTAddress = MEMBER_NFT_ADDRESS;
        protocol.phaseAddress = PHASE_ADDRESS;
        protocol.voteAddress = VOTE_ADDRESS;
    }

    function joinTokenAddress(
        address tokenAddress,
        uint256 actionId
    ) external view returns (address joinedTokenAddress) {
        return _layout.joinTokenAddressByActionId[tokenAddress][actionId];
    }

    function requiredActivationStake(address tokenAddress, uint256 actionId) external view returns (uint256) {
        return _layout.requiredActivationStakeByActionId[tokenAddress][actionId];
    }

    function maxJoinAmountRatio(address tokenAddress, uint256 actionId) external view returns (uint256) {
        return _layout.maxJoinAmountRatioByActionId[tokenAddress][actionId];
    }

    function activationMinGovRatio(address tokenAddress, uint256 actionId) external view returns (uint256) {
        return _layout.activationMinGovRatioByActionId[tokenAddress][actionId];
    }

    function requiredVerifierStake(address tokenAddress, uint256 actionId) external view returns (uint256) {
        return _layout.requiredVerifierStakeByActionId[tokenAddress][actionId];
    }

    function verifierPunishmentRatio(address tokenAddress, uint256 actionId) external view returns (uint256) {
        return _layout.verifierPunishmentRatioByActionId[tokenAddress][actionId];
    }

    function providerTraceDepth(address tokenAddress, uint256 actionId) external view returns (uint256) {
        return _layout.providerTraceDepthByActionId[tokenAddress][actionId];
    }

    function currentVerifyRound() external view returns (uint256) {
        return GroupActionRoundAxis.currentVerifyRoundAtPhase(_currentPhase());
    }

    function generatedActionRewardByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (uint256) {
        return GroupActionStorage.generatedActionRewardByGroupId(_layout, tokenAddress, round, actionId, groupId);
    }

    function providerScoreAtLayer(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 score, uint256 groupFinalScore) {
        return GroupActionRewards.providerScoreAtLayer(
            _layout, tokenAddress, round, actionId, groupId, providerId, layer
        );
    }

    function providerIdsWithPositiveScoreByActionIdByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory providerIds, uint256 totalCount) {
        return GroupActionRewards.providerIdsWithPositiveScoreByActionIdByGroupId(
            _layout, tokenAddress, round, actionId, groupId, offset, limit, reverse
        );
    }

    function groupIdsWithProviderRewardByProviderId(
        address tokenAddress,
        uint256 round,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return GroupActionRewards.groupIdsWithProviderRewardByProviderId(
            _layout, tokenAddress, round, providerId, offset, limit, reverse
        );
    }

    function actionIdsWithProviderRewardByGroupIdByProviderId(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        return GroupActionRewards.actionIdsWithProviderRewardByGroupIdByProviderId(
            _layout, tokenAddress, round, groupId, providerId, offset, limit, reverse
        );
    }

    function generatedActionReward(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (uint256) {
        return _layout.generatedActionReward[tokenAddress][actionId][round];
    }

    function totalGeneratedActionReward(
        address tokenAddress,
        uint256 round
    ) external view returns (uint256) {
        return _layout.totalGeneratedActionReward[tokenAddress][round];
    }

    function totalGeneratedActionRewardByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 groupId
    ) external view returns (uint256 rewardAmount) {
        return GroupActionRewards.totalGeneratedActionRewardByGroupId(_layout, tokenAddress, round, groupId);
    }

    function totalProviderGeneratedActionRewardsByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId
    ) external view returns (uint256[] memory rewardsByLayer) {
        return GroupActionRewards.totalProviderGeneratedActionRewardsByGroupId(
            _layout, tokenAddress, round, groupId, providerId
        );
    }

    function totalProviderGeneratedActionRewardByGroupIdByLayer(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 attributedRewardAmount) {
        return GroupActionRewards.totalProviderGeneratedActionRewardByGroupIdByLayer(
            _layout, tokenAddress, round, groupId, providerId, layer
        );
    }

    function totalProviderGeneratedActionRewardsByGroupIdByLayers(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata layers
    ) external view returns (uint256[] memory rewardAmounts) {
        return GroupActionRewards.totalProviderGeneratedActionRewardsByGroupIdByLayers(
            _layout, tokenAddress, round, groupId, providerId, layers
        );
    }

    function providerGeneratedActionRewardsByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId
    ) external view returns (uint256 traceDepth, uint256[] memory rewardsByLayer) {
        return GroupActionRewards.providerGeneratedActionRewardsByGroupId(
            _layout, tokenAddress, round, actionId, groupId, providerId
        );
    }

    function providerGeneratedActionRewardByGroupIdByLayer(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 attributedRewardAmount) {
        return GroupActionRewards.providerGeneratedActionRewardByGroupIdByLayer(
            _layout, tokenAddress, round, actionId, groupId, providerId, layer
        );
    }

    function providerGeneratedActionRewardsByGroupIdByLayers(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata layers
    ) external view returns (uint256[] memory rewardAmounts) {
        return GroupActionRewards.providerGeneratedActionRewardsByGroupIdByLayers(
            _layout, tokenAddress, round, actionId, groupId, providerId, layers
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function prepareGeneratedGroupActionRewardStats(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256 maxActions
    ) external returns (uint256 processedActionCount, uint256 totalActionCount) {
        return GroupActionRewards.prepareGeneratedGroupActionRewardStats(
            _layout, PHASE_ADDRESS, tokenAddress, round, groupId, providerId, maxActions
        );
    }

    function totalGeneratedActionRewardByProviderIdByLayer(
        address tokenAddress,
        uint256 round,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 attributedRewardAmount) {
        return GroupActionRewards.totalGeneratedActionRewardByProviderIdByLayer(
            _layout, tokenAddress, round, providerId, layer
        );
    }

    function groupIdsWithQuotaByProviderId(
        address tokenAddress,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return GroupActionJoin.groupIdsWithQuotaByProviderId(_layout, tokenAddress, providerId, offset, limit, reverse);
    }

    function actionIdsWithQuotaByProviderIdByGroupId(
        address tokenAddress,
        uint256 providerId,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        return GroupActionJoin.actionIdsWithQuotaByProviderIdByGroupId(
            _layout, tokenAddress, providerId, groupId, offset, limit, reverse
        );
    }

    function totalGeneratedActionRewardByVerifierId(
        address tokenAddress,
        uint256 round,
        uint256 verifierId
    ) external view returns (uint256) {
        return _layout.totalGeneratedActionRewardByVerifierId[tokenAddress][round][verifierId];
    }

    function actionIdsWithGeneratedActionReward(
        address tokenAddress,
        uint256 round,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        return GroupActionRewards.actionIdsWithGeneratedActionReward(_layout, tokenAddress, round, offset, limit, reverse);
    }

    function onProposalCreated(
        address tokenAddress,
        uint256 proposalId,
        bytes calldata creationData
    ) external override onlySubmit {
        if (_layout.joinTokenAddressByActionId[tokenAddress][proposalId] != address(0)) {
            revert AlreadyCreated(tokenAddress, proposalId);
        }
        try GroupActionManager.onProposalCreated(_layout, _protocol(), tokenAddress, proposalId, creationData) {}
        catch (bytes memory reason) {
            try GroupActionManager.checkCreationEncoding(creationData) {} catch {
                revert IGroupActionExecutorErrors.InvalidGroupActionCreationData(creationData.length);
            }
            LowLevelCall.bubbleRevert(reason);
        }
    }

    function onProposalVoted(
        address tokenAddress,
        uint256 round,
        uint256 proposalId,
        uint256 voterId,
        uint256 voteAmount,
        bytes calldata voteData
    ) external override onlyVote {
        GroupActionVerify.onProposalVoted(_layout, tokenAddress, round, proposalId, voterId, voteAmount, voteData);
    }

    function isGroupMember(uint256 groupId, uint256 memberId) external view returns (bool) {
        return _layout.membershipCountByGroupIdByMemberId[groupId][memberId] != 0;
    }

    function providerAttribution(
        uint256 groupId,
        uint256 memberId
    ) external view returns (uint256 providerId, uint256 joinedRound) {
        GroupActionStorage.ProviderAttribution storage attribution = _layout.providerAttribution[groupId][memberId];
        return (attribution.providerId, attribution.joinedRound);
    }

    function groupIdsWithAttributionByProviderId(
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return GroupActionJoin.groupIdsWithAttributionByProviderId(_layout, providerId, offset, limit, reverse);
    }

    function memberIdsWithAttributionByProviderIdByGroupId(
        uint256 providerId,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (
            uint256[] memory memberIds,
            uint256[] memory joinedRounds,
            uint256 totalCount
        )
    {
        return GroupActionJoin.memberIdsWithAttributionByProviderIdByGroupId(
            _layout, providerId, groupId, offset, limit, reverse
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function join(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 amount,
        uint256 providerId,
        string[] calldata verificationValues
    ) external nonReentrant {
        GroupActionJoin.join(
            _layout, _protocol(), tokenAddress, actionId, groupId, memberId, amount, providerId, verificationValues
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function withdraw(address tokenAddress, uint256 actionId, uint256 memberId, uint256 amount) external nonReentrant {
        GroupActionJoin.withdraw(_layout, _protocol(), tokenAddress, actionId, memberId, amount);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function withdrawProviderQuota(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 providerId,
        uint256 amount
    ) external nonReentrant {
        GroupActionJoin.withdrawProviderQuota(
            _layout, _protocol(), tokenAddress, actionId, groupId, memberId, providerId, amount
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function exit(address tokenAddress, uint256 actionId, uint256 memberId) external nonReentrant {
        GroupActionJoin.exit(_layout, _protocol(), tokenAddress, actionId, memberId);
    }

    function joinInfo(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (JoinInfo memory info) {
        _checkJoinRound(round);
        return GroupActionJoin.joinInfo(_layout, tokenAddress, round, actionId, memberId);
    }

    function joinedAmountByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (uint256) {
        _checkJoinRound(round);
        return GroupActionJoin.joinedAmountByGroupId(_layout, tokenAddress, round, actionId, groupId);
    }

    function groupIdsByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        _checkJoinRound(round);
        return GroupActionJoin.groupIdsByRound(_layout, tokenAddress, round, actionId, offset, limit, reverse);
    }

    function joinedActionIdsByGroupId(
        address tokenAddress,
        uint256 groupId,
        uint256 round,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        _checkJoinRound(round);
        return GroupActionJoin.joinedActionIdsByGroupId(_layout, tokenAddress, groupId, round, offset, limit, reverse);
    }

    function memberIdsByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory memberIds, uint256 totalCount) {
        _checkJoinRound(round);
        return GroupActionJoin.memberIdsByGroupId(_layout, tokenAddress, round, actionId, groupId, offset, limit, reverse);
    }

    function joinedActionIdsByMemberId(
        address tokenAddress,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view override returns (uint256[] memory actionIds, uint256 totalCount) {
        return GroupActionJoin.joinedActionIdsByMemberId(_layout, tokenAddress, memberId, offset, limit, reverse);
    }

    function memberIdsByActionId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view override returns (uint256[] memory memberIds, uint256 totalCount) {
        _checkJoinRound(round);
        return GroupActionJoin.memberIdsByActionId(_layout, tokenAddress, round, actionId, offset, limit, reverse);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function addProviderQuota(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata memberIds,
        uint256[] calldata amounts
    ) external nonReentrant {
        GroupActionJoin.addProviderQuota(
            _layout, _protocol(), tokenAddress, actionId, groupId, providerId, memberIds, amounts
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function removeProviderQuota(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata memberIds
    ) external nonReentrant {
        GroupActionJoin.removeProviderQuota(
            _layout, _protocol(), tokenAddress, actionId, groupId, providerId, memberIds
        );
    }

    function providerQuotas(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (
            uint256[] memory memberIds,
            uint256[] memory quotaAmounts,
            uint256[] memory usedAmounts,
            uint256 totalCount
        )
    {
        return GroupActionJoin.providerQuotas(_layout, tokenAddress, actionId, groupId, providerId, offset, limit, reverse);
    }

    function providerAmountsByMemberId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (
            uint256[] memory providerIds,
            uint256[] memory amounts,
            uint256 totalCount
        )
    {
        _checkJoinRound(round);
        return GroupActionJoin.providerAmountsByMemberId(_layout, tokenAddress, round, actionId, memberId, offset, limit, reverse);
    }

    function joinedGroupIds(
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return GroupActionJoin.joinedGroupIds(_layout, offset, limit, reverse);
    }

    function joinedGroupIdsByMemberId(
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return GroupActionJoin.joinedGroupIdsByMemberId(_layout, memberId, offset, limit, reverse);
    }

    function joinedTokenAddressesByGroupIdByMemberId(
        uint256 groupId,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (address[] memory tokenAddresses, uint256 totalCount) {
        return GroupActionJoin.joinedTokenAddressesByGroupIdByMemberId(_layout, groupId, memberId, offset, limit, reverse);
    }

    function joinedMemberIds(
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory memberIds, uint256 totalCount) {
        return GroupActionJoin.joinedMemberIds(_layout, offset, limit, reverse);
    }

    function joinedMemberIdsByGroupId(
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory memberIds, uint256 totalCount) {
        return GroupActionJoin.joinedMemberIdsByGroupId(_layout, groupId, offset, limit, reverse);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function submitOriginScores(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId,
        uint256 groupId,
        uint256 startIndex,
        uint256[] calldata originScores
    ) external {
        GroupActionVerify.submitOriginScores(
            _layout, _protocol(), tokenAddress, actionId, verifierId, groupId, startIndex, originScores
        );
    }

    function originScore(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    )
        external
        view
        returns (
            uint256 score,
            bool verified
        )
    {
        return GroupActionVerify.originScore(_layout, tokenAddress, round, actionId, memberId);
    }

    function finalScore(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256 score, bool verified) {
        return GroupActionVerify.finalScore(_layout, tokenAddress, round, actionId, memberId);
    }

    function totalActionFinalScore(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (uint256 score) {
        return _layout.totalActionFinalScore[tokenAddress][actionId][round];
    }

    function verifiedMemberCount(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (uint256) {
        return _layout.verifiedMemberCountByGroupId[tokenAddress][actionId][round][groupId];
    }

    function isRoundVerified(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (bool) {
        return _layout.roundVerified[tokenAddress][actionId][round];
    }

    function verifierElectionByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (uint256 verifierId, uint256 voteAmount, VerifierElectionStatus status) {
        return GroupActionVerify.verifierElectionByRound(_layout, tokenAddress, _currentPhase(), round, actionId);
    }

    function electedRoundsByVerifierId(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory rounds, uint256 totalCount) {
        return GroupActionVerify.electedRoundsByVerifierId(
            _layout, tokenAddress, actionId, verifierId, _currentPhase(), offset, limit, reverse
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function joinVerifierCandidate(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId,
        string calldata description
    ) external nonReentrant {
        GroupActionVerify.joinVerifierCandidate(_layout, _protocol(), tokenAddress, actionId, verifierId, description);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function resumeVerifierCandidate(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId
    ) external nonReentrant {
        GroupActionVerify.resumeVerifierCandidate(_layout, _protocol(), tokenAddress, actionId, verifierId);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function updateVerifierCandidateNextRound(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId,
        string calldata description
    ) external nonReentrant {
        GroupActionVerify.updateVerifierCandidateNextRound(
            _layout, _protocol(), tokenAddress, actionId, verifierId, description
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function exitVerifierCandidate(address tokenAddress, uint256 actionId, uint256 verifierId) external nonReentrant {
        GroupActionVerify.exitVerifierCandidate(_layout, _protocol(), tokenAddress, actionId, verifierId);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function withdrawVerifierStake(address tokenAddress, uint256 actionId, uint256 verifierId) external nonReentrant {
        GroupActionVerify.withdrawVerifierStake(_layout, _protocol(), tokenAddress, actionId, verifierId);
    }

    function verifierStake(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId
    ) external view returns (uint256) {
        if (_layout.verifierCandidates[tokenAddress][actionId][verifierId].stakeStartRound == 0) return 0;
        return _layout.requiredVerifierStakeByActionId[tokenAddress][actionId];
    }

    function totalVerifierStakeByRound(
        address tokenAddress,
        uint256 round
    ) external view returns (uint256 amount) {
        _checkJoinRound(round);
        return GroupActionVerify.totalVerifierStakeByRound(_layout, tokenAddress, round);
    }

    function totalVerifierStakeByRoundByVerifierId(
        address tokenAddress,
        uint256 round,
        uint256 verifierId
    ) external view returns (uint256 amount) {
        _checkJoinRound(round);
        return GroupActionVerify.totalVerifierStakeByRoundByVerifierId(_layout, tokenAddress, round, verifierId);
    }

    function verifierStakeWithdrawalStatus(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId
    ) external view returns (VerifierStakeWithdrawalStatus memory status) {
        return GroupActionVerify.verifierStakeWithdrawalStatus(_layout, tokenAddress, _currentPhase(), actionId, verifierId);
    }

    function verifierCandidateByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 verifierId
    ) external view returns (bool listed, string memory description) {
        return GroupActionVerify.verifierCandidateByRound(_layout, tokenAddress, round, actionId, verifierId);
    }

    function verifierCandidateIdsByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory verifierIds, uint256 totalCount) {
        return GroupActionVerify.verifierCandidateIdsByRound(_layout, tokenAddress, round, actionId, offset, limit, reverse);
    }

    function votedVerifierIdsByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory verifierIds, uint256 totalCount) {
        return GroupActionVerify.votedVerifierIdsByRound(_layout, tokenAddress, round, actionId, offset, limit, reverse);
    }

    function voteAmountsByVerifierIds(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256[] calldata verifierIds
    ) external view returns (uint256[] memory voteAmounts) {
        return GroupActionVerify.voteAmountsByVerifierIds(_layout, tokenAddress, round, actionId, verifierIds);
    }

    function voterIdsByVerifierId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 verifierId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory voterIds, uint256[] memory voteAmounts, uint256 totalCount) {
        return GroupActionVerify.voterIdsByVerifierId(_layout, tokenAddress, round, actionId, verifierId, offset, limit, reverse);
    }

    function verificationSchema(
        address tokenAddress,
        uint256 actionId
    ) external view returns (string[] memory keys, string[] memory descriptions) {
        return GroupActionVerify.verificationSchema(_layout, tokenAddress, actionId);
    }

    function verificationInfosByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (string[] memory keys, string[] memory values) {
        _checkJoinRound(round);
        return GroupActionVerify.verificationInfosByRound(_layout, tokenAddress, round, actionId, memberId);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function activateGroup(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        GroupConfig calldata config
    ) external nonReentrant {
        GroupActionManager.activateGroup(_layout, _protocol(), tokenAddress, actionId, groupId, config);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function deactivateGroup(address tokenAddress, uint256 actionId, uint256 groupId) external nonReentrant {
        GroupActionManager.deactivateGroup(_layout, _protocol(), tokenAddress, actionId, groupId);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function setGroupConfig(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        GroupConfig calldata config
    ) external {
        GroupActionManager.setGroupConfig(_layout, _protocol(), tokenAddress, actionId, groupId, config);
    }

    function groupState(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId
    )
        external
        view
        returns (
            GroupConfig memory config,
            bool active,
            uint256 activatedRound,
            uint256 deactivatedRound
        )
    {
        return GroupActionManager.groupState(_layout, tokenAddress, actionId, groupId);
    }

    function descriptionByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (string memory) {
        return GroupActionManager.descriptionByRound(_layout, tokenAddress, round, actionId, groupId);
    }

    function activeGroupIds(
        address tokenAddress,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return GroupActionManager.activeGroupIds(_layout, tokenAddress, actionId, offset, limit, reverse);
    }

    function isGroupActive(address tokenAddress, uint256 actionId, uint256 groupId) external view returns (bool) {
        return GroupActionManager.isGroupActive(_layout, tokenAddress, actionId, groupId);
    }

    function maxJoinAmount(address tokenAddress, uint256 actionId) external view returns (uint256) {
        return GroupActionManager.maxJoinAmount(_layout, _protocol(), tokenAddress, actionId);
    }

    function activationStakeByActionId(address tokenAddress, uint256 actionId) external view returns (uint256) {
        return _layout.activationStakeByActionId[tokenAddress][actionId];
    }

    function totalActivationStake(address tokenAddress) external view returns (uint256) {
        return _layout.totalActivationStake[tokenAddress];
    }

    function totalActivationStakeByRound(address tokenAddress, uint256 round) external view returns (uint256) {
        _checkJoinRound(round);
        return GroupActionManager.totalActivationStakeByRound(_layout, tokenAddress, round);
    }

    function activationStakeByGroupIdByRound(address tokenAddress, uint256 round, uint256 groupId) external view returns (uint256) {
        _checkJoinRound(round);
        return GroupActionManager.activationStakeByGroupIdByRound(_layout, tokenAddress, round, groupId);
    }

    function activationStakeByGroupId(address tokenAddress, uint256 groupId) external view returns (uint256) {
        return _layout.activationStakeByGroupId[tokenAddress][groupId];
    }

    function tokenAddressesByGroupId(
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (address[] memory tokenAddresses, uint256 totalCount) {
        return GroupActionManager.tokenAddressesByGroupId(_layout, groupId, offset, limit, reverse);
    }

    function actionIdsByGroupId(
        address tokenAddress,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        return GroupActionManager.actionIdsByGroupId(_layout, tokenAddress, groupId, offset, limit, reverse);
    }

    function actionIdsWithActiveGroups(
        address tokenAddress,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        return GroupActionManager.actionIdsWithActiveGroups(_layout, tokenAddress, offset, limit, reverse);
    }

    function hasActiveGroups(address tokenAddress, uint256 memberId) external view returns (bool) {
        return GroupActionManager.hasActiveGroups(_layout, tokenAddress, memberId);
    }

    function joinedAmountByActionId(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (uint256 amount) {
        _checkJoinRound(round);
        return GroupActionJoin.joinedAmountByActionId(_layout, tokenAddress, round, actionId);
    }

    function joinedAmountByMemberId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256 amount) {
        _checkJoinRound(round);
        return GroupActionJoin.joinedAmountByMemberId(_layout, tokenAddress, round, actionId, memberId);
    }

    function memberReward(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256 pendingAmount, uint256 mintedAmount, MemberRewardStatus status) {
        return GroupActionRewards.memberReward(
            _layout, MINT_ADDRESS, PHASE_ADDRESS, tokenAddress, round, actionId, memberId
        );
    }

    function _currentPhase() private view returns (uint256) {
        return IPhase(PHASE_ADDRESS).currentPhase();
    }

    function _mintRound() internal view override returns (uint256) {
        return GroupActionRoundAxis.mintRoundAtPhase(_currentPhase());
    }

    function _mintMemberRewards(
        address tokenAddress,
        uint256[] calldata rounds,
        uint256[] calldata actionIds,
        uint256 memberId
    ) internal override returns (uint256[] memory mintAmounts) {
        return GroupActionRewards.mintMemberRewards(
            _layout, MINT_ADDRESS, PHASE_ADDRESS, tokenAddress, rounds, actionIds, memberId
        );
    }

    function _mintMemberReward(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) internal override returns (uint256 mintAmount, uint256 burnAmount) {
        mintAmount = GroupActionRewards.mintMemberReward(
            _layout, MINT_ADDRESS, PHASE_ADDRESS, tokenAddress, round, actionId, memberId
        );
        burnAmount = 0;
    }
}
