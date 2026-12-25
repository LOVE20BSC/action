// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {MockGroupActionToken} from "./mocks/GroupActionExecutorMocks.sol";
import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";

contract GroupActionIndexesTest is GroupActionExecutorTestBase {
    uint256 internal constant ACTION_2 = 22;
    uint256 internal constant ACTION_3 = 23;

    MockGroupActionToken internal token2;

    function testIsGroupMemberLifecycle() external {
        _openJoinPhase();
        require(!executor.isGroupMember(GROUP_ID, MEMBER1_ID), "not a member before join");

        _fundJoinTokenFor(MEMBER1, 100e18);
        _join(MEMBER1_ID, 1e18, 0);
        require(executor.isGroupMember(GROUP_ID, MEMBER1_ID), "member after join");

        _join(MEMBER1_ID, 1e18, 0);
        require(executor.isGroupMember(GROUP_ID, MEMBER1_ID), "append keeps membership");

        _exit(MEMBER1_ID);
        require(!executor.isGroupMember(GROUP_ID, MEMBER1_ID), "gone after last relation");
    }

    function testIndexesSpanTokenAndActionRelations() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);

        // Relation 1: (token, action 21).
        _join(MEMBER1_ID, 1e18, 0);

        // Relation 2: same token, second action.
        vote.setVotesNum(address(token), 3, 1000e18);
        vote.setVotesNumByProposalId(address(token), 3, ACTION_2, 1000e18);
        vote.setVotesNumByProposalId(address(token), 2, ACTION_2, 1000e18);
        _createActionWith(ACTION_2, _targetData());
        _activateGroupOn(address(token), ACTION_2, GROUP_ID);
        _atPhase(4);
        _joinOn(address(token), ACTION_2, GROUP_ID, MEMBER1_ID, 1e18);

        (address[] memory tokenAddresses, uint256 tokenTotal) =
            groupJoin.currentTokenAddressesByGroupIdByMemberId(GROUP_ID, MEMBER1_ID, 0, 10, false);
        require(tokenTotal == 1 && tokenAddresses[0] == address(token), "same token stays one entry");

        // Relation 3: second token.
        token2 = new MockGroupActionToken();
        vote.setVotesNum(address(token2), 4, 1000e18);
        vote.setVotesNumByProposalId(address(token2), 4, ACTION_3, 1000e18);
        token2.mint(GROUP_OWNER, ACTIVATION_STAKE);
        vm.prank(GROUP_OWNER);
        token2.approve(address(groupManager), type(uint256).max);
        _createActionOn(address(token2), ACTION_3, _targetDataWith(address(joinToken), ACTIVATION_STAKE, PRECISION, VERIFIER_STAKE));
        _activateGroupOn(address(token2), ACTION_3, GROUP_ID);
        _atPhase(5);
        _joinOn(address(token2), ACTION_3, GROUP_ID, MEMBER1_ID, 1e18);

        (tokenAddresses, tokenTotal) = groupJoin.currentTokenAddressesByGroupIdByMemberId(GROUP_ID, MEMBER1_ID, 0, 10, false);
        require(tokenTotal == 2, "two tokens");
        (uint256[] memory groupIds, uint256 groupTotal) = groupJoin.currentGroupIdsByMemberId(MEMBER1_ID, 0, 10, false);
        require(groupTotal == 1 && groupIds[0] == GROUP_ID, "single group");
        (uint256[] memory memberIds, uint256 memberTotal) =
            groupJoin.currentMemberIdsByGroupId(GROUP_ID, 0, 10, false);
        require(memberTotal == 1 && memberIds[0] == MEMBER1_ID, "single member");
        (memberIds, memberTotal) = groupJoin.currentMemberIds(0, 10, false);
        require(memberTotal == 1, "global member set");
        (groupIds, groupTotal) = groupJoin.currentGroupIds(0, 10, false);
        require(groupTotal == 1 && groupIds[0] == GROUP_ID, "global group set");

        // Drop the second-token relation: membership survives, that token entry disappears.
        _exitOn(address(token2), ACTION_3, MEMBER1_ID);
        require(executor.isGroupMember(GROUP_ID, MEMBER1_ID), "still a member");
        (tokenAddresses, tokenTotal) = groupJoin.currentTokenAddressesByGroupIdByMemberId(GROUP_ID, MEMBER1_ID, 0, 10, false);
        require(tokenTotal == 1 && tokenAddresses[0] == address(token), "token entry removed");
        (memberIds, memberTotal) = groupJoin.currentMemberIdsByGroupId(GROUP_ID, 0, 10, false);
        require(memberTotal == 1, "member set untouched");

        // Drop the remaining relations.
        _exitOn(address(token), ACTION_2, MEMBER1_ID);
        _exit(MEMBER1_ID);
        require(!executor.isGroupMember(GROUP_ID, MEMBER1_ID), "membership cleared");
        (tokenAddresses, tokenTotal) = groupJoin.currentTokenAddressesByGroupIdByMemberId(GROUP_ID, MEMBER1_ID, 0, 10, false);
        require(tokenTotal == 0, "token set cleared");
        (groupIds, groupTotal) = groupJoin.currentGroupIdsByMemberId(MEMBER1_ID, 0, 10, false);
        require(groupTotal == 0, "member group set cleared");
        (memberIds, memberTotal) = groupJoin.currentMemberIdsByGroupId(GROUP_ID, 0, 10, false);
        require(memberTotal == 0, "group member set cleared");
        (memberIds, memberTotal) = groupJoin.currentMemberIds(0, 10, false);
        require(memberTotal == 0, "global member set cleared");
        (groupIds, groupTotal) = groupJoin.currentGroupIds(0, 10, false);
        require(groupTotal == 0, "global group set cleared");
    }

    function testIndexPaginationContract() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 1e18);
        _fundJoinTokenFor(MEMBER2, 1e18);
        _fundJoinTokenFor(PROVIDER, 1e18);
        _join(MEMBER1_ID, 1e18, 0);
        _join(MEMBER2_ID, 1e18, 0);
        _join(PROVIDER_ID, 1e18, 0);

        (uint256[] memory memberIds, uint256 total) = groupJoin.currentMemberIdsByGroupId(GROUP_ID, 0, 2, false);
        require(total == 3 && memberIds.length == 2, "first page");
        require(memberIds[0] == MEMBER1_ID && memberIds[1] == MEMBER2_ID, "forward order");
        (memberIds, total) = groupJoin.currentMemberIdsByGroupId(GROUP_ID, 1, 10, false);
        require(total == 3 && memberIds.length == 2 && memberIds[0] == MEMBER2_ID, "offset page");
        (memberIds, total) = groupJoin.currentMemberIdsByGroupId(GROUP_ID, 5, 10, false);
        require(total == 3 && memberIds.length == 0, "out of range");
        (memberIds, total) = groupJoin.currentMemberIdsByGroupId(GROUP_ID, 0, 0, false);
        require(total == 3 && memberIds.length == 0, "zero limit returns total only");
        (memberIds, total) = groupJoin.currentMemberIdsByGroupId(GROUP_ID, 0, 10, true);
        require(total == 3 && memberIds.length == 3 && memberIds[0] == PROVIDER_ID, "reverse order");

        (uint256[] memory groupIds, uint256 groupTotal) = groupJoin.currentGroupIds(0, 10, false);
        require(groupTotal == 1 && groupIds[0] == GROUP_ID, "global groups");
    }

    function testIndexesSurviveDeactivation() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);
        _join(MEMBER1_ID, 1e18, 0);

        _atPhase(4);
        _deactivateGroup(GROUP_ID);
        require(!groupManager.isGroupActive(address(token), ACTION_ID, GROUP_ID), "inactive");
        require(executor.isGroupMember(GROUP_ID, MEMBER1_ID), "membership untouched");
        (uint256[] memory memberIds, uint256 total) = groupJoin.currentMemberIdsByGroupId(GROUP_ID, 0, 10, false);
        require(total == 1 && memberIds[0] == MEMBER1_ID, "index untouched");

        _exit(MEMBER1_ID);
        require(!executor.isGroupMember(GROUP_ID, MEMBER1_ID), "exit after deactivation");
        (memberIds, total) = groupJoin.currentMemberIdsByGroupId(GROUP_ID, 0, 10, false);
        require(total == 0, "cleared on last exit");
    }

    function testMemberIndexAcrossGroups() external {
        _openJoinPhase();
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        vote.setVotesNum(address(token), 3, 1000e18);
        vote.setVotesNumByProposalId(address(token), 3, ACTION_ID, 1000e18);
        vote.setVotesNumByProposalId(address(token), 3, ACTION_2, 1000e18);
        _createActionWith(ACTION_2, _targetData());
        _activateGroupOn(address(token), ACTION_2, GROUP_B_ID);
        _atPhase(4);

        _fundJoinTokenFor(MEMBER1, 100e18);
        _join(MEMBER1_ID, 1e18, 0);
        _joinOn(address(token), ACTION_2, GROUP_B_ID, MEMBER1_ID, 1e18);

        (uint256[] memory groupIds, uint256 groupTotal) = groupJoin.currentGroupIdsByMemberId(MEMBER1_ID, 0, 10, false);
        require(groupTotal == 2 && groupIds[0] == GROUP_ID && groupIds[1] == GROUP_B_ID, "two groups");
        (groupIds, groupTotal) = groupJoin.currentGroupIds(0, 10, false);
        require(groupTotal == 2, "global groups two");
        (uint256[] memory memberIds, uint256 memberTotal) = groupJoin.currentMemberIdsByGroupId(GROUP_B_ID, 0, 10, false);
        require(memberTotal == 1 && memberIds[0] == MEMBER1_ID, "group B member");

        _exitOn(address(token), ACTION_2, MEMBER1_ID);
        (groupIds, groupTotal) = groupJoin.currentGroupIdsByMemberId(MEMBER1_ID, 0, 10, false);
        require(groupTotal == 1 && groupIds[0] == GROUP_ID, "one group left");
        (groupIds, groupTotal) = groupJoin.currentGroupIds(0, 10, false);
        require(groupTotal == 1 && groupIds[0] == GROUP_ID, "global group removed");

        _exit(MEMBER1_ID);
        (groupIds, groupTotal) = groupJoin.currentGroupIdsByMemberId(MEMBER1_ID, 0, 10, false);
        require(groupTotal == 0, "all cleared");
    }

    function testAttributionIndexListsProviderDownstream() external {
        _openJoinPhase();
        _fundJoinTokenFor(PROVIDER, 10e18);
        _fundJoinTokenFor(MEMBER1, 5e18);

        // The provider enters first: funding itself leaves its first hop on the group owner.
        _join(PROVIDER_ID, 1e18, 0);
        uint256 round = executor.currentJoinRound();
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 3e18);
        _join(MEMBER1_ID, 2e18, PROVIDER_ID);

        (uint256[] memory memberIds, uint256[] memory joinedRounds, uint256 total) =
            groupMemberRelation.memberIdsByParentId(GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && memberIds.length == 1 && memberIds[0] == MEMBER1_ID, "provider downstream");
        require(joinedRounds[0] == round + 1, "relation phase carried");

        (uint256[] memory groupIds, uint256 groupTotal) =
            groupMemberRelation.groupIdsWithChildrenByParentId(PROVIDER_ID, 0, 10, false);
        require(groupTotal == 1 && groupIds[0] == GROUP_ID, "provider groups");

        (memberIds, joinedRounds, total) =
            groupMemberRelation.memberIdsByParentId(GROUP_ID, GROUP_ID, 0, 10, false);
        require(total == 1 && memberIds[0] == PROVIDER_ID && joinedRounds[0] == round + 1, "owner downstream");

        // A quota grant is an authorisation, not an attribution: the roster only moves on a join.
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 1e18);
        (memberIds,, total) =
            groupMemberRelation.memberIdsByParentId(GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && memberIds[0] == MEMBER1_ID, "grant alone stays out");
    }

    function testAttributionIndexOutlivesExitAndKeepsFirstRound() external {
        _openJoinPhase();
        _fundJoinTokenFor(PROVIDER, 20e18);
        _fundJoinTokenFor(MEMBER1, 20e18);

        _join(PROVIDER_ID, 1e18, 0);
        uint256 firstRound = executor.currentJoinRound();
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 3e18);
        _join(MEMBER1_ID, 1e18, PROVIDER_ID);

        _exit(MEMBER1_ID);
        require(!executor.isGroupMember(GROUP_ID, MEMBER1_ID), "membership ends on last exit");
        (uint256[] memory memberIds, uint256[] memory joinedRounds, uint256 total) =
            groupMemberRelation.memberIdsByParentId(GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && memberIds[0] == MEMBER1_ID, "attribution outlives the membership index");

        uint256 laterRound = firstRound + 1;
        vote.setVotesNum(address(token), laterRound, 1000e18);
        vote.setVotesNumByProposalId(address(token), laterRound, ACTION_ID, 1000e18);
        _atPhase(laterRound + 1);
        _join(MEMBER1_ID, 1e18, 0);

        (memberIds, joinedRounds, total) =
            groupMemberRelation.memberIdsByParentId(GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && memberIds[0] == MEMBER1_ID && joinedRounds[0] == firstRound + 1, "first hop is permanent");
        (memberIds,, total) =
            groupMemberRelation.memberIdsByParentId(GROUP_ID, GROUP_ID, 0, 10, false);
        require(total == 1 && memberIds[0] == PROVIDER_ID, "re-join does not repoint the first hop");
    }

    function testAttributionIndexIgnoresLaterActionsInTheSameGroup() external {
        _openJoinPhase();
        _fundJoinTokenFor(PROVIDER, 20e18);
        _fundJoinTokenFor(MEMBER1, 20e18);

        _join(PROVIDER_ID, 1e18, 0);
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 3e18);
        _join(MEMBER1_ID, 1e18, PROVIDER_ID);

        vote.setVotesNum(address(token), 3, 1000e18);
        vote.setVotesNumByProposalId(address(token), 3, ACTION_2, 1000e18);
        vote.setVotesNumByProposalId(address(token), 2, ACTION_2, 1000e18);
        _createActionWith(ACTION_2, _targetData());
        _activateGroupOn(address(token), ACTION_2, GROUP_ID);
        _atPhase(4);
        _joinOn(address(token), ACTION_2, GROUP_ID, MEMBER1_ID, 1e18);

        (uint256[] memory memberIds, uint256[] memory joinedRounds, uint256 total) =
            groupMemberRelation.memberIdsByParentId(GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && memberIds[0] == MEMBER1_ID, "one entry across actions");
        (uint256 attributedTo, uint256 attributedRound) = groupMemberRelation.parentId(GROUP_ID, MEMBER1_ID);
        require(attributedTo == PROVIDER_ID && joinedRounds[0] == attributedRound, "phase matches");
        (uint256[] memory groupIds, uint256 groupTotal) =
            groupMemberRelation.groupIdsWithChildrenByParentId(PROVIDER_ID, 0, 10, false);
        require(groupTotal == 1 && groupIds[0] == GROUP_ID, "group listed once");
    }

    function testGroupsWithParentArePermanentUniqueAndPaginated() external {
        _openJoinPhase();
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        _activateGroupWith(GROUP_B_ID, "group B");
        _fundJoinTokenFor(MEMBER1, 4e18);
        _fundJoinTokenFor(GROUP_OWNER, 1e18);
        _join(GROUP_ID, 1e18, 0);
        _join(MEMBER1_ID, 1e18, 0);
        _join(MEMBER1_ID, 1e18, 0);
        _exit(MEMBER1_ID);
        _joinAt(GROUP_B_ID, MEMBER1_ID, 1e18, 0);
        _exit(MEMBER1_ID);
        _join(MEMBER1_ID, 1e18, 0);
        _exit(MEMBER1_ID);

        (, uint256 currentCount) = groupJoin.currentGroupIdsByMemberId(MEMBER1_ID, 0, 0, false);
        require(currentCount == 0, "all memberships ended");
        (uint256[] memory ids, uint256 total) = groupMemberRelation.groupIdsWithParentByMemberId(MEMBER1_ID, 0, 2, false);
        require(total == 2 && ids.length == 2 && ids[0] == GROUP_ID && ids[1] == GROUP_B_ID, "first relation order");
        (ids, total) = groupMemberRelation.groupIdsWithParentByMemberId(MEMBER1_ID, 0, 1, true);
        require(total == 2 && ids.length == 1 && ids[0] == GROUP_B_ID, "reverse page");
        (ids, total) = groupMemberRelation.groupIdsWithParentByMemberId(MEMBER1_ID, 1, 2, true);
        require(total == 2 && ids.length == 1 && ids[0] == GROUP_ID, "reverse offset");
        (ids, total) = groupMemberRelation.groupIdsWithParentByMemberId(MEMBER1_ID, 2, 1, false);
        require(total == 2 && ids.length == 0, "past end");
        (ids, total) = groupMemberRelation.groupIdsWithParentByMemberId(MEMBER1_ID, 0, 0, false);
        require(total == 2 && ids.length == 0, "count only");
        (ids, total) = groupMemberRelation.groupIdsWithParentByMemberId(GROUP_ID, 0, 1, false);
        require(total == 0 && ids.length == 0, "root has no parent");
    }

    function testAttributionIndexSeparatesGroups() external {
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        _openJoinPhase();
        vote.setVotesNum(address(token), 3, 1000e18);
        vote.setVotesNumByProposalId(address(token), 3, ACTION_ID, 1000e18);
        vote.setVotesNumByProposalId(address(token), 3, ACTION_2, 1000e18);
        _createActionWith(ACTION_2, _targetData());
        _activateGroupOn(address(token), ACTION_2, GROUP_B_ID);
        _atPhase(4);

        _fundJoinTokenFor(PROVIDER, 20e18);
        _fundJoinTokenFor(MEMBER1, 20e18);

        // The same provider funds the same member in two groups.
        _join(PROVIDER_ID, 1e18, 0);
        _joinOn(address(token), ACTION_2, GROUP_B_ID, PROVIDER_ID, 1e18);
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 2e18);
        uint256[] memory memberIds = _ids(MEMBER1_ID);
        uint256[] memory amounts = _ids(2e18);
        vm.prank(PROVIDER);
        groupJoin.addProviderQuotas(address(joinToken), GROUP_B_ID, PROVIDER_ID, memberIds, amounts);
        _join(MEMBER1_ID, 1e18, PROVIDER_ID);
        vm.prank(MEMBER1);
        groupJoin.join(address(token), ACTION_2, GROUP_B_ID, MEMBER1_ID, 1e18, PROVIDER_ID, new string[](0));

        (uint256[] memory groupIds, uint256 groupTotal) =
            groupMemberRelation.groupIdsWithChildrenByParentId(PROVIDER_ID, 0, 10, false);
        require(groupTotal == 2 && groupIds[0] == GROUP_ID && groupIds[1] == GROUP_B_ID, "both groups listed");
        (uint256[] memory ids, uint256[] memory joinedRounds, uint256 total) =
            groupMemberRelation.memberIdsByParentId(GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && ids[0] == MEMBER1_ID && joinedRounds[0] == 4, "group A page");
        (ids, joinedRounds, total) =
            groupMemberRelation.memberIdsByParentId(GROUP_B_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && ids[0] == MEMBER1_ID && joinedRounds[0] == 4, "group B page");
    }

    function testAttributionIndexPaginationContract() external {
        _openJoinPhase();
        _fundJoinTokenFor(PROVIDER, 20e18);
        _fundJoinTokenFor(MEMBER1, 10e18);
        _fundJoinTokenFor(MEMBER2, 10e18);
        _fundJoinTokenFor(VERIFIER, 10e18);

        _join(PROVIDER_ID, 1e18, 0);
        uint256 round = executor.currentJoinRound();
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 2e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 2e18);
        _grantQuota(PROVIDER_ID, VERIFIER_ID, 2e18);
        _join(MEMBER1_ID, 1e18, PROVIDER_ID);
        _join(MEMBER2_ID, 1e18, PROVIDER_ID);
        _join(VERIFIER_ID, 1e18, PROVIDER_ID);

        (uint256[] memory memberIds, uint256[] memory joinedRounds, uint256 total) =
            groupMemberRelation.memberIdsByParentId(GROUP_ID, PROVIDER_ID, 0, 2, false);
        require(total == 3 && memberIds.length == 2, "first page");
        require(memberIds[0] == MEMBER1_ID && memberIds[1] == MEMBER2_ID, "forward order");
        require(joinedRounds[0] == round + 1 && joinedRounds[1] == round + 1, "phases align by index");

        (memberIds, joinedRounds, total) =
            groupMemberRelation.memberIdsByParentId(GROUP_ID, PROVIDER_ID, 1, 10, false);
        require(total == 3 && memberIds.length == 2 && memberIds[0] == MEMBER2_ID, "offset page");
        require(joinedRounds.length == memberIds.length, "rounds follow the page");

        (memberIds,, total) =
            groupMemberRelation.memberIdsByParentId(GROUP_ID, PROVIDER_ID, 5, 10, false);
        require(total == 3 && memberIds.length == 0, "out of range");
        (memberIds,, total) =
            groupMemberRelation.memberIdsByParentId(GROUP_ID, PROVIDER_ID, 0, 0, false);
        require(total == 3 && memberIds.length == 0, "zero limit returns total only");

        // Attribution is write-once, so the page order is insertion order and its reverse is stable.
        (memberIds,, total) =
            groupMemberRelation.memberIdsByParentId(GROUP_ID, PROVIDER_ID, 0, 10, true);
        require(total == 3 && memberIds.length == 3, "reverse page");
        require(
            memberIds[0] == VERIFIER_ID && memberIds[1] == MEMBER2_ID && memberIds[2] == MEMBER1_ID,
            "reverse is insertion reverse"
        );

        for (uint256 i; i < 3; i++) {
            (uint256 providerId,) = groupMemberRelation.parentId(GROUP_ID, memberIds[i]);
            require(providerId == PROVIDER_ID, "index mirrors the record");
        }
    }
}
