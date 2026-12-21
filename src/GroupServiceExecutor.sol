// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupServiceStorage} from "./GroupServiceStorage.sol";
import {MAX_PROVIDER_LAYERS as PROVIDER_LAYER_LIMIT} from "./ProviderIncentives.sol";
import {GroupServicePartners} from "./GroupServicePartners.sol";
import {GroupServiceMemberRewards} from "./GroupServiceMemberRewards.sol";
import {GroupActionRoundAxis} from "./GroupActionRoundAxis.sol";
import {ExecutorBase} from "./ExecutorBase.sol";
import {MemberOwner} from "./MemberOwner.sol";
import {ProposalReward} from "./ProposalReward.sol";
import {RewardRoundWindow} from "./RewardRoundWindow.sol";
import {
    IGroupServiceExecutor,
    GroupServiceCreationParams,
    MemberRewardSummary,
    ServiceActionInfo
} from "./interfaces/IGroupServiceExecutor.sol";
import {MemberRewardStatus} from "./interfaces/IMemberRewardExecutor.sol";
import {IGroupActionExecutor} from "./interfaces/IGroupActionExecutor.sol";
import {ILaunch} from "@core/interfaces/ILaunch.sol";
import {IPhase} from "@core/interfaces/IPhase.sol";
import {IStake} from "@core/interfaces/IStake.sol";
import {Pagination} from "@libs/Pagination.sol";

contract GroupServiceExecutor is IGroupServiceExecutor, ExecutorBase {
    uint256 public constant PRECISION = GroupServiceStorage.PRECISION;
    uint256 public constant MAX_PARTNERS_PER_ACTION = GroupServiceStorage.MAX_PARTNERS_PER_ACTION;
    uint256 public constant MAX_PARTNER_ACTIONS_PER_TOKEN_GROUP = GroupServiceStorage.MAX_PARTNER_ACTIONS_PER_TOKEN_GROUP;
    uint256 public constant MAX_PROVIDER_LAYERS = PROVIDER_LAYER_LIMIT;

    uint256 private constant CREATION_DATA_MIN_BYTES = 192;

    GroupServiceStorage.Layout internal _layout;

    address public immutable GROUP_ACTION_EXECUTOR_ADDRESS;
    address public immutable GROUP_MANAGER_ADDRESS;
    address public immutable override LAUNCH_ADDRESS;

    modifier onlyGroupOwner(uint256 groupId) {
        address owner = MemberOwner.ownerOrZero(MEMBER_NFT_ADDRESS, groupId);
        if (owner == address(0)) {
            revert GroupNotExist(groupId);
        }
        if (owner != msg.sender) {
            revert NotGroupOwner(groupId);
        }
        _;
    }

    // forge-lint: disable-next-item(missing-zero-check)
    constructor(address groupActionExecutorAddress)
        ExecutorBase(IGroupActionExecutor(groupActionExecutorAddress).MINT_ADDRESS())
    {
        GROUP_ACTION_EXECUTOR_ADDRESS = groupActionExecutorAddress;
        LAUNCH_ADDRESS = IStake(STAKE_ADDRESS).LAUNCH_ADDRESS();
        GROUP_MANAGER_ADDRESS = IGroupActionExecutor(groupActionExecutorAddress).GROUP_MANAGER_ADDRESS();
    }

    function _protocol() internal view returns (GroupServiceStorage.Protocol memory protocol) {
        protocol.memberNFTAddress = MEMBER_NFT_ADDRESS;
        protocol.groupActionExecutorAddress = GROUP_ACTION_EXECUTOR_ADDRESS;
        protocol.mintAddress = MINT_ADDRESS;
        protocol.stakeAddress = STAKE_ADDRESS;
    }

    function currentVerifyRound() public view returns (uint256) {
        return GroupActionRoundAxis.currentVerifyRound(PHASE_ADDRESS);
    }

    function govRatioMultiplier(
        address serviceTokenAddress,
        uint256 serviceActionId
    ) external view returns (uint256) {
        return _layout.govRatioMultiplierByActionId[serviceTokenAddress][serviceActionId];
    }

    function actionTokenAddress(
        address serviceTokenAddress,
        uint256 serviceActionId
    ) external view returns (address) {
        return _layout.actionTokenAddressByActionId[serviceTokenAddress][serviceActionId];
    }

    function votedServiceActionInfosByActionTokenAddress(
        address requestedActionTokenAddress,
        uint256 round,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (ServiceActionInfo[] memory infos, uint256 totalCount) {
        GroupServiceStorage.VotedServiceAction[] storage actions =
            _layout.votedServiceActionsByActionTokenAddress[requestedActionTokenAddress][round];
        totalCount = actions.length;
        infos = new ServiceActionInfo[](Pagination.pageCount(totalCount, offset, limit));
        for (uint256 i = 0; i < infos.length; ++i) {
            GroupServiceStorage.VotedServiceAction memory action =
                actions[Pagination.pageIndex(totalCount, offset, i, reverse)];
            (uint256 rewardAmount,) = _proposalReward(action.serviceTokenAddress, round, action.serviceActionId);
            infos[i] = ServiceActionInfo({
                serviceTokenAddress: action.serviceTokenAddress,
                serviceActionId: action.serviceActionId,
                rewardAmount: rewardAmount
            });
        }
    }

    function publicVerifierRatio(
        address serviceTokenAddress,
        uint256 serviceActionId
    ) external view returns (uint256) {
        return _layout.publicVerifierRatioByActionId[serviceTokenAddress][serviceActionId];
    }

    function providerIncentiveRatios(
        address serviceTokenAddress,
        uint256 serviceActionId
    ) external view returns (uint256[] memory) {
        return _layout.providerIncentiveRatiosByActionId[serviceTokenAddress][serviceActionId];
    }

    function partnerRewardBySourceActionIdByGroupId(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 partnerId
    ) external view returns (uint256 rewardAmount, bool isMinted) {
        return GroupServiceMemberRewards.partnerRewardForSource(
            _layout,
            _protocol(),
            GroupServiceStorage.MemberRewardKey(serviceTokenAddress, round, serviceActionId, partnerId),
            sourceActionId,
            groupId,
            _mintRound()
        );
    }

    function providerRewardBySourceActionIdByGroupId(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 providerId
    ) external view returns (uint256 rewardAmount, bool isMinted) {
        return GroupServiceMemberRewards.providerRewardForSource(
            _layout,
            _protocol(),
            GroupServiceStorage.MemberRewardKey(serviceTokenAddress, round, serviceActionId, providerId),
            sourceActionId,
            groupId,
            _mintRound()
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function mintPartnerRewardBySourceActionIdByGroupId(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 partnerId
    ) external nonReentrant onlyMemberOwner(partnerId) returns (uint256 mintAmount) {
        return GroupServiceMemberRewards.mintPartnerRewardForSource(
            _layout,
            _protocol(),
            GroupServiceStorage.MemberRewardKey(serviceTokenAddress, round, serviceActionId, partnerId),
            sourceActionId,
            groupId,
            _mintRound()
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function mintProviderRewardBySourceActionIdByGroupId(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 providerId
    ) external nonReentrant onlyMemberOwner(providerId) returns (uint256 mintAmount) {
        return GroupServiceMemberRewards.mintProviderRewardForSource(
            _layout,
            _protocol(),
            GroupServiceStorage.MemberRewardKey(serviceTokenAddress, round, serviceActionId, providerId),
            sourceActionId,
            groupId,
            _mintRound()
        );
    }

    function partnerReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 partnerId
    ) external view returns (uint256 pendingAmount, uint256 mintedAmount, MemberRewardStatus status) {
        MemberRewardSummary memory reward = GroupServiceMemberRewards.partnerReward(
            _layout,
            _protocol(),
            GroupServiceStorage.MemberRewardKey(serviceTokenAddress, round, serviceActionId, partnerId),
            _mintRound()
        );
        return (reward.pendingAmount, reward.mintedAmount, reward.status);
    }

    function providerReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 providerId
    ) external view returns (uint256 pendingAmount, uint256 mintedAmount, MemberRewardStatus status) {
        MemberRewardSummary memory reward = GroupServiceMemberRewards.providerReward(
            _layout,
            _protocol(),
            GroupServiceStorage.MemberRewardKey(serviceTokenAddress, round, serviceActionId, providerId),
            _mintRound()
        );
        return (reward.pendingAmount, reward.mintedAmount, reward.status);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function mintPartnerReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 partnerId
    ) external nonReentrant onlyMemberOwner(partnerId) returns (uint256 mintAmount) {
        return GroupServiceMemberRewards.mintPartnerReward(
            _layout,
            _protocol(),
            GroupServiceStorage.MemberRewardKey(serviceTokenAddress, round, serviceActionId, partnerId),
            PHASE_ADDRESS
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function mintProviderReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 providerId
    ) external nonReentrant onlyMemberOwner(providerId) returns (uint256 mintAmount) {
        return GroupServiceMemberRewards.mintProviderReward(
            _layout,
            _protocol(),
            GroupServiceStorage.MemberRewardKey(serviceTokenAddress, round, serviceActionId, providerId),
            PHASE_ADDRESS
        );
    }

    function groupIdsWithProviderRewardByProviderId(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        address sourceTokenAddress =
            GroupServiceStorage.sourceTokenAddressForRound(_layout, serviceTokenAddress, round, serviceActionId);
        if (sourceTokenAddress == address(0)) return (new uint256[](0), 0);
        return IGroupActionExecutor(GROUP_ACTION_EXECUTOR_ADDRESS).groupIdsWithProviderRewardByProviderId(
            sourceTokenAddress, round, providerId, offset, limit, reverse
        );
    }

    function actionIdsWithProviderRewardByGroupIdByProviderId(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 groupId,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        address sourceTokenAddress =
            GroupServiceStorage.sourceTokenAddressForRound(_layout, serviceTokenAddress, round, serviceActionId);
        if (sourceTokenAddress == address(0)) return (new uint256[](0), 0);
        return IGroupActionExecutor(GROUP_ACTION_EXECUTOR_ADDRESS).actionIdsWithProviderRewardByGroupIdByProviderId(
            sourceTokenAddress, round, groupId, providerId, offset, limit, reverse
        );
    }

    function groupIdsWithPartnerRewardByPartnerId(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 partnerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        address sourceTokenAddress =
            GroupServiceStorage.sourceTokenAddressForRound(_layout, serviceTokenAddress, round, serviceActionId);
        if (sourceTokenAddress == address(0)) return (new uint256[](0), 0);
        return GroupServicePartners.groupIdsByPartnerId(
            _layout, sourceTokenAddress, round, partnerId, offset, limit, reverse
        );
    }

    function actionIdsWithPartnerRewardByGroupIdByPartnerId(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 groupId,
        uint256 partnerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        address sourceTokenAddress =
            GroupServiceStorage.sourceTokenAddressForRound(_layout, serviceTokenAddress, round, serviceActionId);
        if (sourceTokenAddress == address(0)) return (new uint256[](0), 0);
        return GroupServicePartners.actionIdsByGroupIdByPartnerId(
            _layout, sourceTokenAddress, round, groupId, partnerId, offset, limit, reverse
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function mintProviderRewards(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 providerId,
        uint256[] calldata sourceActionIds,
        uint256[] calldata groupIds
    ) external nonReentrant onlyMemberOwner(providerId) returns (uint256[] memory mintAmounts) {
        _checkSourceRewardBatchLength(sourceActionIds.length, groupIds.length);
        return GroupServiceMemberRewards.mintProviderRewards(
            _layout,
            _protocol(),
            GroupServiceStorage.MemberRewardKey(serviceTokenAddress, round, serviceActionId, providerId),
            sourceActionIds,
            groupIds,
            _mintRound()
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function mintPartnerRewards(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 partnerId,
        uint256[] calldata sourceActionIds,
        uint256[] calldata groupIds
    ) external nonReentrant onlyMemberOwner(partnerId) returns (uint256[] memory mintAmounts) {
        _checkSourceRewardBatchLength(sourceActionIds.length, groupIds.length);
        return GroupServiceMemberRewards.mintPartnerRewards(
            _layout,
            _protocol(),
            GroupServiceStorage.MemberRewardKey(serviceTokenAddress, round, serviceActionId, partnerId),
            sourceActionIds,
            groupIds,
            _mintRound()
        );
    }

    function groupOwnerReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 groupId
    ) external view returns (uint256 pendingAmount, uint256 mintedAmount, MemberRewardStatus status) {
        if (!_isSettleableRound(serviceTokenAddress, round, serviceActionId)) {
            return (0, 0, MemberRewardStatus.Unavailable);
        }
        return GroupServiceMemberRewards.groupOwnerReward(
            _layout,
            _protocol(),
            GroupServiceStorage.MemberRewardKey(serviceTokenAddress, round, serviceActionId, groupId)
        );
    }

    function groupOwnerRewardBudget(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 groupId
    ) external view returns (uint256 ownerBudgetAmount, uint256 ownerBudgetAmountBeforeCap) {
        if (!_isSettleableRound(serviceTokenAddress, round, serviceActionId)) return (0, 0);
        return GroupServiceMemberRewards.groupOwnerRewardBudget(
            _layout,
            _protocol(),
            GroupServiceStorage.MemberRewardKey(serviceTokenAddress, round, serviceActionId, groupId)
        );
    }

    function verifierReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 verifierId
    ) external view returns (uint256 pendingAmount, uint256 mintedAmount, MemberRewardStatus status) {
        if (!_isSettleableRound(serviceTokenAddress, round, serviceActionId)) {
            return (0, 0, MemberRewardStatus.Unavailable);
        }
        return GroupServiceMemberRewards.verifierReward(
            _layout,
            _protocol(),
            GroupServiceStorage.MemberRewardKey(serviceTokenAddress, round, serviceActionId, verifierId)
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function mintGroupOwnerReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 groupId
    ) external nonReentrant onlyMemberOwner(groupId) returns (uint256 mintAmount) {
        return GroupServiceMemberRewards.mintGroupOwnerReward(
            _layout,
            _protocol(),
            GroupServiceStorage.MemberRewardKey(serviceTokenAddress, round, serviceActionId, groupId),
            PHASE_ADDRESS
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function mintVerifierReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 verifierId
    ) external nonReentrant onlyMemberOwner(verifierId) returns (uint256 mintAmount) {
        return GroupServiceMemberRewards.mintVerifierReward(
            _layout,
            _protocol(),
            GroupServiceStorage.MemberRewardKey(serviceTokenAddress, round, serviceActionId, verifierId),
            PHASE_ADDRESS
        );
    }

    function memberRewardDetail(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 memberId
    ) external view returns (
        MemberRewardSummary memory verifierRewardSummary,
        MemberRewardSummary memory groupOwnerRewardSummary,
        MemberRewardSummary memory partnerRewardSummary,
        MemberRewardSummary memory providerRewardSummary,
        uint256 ownerBudgetAmount,
        uint256 ownerBudgetAmountBeforeCap
    ) {
        GroupServiceMemberRewards.MemberRewardDetails memory details =
            _memberDetails(GroupServiceStorage.MemberRewardKey(serviceTokenAddress, round, serviceActionId, memberId));
        return (
            details.verifier,
            details.groupOwner,
            details.partner,
            details.provider,
            details.ownerBudgetAmount,
            details.ownerBudgetAmountBeforeCap
        );
    }

    function memberReward(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256 pendingAmount, uint256 mintedAmount, MemberRewardStatus status) {
        GroupServiceMemberRewards.MemberRewardDetails memory details =
            _memberDetails(GroupServiceStorage.MemberRewardKey(tokenAddress, round, actionId, memberId));
        pendingAmount = details.groupOwner.pendingAmount + details.verifier.pendingAmount
            + details.partner.pendingAmount + details.provider.pendingAmount;
        mintedAmount = details.groupOwner.mintedAmount + details.verifier.mintedAmount
            + details.partner.mintedAmount + details.provider.mintedAmount;
        bool hasPending = pendingAmount != 0 || details.groupOwner.status == MemberRewardStatus.Pending;
        bool hasSettled = mintedAmount != 0 || details.groupOwner.status == MemberRewardStatus.Settled;
        status = _status(hasPending, hasSettled);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function setPartners(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256[] calldata partnerIds,
        uint256[] calldata ratios
    ) external onlyGroupOwner(groupId) {
        GroupServicePartners.setPartners(
            _layout,
            _protocol(),
            tokenAddress,
            currentVerifyRound(),
            actionId,
            groupId,
            partnerIds,
            ratios
        );
    }

    function partners(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    )
        external
        view
        returns (uint256[] memory partnerIds, uint256[] memory ratios)
    {
        return GroupServicePartners.partners(_layout, tokenAddress, round, actionId, groupId);
    }

    function partnerRatio(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 partnerId
    ) external view returns (uint256 ratio) {
        return GroupServicePartners.partnerRatio(_layout, tokenAddress, round, actionId, groupId, partnerId);
    }

    function actionIdsWithPartners(
        address tokenAddress,
        uint256 groupId,
        uint256 round,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        return GroupServicePartners.actionIdsWithPartners(
            _layout, tokenAddress, groupId, round, offset, limit, reverse
        );
    }

    function groupIdsByPartnerId(
        address tokenAddress,
        uint256 partnerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return GroupServicePartners.groupIdsByPartnerId(
            _layout, tokenAddress, currentVerifyRound(), partnerId, offset, limit, reverse
        );
    }

    function actionIdsByGroupIdByPartnerId(
        address tokenAddress,
        uint256 groupId,
        uint256 partnerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        return GroupServicePartners.actionIdsByGroupIdByPartnerId(
            _layout, tokenAddress, currentVerifyRound(), groupId, partnerId, offset, limit, reverse
        );
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _checkProviderIncentiveRatios(uint256[] memory ratios) private pure {
        if (ratios.length > MAX_PROVIDER_LAYERS) {
            revert TooManyProviderIncentiveRatios(ratios.length, MAX_PROVIDER_LAYERS);
        }
        uint256 totalRatio = 0;
        for (uint256 layer = 0; layer < ratios.length; ++layer) {
            uint256 ratio = ratios[layer];
            if (ratio > PRECISION) revert ProviderIncentiveRatioExceeded(layer, ratio, PRECISION);
            totalRatio += ratio;
        }
        if (totalRatio > PRECISION) revert TotalProviderIncentiveRatioExceeded(totalRatio, PRECISION);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function onProposalCreated(
        address tokenAddress,
        uint256 proposalId,
        bytes calldata creationData
    ) external override onlySubmit {
        uint256 serviceActionId = proposalId;
        if (_layout.actionTokenAddressByActionId[tokenAddress][serviceActionId] != address(0)) {
            revert AlreadyCreated(tokenAddress, serviceActionId);
        }
        if (creationData.length < CREATION_DATA_MIN_BYTES) {
            revert InvalidCreationDataLength(creationData.length, CREATION_DATA_MIN_BYTES);
        }
        GroupServiceCreationParams memory params = abi.decode(creationData, (GroupServiceCreationParams));
        if (params.actionTokenAddress == address(0)) {
            revert ZeroActionTokenAddress();
        }
        if (params.publicVerifierRatio == 0 || params.publicVerifierRatio >= PRECISION) {
            revert InvalidRatioForPublicVerifier(params.publicVerifierRatio);
        }
        _checkProviderIncentiveRatios(params.providerIncentiveRatios);
        if (!ILaunch(LAUNCH_ADDRESS).isLOVE20Token(params.actionTokenAddress)) {
            revert ActionTokenNotLOVE20Token(params.actionTokenAddress);
        }

        _layout.actionTokenAddressByActionId[tokenAddress][serviceActionId] = params.actionTokenAddress;
        _layout.govRatioMultiplierByActionId[tokenAddress][serviceActionId] = params.govRatioMultiplier;
        _layout.publicVerifierRatioByActionId[tokenAddress][serviceActionId] = params.publicVerifierRatio;
        _layout.providerIncentiveRatiosByActionId[tokenAddress][serviceActionId] = params.providerIncentiveRatios;
        _layout.createdRoundByActionId[tokenAddress][serviceActionId] = IPhase(PHASE_ADDRESS).currentPhase();

        emit ServiceActionCreated({
            tokenAddress: tokenAddress,
            actionId: serviceActionId,
            actionTokenAddress: params.actionTokenAddress,
            govRatioMultiplier: params.govRatioMultiplier,
            publicVerifierRatio: params.publicVerifierRatio,
            providerIncentiveRatios: params.providerIncentiveRatios
        });
    }

    function onProposalVoted(
        address tokenAddress,
        uint256 round,
        uint256 proposalId,
        uint256 voterId,
        uint256 voteAmount,
        bytes calldata voteData
    ) external virtual override onlyVote {
        (voterId);
        if (voteData.length != 0) revert UnexpectedVoteData();
        if (voteAmount == 0) return;

        if (round <= _layout.lastVotedRoundByActionId[tokenAddress][proposalId]) return;

        address sourceTokenAddress =
            GroupServiceStorage.sourceTokenAddressForRound(_layout, tokenAddress, round, proposalId);
        if (sourceTokenAddress == address(0)) return;

        _layout.lastVotedRoundByActionId[tokenAddress][proposalId] = round;
        _layout.votedServiceActionsByActionTokenAddress[sourceTokenAddress][round].push(
            GroupServiceStorage.VotedServiceAction({
                serviceTokenAddress: tokenAddress,
                serviceActionId: proposalId
            })
        );
    }

    function _memberDetails(
        GroupServiceStorage.MemberRewardKey memory key
    ) private view returns (GroupServiceMemberRewards.MemberRewardDetails memory details) {
        if (!_isSettleableRound(key.tokenAddress, key.round, key.actionId)) return details;
        return GroupServiceMemberRewards.memberRewardDetail(_layout, _protocol(), key);
    }

    function _status(
        bool hasPending,
        bool hasSettled
    ) private pure returns (MemberRewardStatus) {
        if (hasPending) return MemberRewardStatus.Pending;
        return hasSettled ? MemberRewardStatus.Settled : MemberRewardStatus.Unavailable;
    }

    function _isSettleableRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) internal view returns (bool) {
        uint256 createdRound = _layout.createdRoundByActionId[tokenAddress][actionId];
        if (!RewardRoundWindow.isActionCreatedAtRound(round, createdRound)) return false;
        return RewardRoundWindow.isMintWindowOpen(round, _mintRound());
    }

    function _mintRound() internal view override returns (uint256) {
        return GroupActionRoundAxis.mintRound(PHASE_ADDRESS);
    }

    function cancelProposalReward(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external override {
        _checkMintWindow(
            tokenAddress,
            round,
            actionId,
            _layout.createdRoundByActionId[tokenAddress][actionId]
        );
        address sourceTokenAddress = GroupServiceStorage.sourceTokenAddressForRound(
            _layout,
            tokenAddress,
            round,
            actionId
        );
        if (
            IGroupActionExecutor(GROUP_ACTION_EXECUTOR_ADDRESS)
                .totalGeneratedActionReward(sourceTokenAddress, round) != 0
        ) {
            revert ProposalRewardStillClaimable(tokenAddress, round, actionId);
        }
        ProposalReward.cancel(MINT_ADDRESS, tokenAddress, round, actionId);
    }

    function _checkSourceRewardBatchLength(
        uint256 actionCount,
        uint256 groupCount
    ) private pure {
        if (actionCount != groupCount) revert RewardArraysLengthMismatch(actionCount, groupCount);
        uint256 limit = GroupServiceStorage.MAX_REWARDS_PER_BATCH;
        if (actionCount > limit) revert TooManyRewards(actionCount, limit);
    }

    function _mintMemberRewards(
        address tokenAddress,
        uint256[] calldata rounds,
        uint256[] calldata actionIds,
        uint256 memberId
    ) internal override returns (uint256[] memory mintAmounts) {
        GroupServiceMemberRewards.MemberRewardBatch memory batch = GroupServiceMemberRewards.MemberRewardBatch({
            tokenAddress: tokenAddress, memberId: memberId, rounds: rounds, actionIds: actionIds
        });
        return GroupServiceMemberRewards.mintMemberRewards(_layout, _protocol(), batch, PHASE_ADDRESS);
    }

    function _mintMemberReward(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) internal override returns (uint256 mintAmount, uint256 burnAmount) {
        return GroupServiceMemberRewards.mintMemberReward(
            _layout, _protocol(), GroupServiceStorage.MemberRewardKey(tokenAddress, round, actionId, memberId), PHASE_ADDRESS
        );
    }
}
