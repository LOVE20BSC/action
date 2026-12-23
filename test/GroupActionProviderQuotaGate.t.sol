// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";
import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {IGroupActionJoinErrors} from "../src/interfaces/IGroupActionJoin.sol";
import {IGroupActionManagerErrors} from "../src/interfaces/IGroupActionManager.sol";
import {IGroupManagerErrors} from "../src/interfaces/IGroupManager.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {IGroupMemberRelationErrors} from "../src/interfaces/IGroupMemberRelation.sol";

contract GroupActionProviderQuotaGateTest is GroupActionExecutorTestBase {
    function setUp() public override {
        super.setUp();
        _openJoinPhase();
        _fundJoinTokenFor(GROUP_OWNER, 10e18);
        _fundJoinTokenFor(PROVIDER, 10e18);
        _fundJoinTokenFor(MEMBER1, 10e18);
        _fundJoinTokenFor(MEMBER2, 10e18);
    }

    function testGroupOwnerCannotUseExternalQuotaToJoinOrTopUp() external {
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.GroupOwnerExternalQuotaRejected.selector, GROUP_ID, PROVIDER_ID));
        _join(GROUP_ID, 1e18, PROVIDER_ID);
        _join(GROUP_ID, 1e18, 0);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.GroupOwnerExternalQuotaRejected.selector, GROUP_ID, PROVIDER_ID));
        _join(GROUP_ID, 1e18, PROVIDER_ID);
    }

    function testGroupOwnerCannotReceiveAnExternalQuota() external {
        _join(PROVIDER_ID, 1e18, 0);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.QuotaMemberIsGroupOwner.selector, GROUP_ID));
        _grantQuota(PROVIDER_ID, GROUP_ID, 1e18);
    }

    function testGroupOwnerSelfFundsAndSeparateNftInSameWalletStillProvides() external {
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        (uint256 beforeJoin, uint256 beforeJoinRound) = executor.providerAttribution(GROUP_ID, GROUP_ID);
        require(beforeJoin == 0 && beforeJoinRound == 0, "unjoined owner has no attribution");
        _join(GROUP_ID, 1e18, 0);
        vm.prank(GROUP_OWNER);
        executor.join(address(token), ACTION_ID, GROUP_ID, GROUP_B_ID, 1e18, 0, new string[](0));
        vm.prank(GROUP_OWNER);
        executor.addProviderQuotas(address(joinToken), GROUP_ID, GROUP_B_ID, _ids(MEMBER1_ID), _ids(1e18));
        _join(MEMBER1_ID, 1e18, GROUP_B_ID);
        _assertGroupRoot(GROUP_ID);
        _assertAttribution(MEMBER1_ID, GROUP_B_ID);
    }

    function testEmptyQuotaBatchDoesNotRequireAnAttribution() external {
        uint256 balance = joinToken.balanceOf(PROVIDER);
        vm.prank(PROVIDER);
        executor.addProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, new uint256[](0), new uint256[](0));
        _assertQuotaCount(PROVIDER_ID, 0);
        require(joinToken.balanceOf(PROVIDER) == balance, "no deposit for empty quota batch");
    }

    function testFirstAttributionNeedsAProviderThatHasJoinedTheGroup() external {
        vm.expectRevert(_providerNotInGroup(PROVIDER_ID, MEMBER1_ID));
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 1e18);
        _assertQuotaCount(PROVIDER_ID, 0);
    }

    function testParentPathReturnsNearestFirstAndStopsAtGroupOwner() external {
        _fundJoinTokenFor(MEMBER2, 10e18);
        _join(PROVIDER_ID, 1e18, 0);
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 1e18);
        _join(MEMBER1_ID, 1e18, PROVIDER_ID);
        _grantQuota(MEMBER1_ID, MEMBER2_ID, 1e18);
        _join(MEMBER2_ID, 1e18, MEMBER1_ID);

        uint256 relationPhase = phase.currentPhase();
        (uint256[] memory parentIds, uint256[] memory relationPhases, uint256 count) =
            groupMemberRelation.parentPath(GROUP_ID, MEMBER2_ID, 4);
        require(count == 3 && parentIds.length == 4 && relationPhases.length == 4, "full path count and capacity");
        require(
            parentIds[0] == MEMBER1_ID && parentIds[1] == PROVIDER_ID && parentIds[2] == GROUP_ID,
            "parents are nearest first and include the implicit root"
        );
        require(
            relationPhases[0] == relationPhase && relationPhases[1] == relationPhase
                && relationPhases[2] == relationPhase,
            "each edge carries its establishment phase"
        );

        (parentIds, relationPhases, count) = groupMemberRelation.parentPath(GROUP_ID, MEMBER2_ID, 2);
        require(count == 2 && parentIds.length == 2 && relationPhases.length == 2, "path respects max depth");
        require(parentIds[0] == MEMBER1_ID && parentIds[1] == PROVIDER_ID, "truncated path prefix");

        (parentIds, relationPhases, count) = groupMemberRelation.parentPath(GROUP_ID, GROUP_ID, 4);
        require(count == 0 && parentIds.length == 4 && relationPhases.length == 4, "root has an empty parent path");
    }

    function testRelationRejectsInvalidRootsAndParents() external {
        vm.expectRevert(
            abi.encodeWithSelector(IGroupMemberRelationErrors.GroupOwnerParentAssignmentRejected.selector, GROUP_ID)
        );
        vm.prank(address(executor));
        groupMemberRelation.setParent(address(token), ACTION_ID, GROUP_ID, GROUP_ID, GROUP_ID);

        vm.expectRevert(abi.encodeWithSelector(IGroupMemberRelationErrors.ZeroParentId.selector));
        vm.prank(address(executor));
        groupMemberRelation.setParent(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 0);

        vm.expectRevert(
            abi.encodeWithSelector(IGroupMemberRelationErrors.MemberSelfParentAssignmentRejected.selector, MEMBER1_ID)
        );
        vm.prank(address(executor));
        groupMemberRelation.setParent(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, MEMBER1_ID);

        vm.expectRevert(
            abi.encodeWithSelector(
                IGroupMemberRelationErrors.ParentNotInGroup.selector, GROUP_ID, MEMBER2_ID
            )
        );
        vm.prank(address(executor));
        groupMemberRelation.setParent(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, MEMBER2_ID);
    }

    function testRelationRecordsTheCurrentProtocolPhase() external {
        _atPhase(1);
        vm.prank(address(executor));
        groupMemberRelation.setParent(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, GROUP_ID);
        (uint256 parent, uint256 relationPhase) = groupMemberRelation.parentId(GROUP_ID, MEMBER1_ID);
        require(parent == GROUP_ID && relationPhase == 1, "relation stores phase one directly");
    }

    function testOnlyActivatedExecutorCanSetParentAndNoopDoesNotEmitAgain() external {
        _join(PROVIDER_ID, 1e18, 0);
        vm.prank(address(executor));
        groupMemberRelation.setParent(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, GROUP_ID);
        require(groupMemberRelation.hasRelation(GROUP_ID, MEMBER1_ID), "first relation is created");
        (uint256 parentBefore, uint256 phaseBefore) = groupMemberRelation.parentId(GROUP_ID, MEMBER1_ID);
        require(parentBefore == GROUP_ID, "first relation records the group owner as the parent");

        vm.prank(address(0xBAD));
        vm.expectRevert(
            abi.encodeWithSelector(IGroupMemberRelationErrors.UnauthorizedExecutor.selector, address(0xBAD), GROUP_ID)
        );
        groupMemberRelation.setParent(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, GROUP_ID);
        require(!groupMemberRelation.hasRelation(GROUP_ID, MEMBER2_ID), "unauthorized call writes no relation");

        vm.recordLogs();
        vm.prank(address(executor));
        groupMemberRelation.setParent(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, PROVIDER_ID);
        require(groupMemberRelation.hasRelation(GROUP_ID, MEMBER1_ID), "relation survives the idempotent call");
        (uint256 parentAfter, uint256 phaseAfter) = groupMemberRelation.parentId(GROUP_ID, MEMBER1_ID);
        require(
            parentAfter == parentBefore && phaseAfter == phaseBefore,
            "existing permanent relation is unchanged"
        );
        require(vm.getRecordedLogs().length == 0, "idempotent set emits no event");
    }

    function testParticipationInAnotherGroupCannotEstablishAnAttributionHere() external {
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        _activateGroupWith(GROUP_B_ID, "group");
        _joinAt(GROUP_B_ID, PROVIDER_ID, 1e18, 0);
        vm.expectRevert(_providerNotInGroup(PROVIDER_ID, MEMBER1_ID));
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 1e18);
    }

    function testExistingRecipientAttributionLetsNewFunderTopUpQuotaWithoutJoining() external {
        _join(MEMBER1_ID, 1e18, 0);
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 1e18);
        _join(MEMBER1_ID, 1e18, PROVIDER_ID);
        _assertQuotaCount(PROVIDER_ID, 1);
        _assertAttribution(MEMBER1_ID, GROUP_ID);
    }

    function testFormerProviderCanGrantFirstQuotaAndRecipientCanUseIt() external {
        _join(PROVIDER_ID, 1e18, 0);
        _exit(PROVIDER_ID);
        require(!executor.isGroupMember(GROUP_ID, PROVIDER_ID), "provider fully exited");
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 1e18);
        _join(MEMBER1_ID, 1e18, PROVIDER_ID);
        _assertAttribution(MEMBER1_ID, PROVIDER_ID);
    }

    function testGroupOwnerCanSponsorFirstJoinWithoutJoining() external {
        _grantQuota(GROUP_ID, MEMBER1_ID, 1e18);
        _join(MEMBER1_ID, 1e18, GROUP_ID);
        _assertAttribution(MEMBER1_ID, GROUP_ID);
        require(!executor.isGroupMember(GROUP_ID, GROUP_ID), "owner did not need a seat");
    }

    function testQuotaChecksAuthorizationAndGroupBeforeArrayLength() external {
        uint256[] memory ids = _ids(PROVIDER_ID);
        uint256[] memory empty = new uint256[](0);
        uint256 unmintedGroup = 99;
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, PROVIDER_ID));
        executor.addProviderQuotas(address(joinToken), 0, PROVIDER_ID, ids, empty);

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.ZeroGroupId.selector));
        executor.addProviderQuotas(address(joinToken), 0, PROVIDER_ID, ids, empty);

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.GroupNotExist.selector, unmintedGroup));
        executor.addProviderQuotas(address(joinToken), unmintedGroup, PROVIDER_ID, ids, empty);

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.QuotaArrayLengthMismatch.selector, 1, 0));
        executor.addProviderQuotas(address(joinToken), GROUP_B_ID, PROVIDER_ID, ids, empty);

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.QuotaArrayLengthMismatch.selector, 1, 0));
        executor.addProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, ids, empty);
    }

    function testQuotaElementFailuresPrecedeEligibility() external {
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.QuotaMemberIsProvider.selector, GROUP_ID));
        _grantQuota(GROUP_ID, GROUP_ID, 0);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.QuotaMemberIsProvider.selector, PROVIDER_ID));
        _grantQuota(PROVIDER_ID, PROVIDER_ID, 0);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.QuotaMemberIsGroupOwner.selector, GROUP_ID));
        _grantQuota(PROVIDER_ID, GROUP_ID, 0);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.ZeroQuotaAmount.selector, 99));
        _grantQuota(PROVIDER_ID, 99, 0);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 99));
        _grantQuota(PROVIDER_ID, 99, 1e18);
        vm.expectRevert(_providerNotInGroup(PROVIDER_ID, MEMBER1_ID));
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 1e18);
    }

    function testEligibilityFailureOnLaterRecipientRollsBackWholeBatch() external {
        _join(MEMBER1_ID, 1e18, 0);
        uint256[] memory ids = new uint256[](2);
        ids[0] = MEMBER1_ID;
        ids[1] = MEMBER2_ID;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 1e18;
        amounts[1] = 1e18;
        uint256 balance = joinToken.balanceOf(PROVIDER);
        vm.prank(PROVIDER);
        vm.expectRevert(_providerNotInGroup(PROVIDER_ID, MEMBER2_ID));
        executor.addProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, ids, amounts);
        _assertQuotaCount(PROVIDER_ID, 0);
        require(joinToken.balanceOf(PROVIDER) == balance, "prior recipient deposit rolled back");
    }

    function testFirstJoinsCannotFormTwoMemberCycle() external {
        vm.expectRevert(_providerNotInGroup(MEMBER2_ID, MEMBER1_ID));
        _grantQuota(MEMBER2_ID, MEMBER1_ID, 1e18);
        vm.expectRevert(_providerNotInGroup(MEMBER1_ID, MEMBER2_ID));
        _grantQuota(MEMBER1_ID, MEMBER2_ID, 1e18);

        _join(MEMBER2_ID, 1e18, 0);
        _grantQuota(MEMBER2_ID, MEMBER1_ID, 1e18);
        _join(MEMBER1_ID, 1e18, MEMBER2_ID);
        _grantQuota(MEMBER1_ID, MEMBER2_ID, 1e18);
        _join(MEMBER2_ID, 1e18, MEMBER1_ID);
        _assertAttribution(MEMBER1_ID, MEMBER2_ID);
        _assertAttribution(MEMBER2_ID, GROUP_ID);
    }

    function testFirstJoinsCannotFormThreeMemberCycle() external {
        vm.expectRevert(_providerNotInGroup(MEMBER2_ID, MEMBER1_ID));
        _grantQuota(MEMBER2_ID, MEMBER1_ID, 1e18);
        vm.expectRevert(_providerNotInGroup(PROVIDER_ID, MEMBER2_ID));
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 1e18);
        vm.expectRevert(_providerNotInGroup(MEMBER1_ID, PROVIDER_ID));
        _grantQuota(MEMBER1_ID, PROVIDER_ID, 1e18);

        _join(PROVIDER_ID, 1e18, 0);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 1e18);
        _join(MEMBER2_ID, 1e18, PROVIDER_ID);
        _grantQuota(MEMBER2_ID, MEMBER1_ID, 1e18);
        _join(MEMBER1_ID, 1e18, MEMBER2_ID);
        _grantQuota(MEMBER1_ID, PROVIDER_ID, 1e18);
        _join(PROVIDER_ID, 1e18, MEMBER1_ID);
        _assertAttribution(MEMBER1_ID, MEMBER2_ID);
        _assertAttribution(MEMBER2_ID, PROVIDER_ID);
        _assertAttribution(PROVIDER_ID, GROUP_ID);
    }

    function _providerNotInGroup(uint256 providerId, uint256 memberId) private pure returns (bytes memory) {
        return abi.encodeWithSelector(IGroupActionJoinErrors.ProviderNotInGroup.selector, GROUP_ID, providerId, memberId);
    }

    function _assertQuotaCount(uint256 providerId, uint256 expected) private view {
        (, uint256 total) = executor.providerQuotasByProviderId(providerId, address(joinToken), GROUP_ID, 0, 0, false);
        require(total == expected, "quota count");
    }

    function _assertAttribution(uint256 memberId, uint256 expected) private view {
        (uint256 providerId, uint256 relationPhase) = executor.providerAttribution(GROUP_ID, memberId);
        require(
            providerId == expected && relationPhase == phase.currentPhase(),
            "permanent first-join attribution uses the protocol phase"
        );
        (uint256[] memory memberIds, uint256[] memory phases, uint256 total) =
            executor.memberIdsWithAttributionByProviderIdByGroupId(expected, GROUP_ID, 0, 10, false);
        require(total == memberIds.length, "relation reverse index count");
        bool found;
        for (uint256 i; i < memberIds.length; ++i) {
            if (memberIds[i] == memberId) {
                require(phases[i] == relationPhase, "reverse index returns the same phase");
                found = true;
            }
        }
        require(found, "member appears under its parent in the relation index");
    }

    function _assertGroupRoot(uint256 groupId) private view {
        (uint256 parentId, uint256 relationPhase) = executor.providerAttribution(groupId, groupId);
        require(parentId == 0 && relationPhase == 0, "group owner is the implicit root");
    }
}
