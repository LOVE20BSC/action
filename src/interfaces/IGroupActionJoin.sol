// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IActionParticipation} from "./IActionParticipation.sol";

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

interface IGroupActionJoinEvents {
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

interface IGroupActionJoinErrors {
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

interface IGroupActionJoin is IGroupActionJoinEvents, IGroupActionJoinErrors, IActionParticipation {
    function join(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 amount,
        uint256 providerId,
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
    ) external view returns (uint256);

    function groupIdsByRound(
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

    function joinedActionIdsByGroupId(
        address tokenAddress,
        uint256 groupId,
        uint256 round,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount);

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

    function providerAttribution(
        uint256 groupId,
        uint256 memberId
    ) external view returns (uint256 providerId, uint256 phase);

    function groupIdsWithAttributionByProviderId(
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount);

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
            uint256[] memory phases,
            uint256 totalCount
        );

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
