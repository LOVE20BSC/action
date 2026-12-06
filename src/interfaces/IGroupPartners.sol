// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

interface IGroupPartnersEvents {
    event PartnersChanged(
        address indexed sourceTokenAddress,
        uint256 indexed sourceActionId,
        uint256 round,
        uint256 indexed groupId,
        uint256[] partnerIds,
        uint256[] ratios,
        string[] remarks,
        uint256[] prevPartnerIds,
        uint256[] prevRatios,
        string[] prevRemarks
    );
}

interface IGroupPartnersErrors {
    error DistributionOverflow(
        uint256 configured,
        uint256 limit
    );
    error UnknownSourceAction(
        address sourceTokenAddress,
        uint256 sourceActionId
    );
    error TooManyPartners(
        uint256 count,
        uint256 maxCount
    );
    error PartnerActionsLimitExceeded(
        address sourceTokenAddress,
        uint256 groupId,
        uint256 actual,
        uint256 limit
    );
    error ZeroPartnerRatio(uint256 partnerId);
    error PartnerArrayLengthMismatch(
        uint256 partnerIdsLength,
        uint256 ratiosLength,
        uint256 remarksLength
    );
    error DuplicateMemberId(uint256 memberId);
    error PartnerIsGroupId(
        uint256 groupId,
        uint256 partnerId
    );
    error RemarkTooLong(
        uint256 index,
        uint256 length,
        uint256 maxLength
    );
}

interface IGroupPartners is IGroupPartnersEvents, IGroupPartnersErrors {
    function PRECISION() external view returns (uint256);
    function MAX_PARTNERS_PER_ACTION() external view returns (uint256);
    function MAX_PARTNER_ACTIONS_PER_TOKEN_GROUP() external view returns (uint256);

    function setPartners(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256[] calldata partnerIds,
        uint256[] calldata ratios,
        string[] calldata remarks
    ) external;

    function partners(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (uint256[] memory partnerIds, uint256[] memory ratios, string[] memory remarks);

    function partnerRatio(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 partnerId
    ) external view returns (uint256 ratio);

    function actionIdsWithPartners(
        address tokenAddress,
        uint256 groupId,
        uint256 round,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount);

    function groupIdsByPartnerId(
        address tokenAddress,
        uint256 partnerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount);

    function actionIdsByGroupIdByPartnerId(
        address tokenAddress,
        uint256 groupId,
        uint256 partnerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount);
}
