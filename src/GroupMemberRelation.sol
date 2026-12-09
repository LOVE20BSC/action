// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IGroupManager} from "./interfaces/IGroupManager.sol";
import {IGroupMemberRelation} from "./interfaces/IGroupMemberRelation.sol";
import {IMemberNFT} from "@core/interfaces/IMemberNFT.sol";
import {IPhase} from "@core/interfaces/IPhase.sol";
import {ActionRoundAxis} from "./ActionRoundAxis.sol";
import {MemberOwner} from "./MemberOwner.sol";
import {Uint256Set} from "@libs/Uint256Set.sol";

contract GroupMemberRelation is IGroupMemberRelation {
    using Uint256Set for Uint256Set.Storage;

    struct Relation {
        uint256 parentId;
        uint256 joinRound;
    }

    address public immutable override GROUP_MANAGER_ADDRESS;
    address public immutable override MEMBER_NFT_ADDRESS;
    address public immutable override PHASE_ADDRESS;

    mapping(uint256 groupId => mapping(uint256 memberId => Relation)) private _relations;
    mapping(uint256 parentId => Uint256Set.Storage) private _groupIdsByParentId;
    mapping(uint256 parentId => mapping(uint256 groupId => Uint256Set.Storage)) private _memberIdsByParentIdByGroupId;

    // forge-lint: disable-next-item(missing-zero-check)
    constructor(address groupManagerAddress) {
        IGroupManager manager = IGroupManager(groupManagerAddress);
        GROUP_MANAGER_ADDRESS = groupManagerAddress;
        MEMBER_NFT_ADDRESS = manager.MEMBER_NFT_ADDRESS();
        PHASE_ADDRESS = manager.PHASE_ADDRESS();
    }

    modifier onlyActiveExecutor(address tokenAddress, uint256 actionId, uint256 groupId) {
        (bool active,,, address authorizedExecutor) =
            IGroupManager(GROUP_MANAGER_ADDRESS).groupActivation(tokenAddress, actionId, groupId);
        if (!active || authorizedExecutor != msg.sender) {
            revert UnauthorizedExecutor(msg.sender, groupId);
        }
        _;
    }

    function setParent(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 parent
    )
        external
        onlyActiveExecutor(tokenAddress, actionId, groupId)
        returns (bool created)
    {
        if (memberId == groupId) revert GroupOwnerParentAssignmentRejected(groupId);
        if (parent == 0) revert ZeroParentId();
        if (parent == memberId) revert MemberSelfParentAssignmentRejected(memberId);
        if (MemberOwner.ownerOrZero(MEMBER_NFT_ADDRESS, groupId) == address(0)) revert GroupNotExist(groupId);
        IMemberNFT(MEMBER_NFT_ADDRESS).ownerOf(memberId);

        if (parent != groupId && _relations[groupId][parent].parentId == 0) {
            revert ParentNotInGroup(groupId, parent);
        }
        if (_relations[groupId][memberId].parentId != 0) return false;

        uint256 currentPhase = IPhase(PHASE_ADDRESS).currentPhase();
        if (currentPhase <= 1) revert JoinRoundNotStarted();
        uint256 joinRound = ActionRoundAxis.joinRoundAtPhase(currentPhase);
        _relations[groupId][memberId] = Relation(parent, joinRound);
        if (_memberIdsByParentIdByGroupId[parent][groupId].add(memberId)) {
            _groupIdsByParentId[parent].add(groupId);
        }

        emit ParentSet({
            groupId: groupId,
            memberId: memberId,
            parentId: parent,
            joinRound: joinRound,
            executor: msg.sender
        });
        return true;
    }

    function parentId(uint256 groupId, uint256 memberId)
        external
        view
        returns (uint256 parent, uint256 joinRound)
    {
        Relation storage relation = _relations[groupId][memberId];
        return (relation.parentId, relation.joinRound);
    }

    function parentPath(uint256 groupId, uint256 memberId, uint256 maxDepth)
        external
        view
        returns (uint256[] memory parentIds, uint256[] memory joinRounds, uint256 count)
    {
        if (maxDepth == 0) return (new uint256[](0), new uint256[](0), 0);

        parentIds = new uint256[](maxDepth);
        joinRounds = new uint256[](maxDepth);
        uint256 currentMemberId = memberId;
        while (count < maxDepth && currentMemberId != groupId) {
            Relation storage relation = _relations[groupId][currentMemberId];
            if (relation.parentId == 0) break;
            parentIds[count] = relation.parentId;
            joinRounds[count] = relation.joinRound;
            currentMemberId = relation.parentId;
            ++count;
        }
    }

    function hasRelation(uint256 groupId, uint256 memberId) external view returns (bool) {
        return memberId == groupId || _relations[groupId][memberId].parentId != 0;
    }

    function groupIdsWithChildrenByParentId(
        uint256 parent,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (uint256[] memory groupIds, uint256 totalCount)
    {
        return _groupIdsByParentId[parent].values(offset, limit, reverse);
    }

    function memberIdsByParentId(
        uint256 groupId,
        uint256 parent,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (uint256[] memory memberIds, uint256[] memory joinRounds, uint256 totalCount)
    {
        (memberIds, totalCount) = _memberIdsByParentIdByGroupId[parent][groupId].values(offset, limit, reverse);
        joinRounds = new uint256[](memberIds.length);
        for (uint256 i = 0; i < memberIds.length; ++i) {
            joinRounds[i] = _relations[groupId][memberIds[i]].joinRound;
        }
    }
}
