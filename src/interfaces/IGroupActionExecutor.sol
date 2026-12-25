// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IGroupJoinExecutor, IGroupJoinCallback, IGroupWithdrawCallback} from "./IGroupJoinExecutor.sol";
import {IGroupActionVerify} from "./IGroupActionVerify.sol";
import {IActionExecutor} from "./IActionExecutor.sol";
import {IMemberRewardExecutor} from "./IMemberRewardExecutor.sol";
import {IGroupManagerExecutor} from "./IGroupManagerExecutor.sol";

struct GroupActionCreationParams {
    address joinTokenAddress;
    uint256 activationStakeAmount;
    uint256 minJoinAmount;
    uint256 maxJoinAmountRatio;
    uint256 verifierStakeAmount;
    uint256 verifierPunishmentRatio;
    uint256 providerTraceDepth;
    string[] verificationKeys;
    string[] verificationDescriptions;
}

interface IGroupActionExecutorEvents {
    event GroupActionCreated(
        address indexed tokenAddress,
        uint256 indexed actionId,
        address joinTokenAddress,
        uint256 activationStakeAmount,
        uint256 minJoinAmount,
        uint256 maxJoinAmountRatio,
        uint256 verifierStakeAmount,
        uint256 verifierPunishmentRatio,
        uint256 providerTraceDepth,
        string[] verificationKeys,
        string[] verificationDescriptions
    );
    event GroupActionRewardStatsPrepared(
        address indexed tokenAddress,
        uint256 indexed groupId,
        uint256 indexed round,
        uint256 providerId,
        uint256 processedActionCount,
        uint256 totalActionCount
    );
}

interface IGroupActionExecutorErrors {
    error ZeroMinJoinAmount();
    error ActionMaxJoinAmountExceeded(
        uint256 memberId,
        uint256 actual,
        uint256 limit
    );
    error BelowMinJoinAmount(
        uint256 actual,
        uint256 minAmount
    );
    error WithdrawBelowMinJoinAmount(
        uint256 actual,
        uint256 minAmount
    );
    error InvalidMaxJoinAmountRatio(uint256 value);
    error InvalidVerifierPunishmentRatio(uint256 value);
    error ProviderTraceDepthExceeded(
        uint256 traceDepth,
        uint256 maxTraceDepth
    );
    error InvalidGroupActionCreationData(uint256 length);
    error InvalidVoteDataLength(
        uint256 length,
        uint256 expectedLength
    );
    error DescriptionTooLong(
        uint256 length,
        uint256 maxLength
    );
}

interface IGroupActionExecutor is
    IGroupJoinExecutor,
    IGroupActionVerify,
    IGroupJoinCallback,
    IGroupWithdrawCallback,
    IActionExecutor,
    IMemberRewardExecutor,
    IGroupManagerExecutor,
    IGroupActionExecutorEvents,
    IGroupActionExecutorErrors
{
    function GROUP_MANAGER_ADDRESS() external view returns (address);

    function GROUP_MEMBER_RELATION_ADDRESS() external view returns (address);

    function decodeCreationParams(bytes calldata creationData)
        external
        pure
        returns (GroupActionCreationParams memory params);

    function isGroupMember(uint256 groupId, uint256 memberId) external view returns (bool);
    function isJoined(address tokenAddress, uint256 actionId, uint256 memberId) external view returns (bool joined);
    function joinTokenAddress(address tokenAddress, uint256 actionId) external view returns (address joinedTokenAddress);
    function minJoinAmount(address tokenAddress, uint256 actionId) external view returns (uint256);
    function maxJoinAmount(address tokenAddress, uint256 actionId) external view returns (uint256);
    function maxJoinAmountRatio(address tokenAddress, uint256 actionId) external view returns (uint256);

    function requiredVerifierStake(address tokenAddress, uint256 actionId) external view returns (uint256);

    function verifierPunishmentRatio(address tokenAddress, uint256 actionId) external view returns (uint256);

    function MAX_PROVIDER_LAYERS() external view returns (uint256);

    function providerTraceDepth(address tokenAddress, uint256 actionId) external view returns (uint256);

    function currentVerifyRound() external view returns (uint256);

    function generatedActionRewardByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (uint256);

    function generatedActionReward(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (uint256);

    function providerGeneratedActionRewardsByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId
    ) external view returns (uint256 traceDepth, uint256[] memory rewardsByLayer);

    function providerGeneratedActionRewardByGroupIdByLayer(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 attributedRewardAmount);

    function providerGeneratedActionRewardsByGroupIdByLayers(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata layers
    ) external view returns (uint256[] memory rewardAmounts);

    function totalGeneratedActionReward(
        address tokenAddress,
        uint256 round
    ) external view returns (uint256);

    function totalGeneratedActionRewardByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 groupId
    ) external view returns (uint256 rewardAmount);

    function totalProviderGeneratedActionRewardsByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId
    ) external view returns (uint256[] memory rewardsByLayer);

    function totalProviderGeneratedActionRewardByGroupIdByLayer(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 attributedRewardAmount);

    function totalProviderGeneratedActionRewardsByGroupIdByLayers(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata layers
    ) external view returns (uint256[] memory rewardAmounts);

    function prepareGeneratedGroupActionRewardStats(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256 maxActions
    ) external returns (uint256 processedActionCount, uint256 totalActionCount);

    function totalGeneratedActionRewardByProviderIdByLayer(
        address tokenAddress,
        uint256 round,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 attributedRewardAmount);

    function totalGeneratedActionRewardByVerifierId(
        address tokenAddress,
        uint256 round,
        uint256 verifierId
    ) external view returns (uint256);

    function actionIdsWithGeneratedActionReward(
        address tokenAddress,
        uint256 round,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount);

    function providerIdsWithPositiveScoreByActionIdByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory providerIds, uint256 totalCount);
}
