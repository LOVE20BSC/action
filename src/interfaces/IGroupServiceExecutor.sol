// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IActionExecutor} from "./IActionExecutor.sol";
import {IGroupPartners} from "./IGroupPartners.sol";
import {IMemberRewardExecutor, MemberRewardStatus} from "./IMemberRewardExecutor.sol";

struct MemberRewardSummary {
    uint256 pendingAmount;
    uint256 mintedAmount;
    MemberRewardStatus status;
}

struct GroupServiceCreationParams {
    address actionTokenAddress;
    uint256 govRatioMultiplier;
    uint256 publicVerifierRatio;
    uint256[] providerIncentiveRatios;
}

struct ServiceActionInfo {
    address serviceTokenAddress;
    uint256 serviceActionId;
    uint256 rewardAmount;
}

interface IGroupServiceExecutorEvents {
    event ServiceActionCreated(
        address indexed tokenAddress,
        uint256 indexed actionId,
        address actionTokenAddress,
        uint256 govRatioMultiplier,
        uint256 publicVerifierRatio,
        uint256[] providerIncentiveRatios
    );
    event PartnerPaid(
        address indexed serviceTokenAddress,
        uint256 indexed serviceActionId,
        uint256 round,
        uint256 indexed groupId,
        address sourceTokenAddress,
        uint256 sourceActionId,
        uint256 partnerId,
        uint256 amount
    );
    event ProviderPaid(
        address indexed serviceTokenAddress,
        uint256 indexed serviceActionId,
        uint256 round,
        uint256 indexed groupId,
        address sourceTokenAddress,
        uint256 sourceActionId,
        uint256 providerId,
        uint256 amount
    );
    event ServiceOwnerRewardBurned(
        address indexed serviceTokenAddress,
        uint256 indexed serviceActionId,
        uint256 round,
        uint256 indexed groupId,
        uint256 amount
    );
    event ServiceRewardsDistributed(
        address indexed serviceTokenAddress,
        uint256 indexed serviceActionId,
        uint256 round,
        address indexed actionTokenAddress,
        uint256 memberId,
        uint256 verifierReward,
        uint256 ownerReward,
        uint256 ownerRemaining
    );
}

interface IGroupServiceExecutorErrors {
    error ZeroActionTokenAddress();
    error InvalidRatioForPublicVerifier(uint256 value);
    error TooManyProviderIncentiveRatios(
        uint256 count,
        uint256 maxCount
    );
    error ProviderIncentiveRatioExceeded(
        uint256 layer,
        uint256 ratio,
        uint256 maxRatio
    );
    error TotalProviderIncentiveRatioExceeded(
        uint256 totalRatio,
        uint256 maxTotalRatio
    );
    error ActionTokenNotLOVE20Token(address actionTokenAddress);
    error InvalidCreationDataLength(
        uint256 length,
        uint256 expectedLength
    );
    error UnexpectedVoteData();
    error GroupNotExist(uint256 groupId);
    error NotGroupOwner(uint256 groupId);
    error PartnerRewardAlreadyMinted(
        address serviceTokenAddress,
        uint256 serviceActionId,
        uint256 round,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 partnerId
    );
    error ZeroPartnerReward(
        uint256 sourceActionId,
        uint256 groupId,
        uint256 partnerId
    );
    error ProviderRewardAlreadyMinted(
        address serviceTokenAddress,
        uint256 serviceActionId,
        uint256 round,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 providerId
    );
    error ZeroProviderReward(
        uint256 sourceActionId,
        uint256 groupId,
        uint256 providerId
    );
    error ZeroOwnerRewardRemaining(uint256 groupId);
    error RewardArraysLengthMismatch(
        uint256 sourceActionIdsLength,
        uint256 groupIdsLength
    );
    error TooManyRewards(
        uint256 actual,
        uint256 limit
    );
}

interface IGroupServiceExecutor is
    IActionExecutor,
    IMemberRewardExecutor,
    IGroupPartners,
    IGroupServiceExecutorEvents,
    IGroupServiceExecutorErrors
{
    function GROUP_ACTION_EXECUTOR_ADDRESS() external view returns (address);
    function GROUP_MANAGER_ADDRESS() external view returns (address);
    function LAUNCH_ADDRESS() external view returns (address);
    function MAX_PROVIDER_LAYERS() external view returns (uint256);
    function currentVerifyRound() external view returns (uint256);

    function govRatioMultiplier(
        address serviceTokenAddress,
        uint256 serviceActionId
    ) external view returns (uint256);

    function actionTokenAddress(
        address serviceTokenAddress,
        uint256 serviceActionId
    ) external view returns (address);

    function votedServiceActionInfosByActionTokenAddress(
        address requestedActionTokenAddress,
        uint256 round,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (ServiceActionInfo[] memory infos, uint256 totalCount);

    function publicVerifierRatio(
        address serviceTokenAddress,
        uint256 serviceActionId
    ) external view returns (uint256);

    function providerIncentiveRatios(
        address serviceTokenAddress,
        uint256 serviceActionId
    ) external view returns (uint256[] memory ratios);

    function memberRewardDetail(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 memberId
    )
        external
        view
        returns (
            MemberRewardSummary memory verifierRewardSummary,
            MemberRewardSummary memory groupOwnerRewardSummary,
            MemberRewardSummary memory partnerRewardSummary,
            MemberRewardSummary memory providerRewardSummary,
            uint256 ownerBudgetAmount,
            uint256 ownerBudgetAmountBeforeCap
        );

    function groupOwnerReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 groupId
    ) external view returns (uint256 pendingAmount, uint256 mintedAmount, MemberRewardStatus status);

    function groupOwnerRewardBudget(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 groupId
    ) external view returns (uint256 ownerBudgetAmount, uint256 ownerBudgetAmountBeforeCap);

    function verifierReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 verifierId
    ) external view returns (uint256 pendingAmount, uint256 mintedAmount, MemberRewardStatus status);

    function mintGroupOwnerReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 groupId
    ) external returns (uint256 mintAmount);

    function mintVerifierReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 verifierId
    ) external returns (uint256 mintAmount);

    function partnerRewardBySourceActionIdByGroupId(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 partnerId
    ) external view returns (uint256 rewardAmount, bool isMinted);

    function mintPartnerRewardBySourceActionIdByGroupId(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 partnerId
    ) external returns (uint256 mintAmount);

    function partnerReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 partnerId
    ) external view returns (uint256 pendingAmount, uint256 mintedAmount, MemberRewardStatus status);

    function mintPartnerReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 partnerId
    ) external returns (uint256 mintAmount);

    function providerRewardBySourceActionIdByGroupId(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 providerId
    ) external view returns (uint256 rewardAmount, bool isMinted);

    function mintProviderRewardBySourceActionIdByGroupId(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 providerId
    ) external returns (uint256 mintAmount);

    function providerReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 providerId
    ) external view returns (uint256 pendingAmount, uint256 mintedAmount, MemberRewardStatus status);

    function mintProviderReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 providerId
    ) external returns (uint256 mintAmount);

    function groupIdsWithProviderRewardByProviderId(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount);

    function actionIdsWithProviderRewardByGroupIdByProviderId(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 groupId,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount);

    function groupIdsWithPartnerRewardByPartnerId(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 partnerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount);

    function actionIdsWithPartnerRewardByGroupIdByPartnerId(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 groupId,
        uint256 partnerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount);

    function mintProviderRewards(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 providerId,
        uint256[] calldata sourceActionIds,
        uint256[] calldata groupIds
    ) external returns (uint256[] memory mintAmounts);

    function mintPartnerRewards(
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId,
        uint256 partnerId,
        uint256[] calldata sourceActionIds,
        uint256[] calldata groupIds
    ) external returns (uint256[] memory mintAmounts);

}
