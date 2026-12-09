// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

interface IGroupMemberRelationEvents {
    event ParentSet(
        uint256 indexed groupId,
        uint256 indexed memberId,
        uint256 indexed parentId,
        uint256 joinRound,
        address executor
    );
}

interface IGroupMemberRelationErrors {
    error UnauthorizedExecutor(
        address executor,
        uint256 groupId
    );
    error GroupNotExist(uint256 groupId);
    error GroupOwnerParentAssignmentRejected(uint256 groupId);
    error ZeroParentId();
    error MemberSelfParentAssignmentRejected(uint256 memberId);
    error ParentNotInGroup(
        uint256 groupId,
        uint256 parentId
    );
    error JoinRoundNotStarted();
}

interface IGroupMemberRelation is IGroupMemberRelationErrors, IGroupMemberRelationEvents {
    function GROUP_MANAGER_ADDRESS() external view returns (address);

    function MEMBER_NFT_ADDRESS() external view returns (address);

    function PHASE_ADDRESS() external view returns (address);

    function setParent(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 parentId
    ) external;

    function parentId(
        uint256 groupId,
        uint256 memberId
    ) external view returns (uint256 parentId, uint256 joinRound);

    function parentPath(
        uint256 groupId,
        uint256 memberId,
        uint256 maxDepth
    )
        external
        view
        returns (uint256[] memory parentIds, uint256[] memory joinRounds, uint256 count);

    function hasRelation(uint256 groupId, uint256 memberId) external view returns (bool);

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
        returns (uint256[] memory memberIds, uint256[] memory joinRounds, uint256 totalCount);
}
