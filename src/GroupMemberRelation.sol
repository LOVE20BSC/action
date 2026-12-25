// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IGroupManager} from "./interfaces/IGroupManager.sol";
import {IGroupMemberRelation} from "./interfaces/IGroupMemberRelation.sol";
import {IMemberNFT} from "@core/interfaces/IMemberNFT.sol";
import {IPhase} from "@core/interfaces/IPhase.sol";
import {MemberOwner} from "./MemberOwner.sol";
import {Pagination} from "@libs/Pagination.sol";
import {Uint256Set} from "@libs/Uint256Set.sol";

contract GroupMemberRelation is IGroupMemberRelation {
    using Uint256Set for Uint256Set.Storage;

    struct Relation {
        uint256 parentId;
        uint256 phase;
    }

    address public immutable override GROUP_JOIN_ADDRESS;
    address public immutable override GROUP_MANAGER_ADDRESS;
    address public immutable override MEMBER_NFT_ADDRESS;
    address public immutable override PHASE_ADDRESS;

    mapping(uint256 groupId => mapping(uint256 memberId => Relation)) private _relations;
    mapping(uint256 memberId => uint256[] groupIds) private _groupIdsWithParentByMemberId;
    mapping(uint256 parentId => Uint256Set.Storage) private _groupIdsByParentId;
    mapping(uint256 parentId => mapping(uint256 groupId => Uint256Set.Storage)) private _memberIdsByParentIdByGroupId;

    // forge-lint: disable-next-item(missing-zero-check)
    constructor(address groupManagerAddress) {
        IGroupManager manager = IGroupManager(groupManagerAddress);
        GROUP_JOIN_ADDRESS = msg.sender;
        GROUP_MANAGER_ADDRESS = groupManagerAddress;
        MEMBER_NFT_ADDRESS = manager.MEMBER_NFT_ADDRESS();
        PHASE_ADDRESS = manager.PHASE_ADDRESS();
    }

    modifier onlyGroupJoin() {
        if (msg.sender != GROUP_JOIN_ADDRESS) revert NotGroupJoin(msg.sender);
        _;
    }

    function setParent(
        uint256 groupId,
        uint256 memberId,
        uint256 requestedParentId
    ) external onlyGroupJoin {
        if (memberId == groupId) revert GroupOwnerParentAssignmentRejected(groupId);
        if (requestedParentId == 0) revert ZeroParentId();
        if (requestedParentId == memberId) revert MemberSelfParentAssignmentRejected(memberId);
        if (MemberOwner.ownerOrZero(MEMBER_NFT_ADDRESS, groupId) == address(0)) revert GroupNotExist(groupId);
        IMemberNFT(MEMBER_NFT_ADDRESS).ownerOf(memberId);

        if (requestedParentId != groupId && _relations[groupId][requestedParentId].parentId == 0) {
            revert ParentNotInGroup(groupId, requestedParentId);
        }
        if (_relations[groupId][memberId].parentId != 0) return;

        uint256 phase = IPhase(PHASE_ADDRESS).currentPhase();
        _relations[groupId][memberId] = Relation(requestedParentId, phase);
        _groupIdsWithParentByMemberId[memberId].push(groupId);
        if (_memberIdsByParentIdByGroupId[requestedParentId][groupId].add(memberId)) {
            _groupIdsByParentId[requestedParentId].add(groupId);
        }

        emit ParentSet({
            groupId: groupId,
            memberId: memberId,
            parentId: requestedParentId,
            phase: phase
        });
    }

    function parentId(uint256 groupId, uint256 memberId)
        external
        view
        returns (uint256 parent, uint256 phase)
    {
        Relation storage relation = _relations[groupId][memberId];
        return (relation.parentId, relation.phase);
    }

    function parentPath(uint256 groupId, uint256 memberId, uint256 maxDepth)
        external
        view
        returns (uint256[] memory parentIds, uint256[] memory phases, uint256 count)
    {
        if (maxDepth == 0) return (new uint256[](0), new uint256[](0), 0);

        parentIds = new uint256[](maxDepth);
        phases = new uint256[](maxDepth);
        uint256 currentMemberId = memberId;
        while (count < maxDepth && currentMemberId != groupId) {
            Relation storage relation = _relations[groupId][currentMemberId];
            if (relation.parentId == 0) break;
            parentIds[count] = relation.parentId;
            phases[count] = relation.phase;
            currentMemberId = relation.parentId;
            ++count;
        }
    }

    function hasRelation(uint256 groupId, uint256 memberId) external view returns (bool) {
        return memberId == groupId || _relations[groupId][memberId].parentId != 0;
    }

    function groupIdsWithParentByMemberId(
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return Pagination.paginate(_groupIdsWithParentByMemberId[memberId], offset, limit, reverse);
    }

    function groupIdsWithChildrenByParentId(
        uint256 requestedParentId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (uint256[] memory groupIds, uint256 totalCount)
    {
        return _groupIdsByParentId[requestedParentId].values(offset, limit, reverse);
    }

    function memberIdsByParentId(
        uint256 groupId,
        uint256 requestedParentId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (uint256[] memory memberIds, uint256[] memory phases, uint256 totalCount)
    {
        (memberIds, totalCount) =
            _memberIdsByParentIdByGroupId[requestedParentId][groupId].values(offset, limit, reverse);
        phases = new uint256[](memberIds.length);
        for (uint256 i = 0; i < memberIds.length; ++i) {
            phases[i] = _relations[groupId][memberIds[i]].phase;
        }
    }
}
