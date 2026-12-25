// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IGroupJoinExecutorErrors} from "./IGroupJoinExecutor.sol";

interface IGroupMemberRelationEvents {
    event ParentSet(
        uint256 indexed groupId,
        uint256 indexed memberId,
        uint256 indexed parentId,
        uint256 phase
    );
}

interface IGroupMemberRelationErrors is IGroupJoinExecutorErrors {
    error GroupNotExist(uint256 groupId);
    error GroupOwnerParentAssignmentRejected(uint256 groupId);
    error ZeroParentId();
    error MemberSelfParentAssignmentRejected(uint256 memberId);
    error ParentNotInGroup(
        uint256 groupId,
        uint256 parentId
    );
}

interface IGroupMemberRelation is IGroupMemberRelationErrors, IGroupMemberRelationEvents {
    function GROUP_JOIN_ADDRESS() external view returns (address);

    function GROUP_MANAGER_ADDRESS() external view returns (address);

    function MEMBER_NFT_ADDRESS() external view returns (address);

    function PHASE_ADDRESS() external view returns (address);

    function setParent(uint256 groupId, uint256 memberId, uint256 requestedParentId) external;

    function parentId(
        uint256 groupId,
        uint256 memberId
    ) external view returns (uint256 parentId, uint256 phase);

    function parentPath(
        uint256 groupId,
        uint256 memberId,
        uint256 maxDepth
    )
        external
        view
        returns (uint256[] memory parentIds, uint256[] memory phases, uint256 count);

    function hasRelation(uint256 groupId, uint256 memberId) external view returns (bool);

    function groupIdsWithParentByMemberId(
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount);

    function groupIdsWithChildrenByParentId(
        uint256 requestedParentId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (uint256[] memory groupIds, uint256 totalCount);

    function memberIdsByParentId(
        uint256 groupId,
        uint256 requestedParentId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (uint256[] memory memberIds, uint256[] memory phases, uint256 totalCount);
}
