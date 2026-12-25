// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

interface IGroupActionIndexes {
    function isGroupMember(
        uint256 groupId,
        uint256 memberId
    ) external view returns (bool);

    function currentGroupIds(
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

    function currentGroupIdsByMemberId(
        uint256 memberId,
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

    function currentTokenAddressesByGroupIdByMemberId(
        uint256 groupId,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (
            address[] memory tokenAddresses,
            uint256 totalCount
        );

    function currentMemberIds(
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

    function currentMemberIdsByGroupId(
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
}
