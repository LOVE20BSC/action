// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IActionParticipation} from "./IActionParticipation.sol";
import {IActionParticipationIndexes} from "./IActionParticipationIndexes.sol";
import {IGroupActionIndexes} from "./IGroupActionIndexes.sol";
import {IVerificationInfo} from "./IVerificationInfo.sol";

struct JoinInfo {
    uint256 joinedRound;
    uint256 groupId;
    uint256 providerId;
    uint256 ownAmount;
    uint256 providerAmount;
}

struct ProviderQuotaInfo {
    uint256 memberId;
    uint256 groupId;
    uint256 providerId;
    address quotaTokenAddress;
    uint256 quotaAmount;
    uint256 usedAmount;
    uint256 unusedAmount;
    // A zero community token address means the quota is unbound.
    address boundTokenAddress;
    uint256 boundActionId;
}

interface IGroupJoinEvents {
    event GroupJoinRegistered(
        address indexed tokenAddress,
        uint256 indexed actionId,
        address indexed executor,
        address joinTokenAddress,
        uint256 minJoinAmount,
        uint8 callbackFlags,
        uint256 createdPhase
    );
    event GroupJoinCallbackFailed(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed memberId,
        uint256 round,
        bytes4 callbackSelector,
        uint256 errorLength,
        bytes32 errorPrefix
    );
    event GroupActionJoined(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed memberId,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256 amount,
        string[] verificationValues
    );
    event GroupActionWithdrawn(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed memberId,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256 amount
    );
    event GroupActionExited(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed memberId,
        uint256 round,
        uint256 groupId
    );
    event GroupActionVerificationInfoUpdated(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed memberId,
        uint256 round,
        string[] verificationValues
    );
    event ProviderQuotaAdded(
        address indexed quotaTokenAddress,
        uint256 indexed groupId,
        uint256 indexed memberId,
        uint256 providerId,
        uint256 amount,
        uint256 quotaAmount
    );
    event ProviderQuotaRemoved(
        address indexed quotaTokenAddress,
        uint256 indexed groupId,
        uint256 indexed memberId,
        uint256 providerId,
        uint256 amount,
        uint256 quotaAmount
    );
    event ProviderQuotaRestored(
        address indexed quotaTokenAddress,
        uint256 indexed groupId,
        uint256 indexed memberId,
        uint256 providerId,
        uint256 amount
    );
}

interface IGroupJoinErrors {
    error ZeroJoinTokenAddress();
    error InvalidJoinTokenAddress(address joinTokenAddress);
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
    error InvalidGroupJoinCallbackFlags(uint8 callbackFlags);
    error InsufficientCallbackGas(
        uint256 requiredGas,
        uint256 availableGas
    );
    error NoVerificationFields(
        address tokenAddress,
        uint256 actionId
    );
    error VerificationValueEmpty(uint256 index);
    error VerificationValuesNotAllowedOnAppend();
    error InvalidGroupJoinExecutor(
        address tokenAddress,
        uint256 actionId,
        address executor
    );
    error InexactJoinTokenTransfer(
        uint256 expected,
        uint256 received
    );
    error ZeroParticipationAmount();
    error JoinNotOpen(
        address tokenAddress,
        uint256 actionId,
        uint256 currentPhase,
        uint256 createdPhase
    );
    error AlreadyInOtherGroup(
        uint256 memberId,
        uint256 existingGroupId,
        uint256 requestedGroupId
    );
    error NotJoined(
        address tokenAddress,
        uint256 actionId,
        uint256 memberId
    );
    error WithdrawAmountExceeded(
        uint256 amount,
        uint256 joined
    );
    error QuotaArrayLengthMismatch(
        uint256 memberIdsLength,
        uint256 amountsLength
    );
    error GroupOwnerExternalQuotaRejected(
        uint256 groupId,
        uint256 providerId
    );
    error QuotaMemberIsProvider(uint256 providerId);
    error QuotaMemberIsGroupOwner(uint256 groupId);
    error ProviderNotInGroup(
        uint256 groupId,
        uint256 providerId,
        uint256 memberId
    );
    error ProviderQuotaInUse(
        uint256 providerId,
        address boundTokenAddress,
        uint256 boundActionId
    );
    error ZeroGroupId();
    error ZeroQuotaTokenAddress();
    error InvalidQuotaTokenAddress(address quotaTokenAddress);
    error ZeroQuotaAmount(uint256 memberId);
    error QuotaNotGranted(
        uint256 groupId,
        uint256 providerId,
        uint256 memberId
    );
    error InsufficientProviderQuota(
        uint256 providerId,
        uint256 memberId,
        uint256 required,
        uint256 available
    );
    error ProviderSourceConflict(
        uint256 memberId,
        uint256 existingProviderId,
        uint256 requestedProviderId
    );
    error VerificationInfoLengthMismatch(
        uint256 expected,
        uint256 actual
    );
    error TooManyVerificationEntries(
        uint256 count,
        uint256 maxCount
    );
    error VerificationKeyEmpty(uint256 index);
    error DuplicateVerificationKey(
        uint256 index,
        uint256 previousIndex
    );
    error VerificationKeyTooLong(
        uint256 index,
        uint256 length,
        uint256 maxLength
    );
    error VerificationDescriptionTooLong(
        uint256 index,
        uint256 length,
        uint256 maxLength
    );
    error TooManyVerificationValues(
        uint256 count,
        uint256 maxCount
    );
    error VerificationValueTooLong(
        uint256 index,
        uint256 length,
        uint256 maxLength
    );
}

interface IGroupJoin is
    IGroupJoinEvents,
    IGroupJoinErrors,
    IVerificationInfo,
    IActionParticipation,
    IActionParticipationIndexes,
    IGroupActionIndexes
{
    function GROUP_MANAGER_ADDRESS() external view returns (address);
    function GROUP_MEMBER_RELATION_ADDRESS() external view returns (address);
    function MEMBER_NFT_ADDRESS() external view returns (address);
    function PHASE_ADDRESS() external view returns (address);
    function SUBMIT_ADDRESS() external view returns (address);

    // The minimum is fixed per action and applies to each positive funding balance separately.
    function registerAction(
        address tokenAddress,
        uint256 actionId,
        address participationTokenAddress,
        uint256 minimumJoinAmount,
        string[] calldata verificationKeys,
        string[] calldata verificationDescriptions,
        uint8 callbackFlags
    ) external;

    function minJoinAmount(address tokenAddress, uint256 actionId) external view returns (uint256 amount);

    function currentJoinRound() external view returns (uint256 round);

    function ownAmountByMemberId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId
    ) external view returns (uint256 amount);

    // One-based position in the group's forward roster for this round. Returns (0, 0) if absent.
    function memberPosition(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256 groupId, uint256 indexPlusOne);

    // Supply every configured value on first entry and re-entry. Appends require an empty array.
    function join(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 amount,
        uint256 providerId,
        string[] calldata verificationValues
    ) external;

    // Only a participating member's current NFT holder can replace all values for the join round.
    function updateVerificationInfo(
        address tokenAddress,
        uint256 actionId,
        uint256 memberId,
        string[] calldata verificationValues
    ) external;

    function withdraw(
        address tokenAddress,
        uint256 actionId,
        uint256 memberId,
        uint256 amount
    ) external;

    function withdrawProviderQuotas(
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata memberIds,
        uint256[] calldata amounts
    ) external;

    function joinInfo(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (JoinInfo memory info);

    function isJoined(
        address tokenAddress,
        uint256 actionId,
        uint256 memberId
    ) external view returns (bool joined);

    function joinedAmountByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (uint256 amount);

    // Only groups with a positive participation balance in this action and round.
    function groupIdsByActionId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (
            uint256[] memory groupIds,
            uint256 totalCount
        );

    function actionIdsByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount);

    // Each amount is the sum of the corresponding member's own and provider balances for this round.
    function memberAmountsByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory memberIds, uint256[] memory amounts, uint256 totalCount);

    function memberIdsByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (
            uint256[] memory memberIds,
            uint256 totalCount
        );

    function addProviderQuotas(
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata memberIds,
        uint256[] calldata amounts
    ) external;

    function removeProviderQuotas(
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata memberIds
    ) external;

    function providerQuota(
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256 memberId
    ) external view returns (ProviderQuotaInfo memory quota);

    function quotaTokenAddressesByMemberId(
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (address[] memory quotaTokenAddresses, uint256 totalCount);

    function quotaGroupIdsByMemberId(
        uint256 memberId,
        address quotaTokenAddress,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount);

    function providerQuotasByMemberId(
        uint256 memberId,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (ProviderQuotaInfo[] memory quotas, uint256 totalCount);

    function quotaTokenAddressesByProviderId(
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (address[] memory quotaTokenAddresses, uint256 totalCount);

    function quotaGroupIdsByProviderId(
        uint256 providerId,
        address quotaTokenAddress,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount);

    function providerQuotasByProviderId(
        uint256 providerId,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (ProviderQuotaInfo[] memory quotas, uint256 totalCount);
}
