// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IGroupActionExecutorErrors} from "../src/interfaces/IGroupActionExecutor.sol";

import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {IGroupJoinErrors, JoinInfo, ProviderQuotaInfo} from "../src/interfaces/IGroupJoin.sol";
import {IGroupManagerErrors} from "../src/interfaces/IGroupManager.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";

contract GroupActionJoinTest is GroupActionExecutorTestBase {
    function testFuzzOwnCommunityJoinTokenNeedsNoReceiptReads(bool exitAll) external {
        joinToken = token;
        _deployFreshExecutor();
        _createAction(ACTION_ID);
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);
        vm.mockCallRevert(address(token), abi.encodeWithSignature("balanceOf(address)"), bytes("unexpected receipt read"));
        _join(MEMBER1_ID, 100e18, 0);
        if (exitAll) _exit(MEMBER1_ID);
        else _withdraw(MEMBER1_ID, 100e18);
        vm.clearMockedCalls();
        require(token.balanceOf(MEMBER1) == 100e18, "full refund");
        require(groupJoin.joinedAmountByActionId(address(token), 2, ACTION_ID) == 0, "participation cleared");
    }

    function testQuotaChecksReceiptsEvenWhenUsingCommunityToken() external {
        joinToken = token;
        _fundJoinTokenFor(GROUP_OWNER, 100e18);
        joinToken.setTransferFeeBps(1000);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.InexactJoinTokenTransfer.selector, 100e18, 90e18));
        _grantQuota(GROUP_ID, MEMBER1_ID, 100e18);
        (, uint256 count) = groupJoin.quotaTokenAddressesByMemberId(MEMBER1_ID, 0, 1, false);
        require(count == 0, "failed deposit rolls back member index");
        joinToken.setTransferFeeBps(0);
        _grantQuota(GROUP_ID, MEMBER1_ID, 100e18);
        joinToken.setTransferFeeBps(1000);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.InexactJoinTokenTransfer.selector, 100e18, 90e18));
        _quotaRemove(GROUP_ID, MEMBER1_ID);
        require(groupJoin.providerQuota(address(token), GROUP_ID, GROUP_ID, MEMBER1_ID).unusedAmount == 100e18, "refund rolled back");
    }

    function testFuzzRefundRejectsTaxAndPreservesAccounting(uint8 seed) external {
        uint256 route = seed % 4;
        _openJoinPhase();
        address recipient = route < 2 ? MEMBER1 : PROVIDER;
        if (route >= 2) _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(recipient, 100e18);
        if (route < 2) _join(MEMBER1_ID, 100e18, 0);
        else _grantQuota(PROVIDER_ID, MEMBER2_ID, 100e18);
        joinToken.setTransferFeeBps(1000);

        vm.prank(recipient);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.InexactJoinTokenTransfer.selector, 100e18, 90e18));
        if (route == 0) groupJoin.withdraw(address(token), ACTION_ID, MEMBER1_ID, 100e18);
        else if (route == 1) groupJoin.exit(address(token), ACTION_ID, MEMBER1_ID);
        else if (route == 2) {
            groupJoin.removeProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID));
        } else {
            groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(100e18));
        }

        require(joinToken.balanceOf(recipient) == 0, "refund rolls back");
        require(joinToken.balanceOf(address(groupJoin)) == 100e18, "deposit preserved");
        if (route < 2) {
            require(groupJoin.joinedAmountByActionId(address(token), 2, ACTION_ID) == 100e18, "participation preserved");
        } else {
            (ProviderQuotaInfo[] memory grants, uint256 total) =
                groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_ID, 0, 10, false);
            require(total == 1 && grants[0].quotaAmount == 100e18, "quota preserved");
        }
    }

    function testJoinRejectsTaxedOwnDepositWithoutCreditingTheMember() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);
        joinToken.setTransferFeeBps(1000);
        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.InexactJoinTokenTransfer.selector, 100e18, 90e18));
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 100e18, 0, new string[](0));
        require(groupJoin.joinedAmountByActionId(address(token), 2, ACTION_ID) == 0, "no unbacked credit");
        require(joinToken.balanceOf(MEMBER1) == 100e18, "deposit rolled back");
    }

    function testQuotaRejectsTaxedDepositWithoutCreditingTheProvider() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 100e18);
        joinToken.setTransferFeeBps(1000);
        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.InexactJoinTokenTransfer.selector, 100e18, 90e18));
        groupJoin.addProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER1_ID), _ids(100e18));
        (, uint256 total) = groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_ID, 0, 10, false);
        require(total == 0, "no unbacked quota");
        require(joinToken.balanceOf(PROVIDER) == 100e18, "deposit rolled back");
    }

    function testJoinChecksOwnerBeforeAmount() external {
        _openJoinPhase();
        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, MEMBER1_ID));
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 0, 0, new string[](0));
    }

    function testJoinRejectsUncreatedAction() external {
        _deployFreshExecutor();
        _atPhase(CREATION_PHASE + 1);

        require(memberNFT.ownerOf(GROUP_ID) == GROUP_OWNER, "inactive group owner exists");
        require(!groupManager.isGroupActive(address(token), ACTION_ID, GROUP_ID), "inactive group fixture");

        vm.prank(MEMBER1);
        vm.expectRevert(
            abi.encodeWithSelector(IActionExecutorErrors.ActionNotCreated.selector, address(token), ACTION_ID)
        );
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 1e18, 0, new string[](0));

        uint256 nonexistentGroupId = 99;
        vm.expectRevert(
            abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, nonexistentGroupId)
        );
        memberNFT.ownerOf(nonexistentGroupId);

        vm.prank(MEMBER1);
        vm.expectRevert(
            abi.encodeWithSelector(IActionExecutorErrors.ActionNotCreated.selector, address(token), ACTION_ID)
        );
        groupJoin.join(address(token), ACTION_ID, nonexistentGroupId, MEMBER1_ID, 1e18, 0, new string[](0));
    }

    function testWithdrawChecksOwnerBeforeAmount() external {
        _openJoinPhase();
        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, MEMBER1_ID));
        groupJoin.withdraw(address(token), ACTION_ID, MEMBER1_ID, 0);
    }

    function testExitChecksOwnerBeforeJoined() external {
        _openJoinPhase();
        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, MEMBER1_ID));
        groupJoin.exit(address(token), ACTION_ID, MEMBER1_ID);
    }

    function testJoinOwnAndProviderAppend() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(MEMBER1, 150e18);
        _fundJoinTokenFor(PROVIDER, 80e18);

        _join(MEMBER1_ID, 100e18, 0);
        _join(MEMBER1_ID, 50e18, 0);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 80e18);
        _join(MEMBER2_ID, 80e18, PROVIDER_ID);

        JoinInfo memory info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID);
        require(info.joinedRound == 2 && info.groupId == GROUP_ID, "member 1 round and group");
        require(
            info.ownAmount == 150e18 && info.providerAmount == 0 && info.ownAmount + info.providerAmount == 150e18,
            "member 1 amounts"
        );

        info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(info.groupId == GROUP_ID && info.ownAmount == 0 && info.providerAmount == 80e18, "member 2 provider only");
        require(info.ownAmount + info.providerAmount == 80e18, "member 2 total");

        require(
            groupJoin.joinedAmountByGroupId(address(token), 2, ACTION_ID, GROUP_ID) == 230e18,
            "group total"
        );
        require(groupJoin.joinedAmountByActionId(address(token), 2, ACTION_ID) == 230e18, "action total");
        require(joinToken.balanceOf(MEMBER1) == 0, "own tokens pulled");
        require(joinToken.balanceOf(PROVIDER) == 0, "quota tokens deposited");
        (uint256[] memory memberIds, uint256 total) =
            groupJoin.memberIdsByGroupId(address(token), 2, ACTION_ID, GROUP_ID, 0, 10, false);
        require(total == 2 && memberIds.length == 2, "member set size");
        require(memberIds[0] == MEMBER1_ID && memberIds[1] == MEMBER2_ID, "member set order");
    }

    function testIsJoinedTracksCurrentJoinPhaseAndParticipation() external {
        _atPhase(1);
        require(!executor.isJoined(address(token), ACTION_ID, MEMBER1_ID), "before join round");
        _atPhase(CREATION_PHASE);

        _openJoinPhase();
        require(!executor.isJoined(address(token), ACTION_ID, MEMBER1_ID), "not joined");

        _fundJoinTokenFor(MEMBER1, 100e18);
        _join(MEMBER1_ID, 100e18, 0);
        require(executor.isJoined(address(token), ACTION_ID, MEMBER1_ID), "own participation");

        _withdraw(MEMBER1_ID, 100e18);
        require(!executor.isJoined(address(token), ACTION_ID, MEMBER1_ID), "withdrawn");

        _fundJoinTokenFor(MEMBER1, 100e18);
        _join(MEMBER1_ID, 100e18, 0);
        _exit(MEMBER1_ID);
        require(!executor.isJoined(address(token), ACTION_ID, MEMBER1_ID), "exited");

        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 100e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 100e18);
        _join(MEMBER2_ID, 100e18, PROVIDER_ID);
        require(executor.isJoined(address(token), ACTION_ID, MEMBER2_ID), "provider-funded participation");
        require(!executor.isJoined(address(token), ACTION_ID, PROVIDER_ID), "provider itself is not joined");
    }

    function testGroupActionSnapshotTracksFirstJoinAndLastExit() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);
        _fundJoinTokenFor(MEMBER2, 80e18);
        _join(MEMBER1_ID, 100e18, 0);
        _join(MEMBER2_ID, 80e18, 0);

        _exit(MEMBER1_ID);
        (uint256[] memory actionIds, uint256 total) =
            groupJoin.actionIdsByGroupId(address(token), 2, GROUP_ID, 0, 1, false);
        require(total == 1 && actionIds[0] == ACTION_ID, "another member keeps the action indexed");

        _atPhase(4);
        _exit(MEMBER2_ID);
        (, total) = groupJoin.actionIdsByGroupId(address(token), 3, GROUP_ID, 0, 1, false);
        require(total == 0, "last exit removes the action for the current join round");
        (actionIds, total) = groupJoin.actionIdsByGroupId(address(token), 2, GROUP_ID, 0, 1, true);
        require(total == 1 && actionIds[0] == ACTION_ID, "last exit preserves the prior round");
    }

    function testProviderQuotaRemoveTakesBackTheWholeGrant() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 200e18);

        _grantQuota(PROVIDER_ID, MEMBER2_ID, 200e18);
        require(joinToken.balanceOf(address(groupJoin)) == 200e18, "quota grant deposits");

        _join(MEMBER2_ID, 150e18, PROVIDER_ID);
        require(joinToken.balanceOf(address(groupJoin)) == 200e18, "join moves no tokens");
        require(executor.isGroupMember(GROUP_ID, MEMBER2_ID), "member joined");

        (ProviderQuotaInfo[] memory grants, uint256 total) =
            groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_ID, 0, 10, false);
        require(total == 1 && grants[0].memberId == MEMBER2_ID, "grant enumerated");
        require(grants[0].quotaAmount == 200e18 && grants[0].usedAmount == 150e18, "granted and used tracked");

        uint256 providerBefore = joinToken.balanceOf(PROVIDER);
        _quotaRemove(PROVIDER_ID, MEMBER2_ID);
        require(joinToken.balanceOf(PROVIDER) - providerBefore == 200e18, "whole grant refunded");
        require(joinToken.balanceOf(address(groupJoin)) == 0, "used part leaves with the grant");

        (grants, total) =
            groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_ID, 0, 10, false);
        require(total == 0 && grants.length == 0, "removed grant leaves the list");
        require(!executor.isGroupMember(GROUP_ID, MEMBER2_ID), "without quota the member exits");

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.QuotaNotGranted.selector, GROUP_ID, PROVIDER_ID, MEMBER2_ID));
        groupJoin.removeProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID));
    }

    function testProviderQuotaUsedAmountIsScopedToCurrentGroup() external {
        _openJoinPhase();
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        _activateGroupWith(GROUP_B_ID, "group");
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _establishProvider(GROUP_B_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 200e18);

        _grantQuota(PROVIDER_ID, MEMBER2_ID, 100e18);
        _join(MEMBER2_ID, 60e18, PROVIDER_ID);
        vm.prank(PROVIDER);
        groupJoin.addProviderQuotas(address(joinToken), GROUP_B_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(100e18));

        _exit(MEMBER2_ID);
        _joinAt(GROUP_B_ID, MEMBER2_ID, 70e18, PROVIDER_ID);

        (uint256[] memory groups, uint256 groupCount) =
            groupJoin.quotaGroupIdsByMemberId(MEMBER2_ID, address(joinToken), 0, 2, false);
        require(groupCount == 2 && groups[0] == GROUP_ID && groups[1] == GROUP_B_ID, "both groups visible");
        (ProviderQuotaInfo[] memory received, uint256 receivedCount) =
            groupJoin.providerQuotasByMemberId(MEMBER2_ID, address(joinToken), groups[0], 0, 1, false);
        require(
            receivedCount == 1 && received[0].boundTokenAddress == address(0) && received[0].unusedAmount == 100e18,
            "old group restored"
        );
        (received, receivedCount) =
            groupJoin.providerQuotasByMemberId(MEMBER2_ID, address(joinToken), groups[1], 0, 1, false);
        require(
            receivedCount == 1 && received[0].boundTokenAddress == address(token) && received[0].usedAmount == 70e18,
            "new group usage isolated"
        );

        (ProviderQuotaInfo[] memory grants, uint256 total) =
            groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_ID, 0, 10, false);
        require(total == 1 && grants[0].memberId == MEMBER2_ID, "old group grant kept");
        require(grants[0].quotaAmount == 100e18 && grants[0].usedAmount == 0, "usage not attributed to the old group");

        (grants, total) =
            groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_B_ID, 0, 10, false);
        require(total == 1 && grants[0].memberId == MEMBER2_ID, "new group grant listed");
        require(grants[0].quotaAmount == 100e18 && grants[0].usedAmount == 70e18, "usage attributed to the current group");

        vm.prank(PROVIDER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(60e18));

        (grants, total) =
            groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_ID, 0, 10, false);
        require(total == 1 && grants[0].quotaAmount == 40e18 && grants[0].usedAmount == 0, "stale group grant shrinks by the withdrawn part");

        (grants, total) =
            groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_B_ID, 0, 10, false);
        require(total == 1 && grants[0].memberId == MEMBER2_ID, "current group grant untouched");
        require(grants[0].quotaAmount == 100e18 && grants[0].usedAmount == 70e18, "current group usage untouched");

        vm.prank(PROVIDER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_B_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(30e18));

        (grants, total) =
            groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_B_ID, 0, 10, false);
        require(total == 1 && grants[0].quotaAmount == 70e18 && grants[0].usedAmount == 70e18, "current group withdraw capped by availability");

        JoinInfo memory info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(
            info.joinedRound == 2 && info.ownAmount + info.providerAmount == 70e18,
            "withdraw leaves participation intact"
        );
    }

    function testProviderQuotaRemoveReleasesGrantOfLeftGroup() external {
        _openJoinPhase();
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        _activateGroupWith(GROUP_B_ID, "group");
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _establishProvider(GROUP_B_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 200e18);

        _grantQuota(PROVIDER_ID, MEMBER2_ID, 100e18);
        _join(MEMBER2_ID, 60e18, PROVIDER_ID);
        vm.prank(PROVIDER);
        groupJoin.addProviderQuotas(address(joinToken), GROUP_B_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(100e18));
        _exit(MEMBER2_ID);
        _joinAt(GROUP_B_ID, MEMBER2_ID, 70e18, PROVIDER_ID);

        uint256 providerBefore = joinToken.balanceOf(PROVIDER);
        _quotaRemove(PROVIDER_ID, MEMBER2_ID);
        require(joinToken.balanceOf(PROVIDER) - providerBefore == 100e18, "stale grant refunded in full");

        (ProviderQuotaInfo[] memory grants, uint256 total) =
            groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_ID, 0, 10, false);
        require(total == 0, "released stale grant leaves the list");

        (grants, total) =
            groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_B_ID, 0, 10, false);
        require(total == 1 && grants[0].memberId == MEMBER2_ID, "current group grant untouched");
        require(grants[0].quotaAmount == 100e18 && grants[0].usedAmount == 70e18, "current group usage untouched");
    }

    function testProviderQuotaWithdrawIsPartialAndKeepsParticipation() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 100e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 100e18);
        _join(MEMBER2_ID, 40e18, PROVIDER_ID);

        vm.prank(PROVIDER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(40e18));
        (ProviderQuotaInfo[] memory grants, uint256 total) =
            groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_ID, 0, 10, false);
        require(total == 1 && grants[0].memberId == MEMBER2_ID, "partially withdrawn grant stays listed");
        require(grants[0].quotaAmount == 60e18 && grants[0].usedAmount == 40e18, "withdraw only takes the unused part");

        vm.prank(PROVIDER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(20e18));
        (grants, total) =
            groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_ID, 0, 10, false);
        require(total == 1 && grants[0].quotaAmount == 40e18 && grants[0].usedAmount == 40e18, "fully used grant stays listed");

        (ProviderQuotaInfo[] memory quotas, uint256 count) =
            groupJoin.providerQuotasByMemberId(MEMBER2_ID, address(joinToken), GROUP_ID, 0, 1, false);
        require(count == 1 && quotas[0].unusedAmount == 0, "fully used grant stays in member list");
        require(quotas[0].usedAmount == 40e18, "used amount retained");
        require(
            quotas[0].boundTokenAddress == address(token) && quotas[0].boundActionId == ACTION_ID,
            "fully used grant keeps its action"
        );

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.InsufficientProviderQuota.selector, PROVIDER_ID, MEMBER2_ID, 1, 0));
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(1));

        JoinInfo memory info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(
            info.joinedRound == 2 && info.ownAmount + info.providerAmount == 40e18,
            "withdraw leaves participation intact"
        );
    }

    function testProviderQuotaWithdrawDropsAnUnusedRow() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 50e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 50e18);

        (ProviderQuotaInfo[] memory quotas, uint256 count) =
            groupJoin.providerQuotasByMemberId(MEMBER2_ID, address(joinToken), GROUP_ID, 0, 1, false);
        require(count == 1 && quotas[0].groupId == GROUP_ID, "quota indexes its group");
        require(quotas[0].boundTokenAddress == address(0) && quotas[0].unusedAmount == 50e18, "quota starts unbound");

        vm.prank(PROVIDER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(50e18));
        (, uint256 total) =
            groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_ID, 0, 10, false);
        require(total == 0, "withdrawn unused grant leaves the list");
        (quotas, count) =
            groupJoin.providerQuotasByMemberId(MEMBER2_ID, address(joinToken), GROUP_ID, 0, 1, true);
        require(count == 0 && quotas.length == 0, "withdrawn grant leaves member index");
        ProviderQuotaInfo memory info = groupJoin.providerQuota(address(joinToken), GROUP_ID, PROVIDER_ID, MEMBER2_ID);
        require(info.quotaAmount == 0 && info.usedAmount == 0 && info.boundTokenAddress == address(0), "empty lookup");
    }

    function testProviderQuotaAddAfterRemoveStartsFromZero() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 200e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 100e18);
        _join(MEMBER2_ID, 60e18, PROVIDER_ID);

        _quotaRemove(PROVIDER_ID, MEMBER2_ID);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 25e18);

        (ProviderQuotaInfo[] memory grants, uint256 total) =
            groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_ID, 0, 10, false);
        require(total == 1 && grants[0].memberId == MEMBER2_ID, "regrant listed");
        require(grants[0].quotaAmount == 25e18 && grants[0].usedAmount == 0, "regrant starts from zero");

        _join(MEMBER2_ID, 25e18, PROVIDER_ID);
        vm.prank(MEMBER2);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupJoinErrors.InsufficientProviderQuota.selector, PROVIDER_ID, MEMBER2_ID, 1, 0)
        );
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, 1, PROVIDER_ID, new string[](0));
    }

    function testJoinRejectsAmountAboveProviderQuota() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 100e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 50e18);

        vm.prank(MEMBER2);
        vm.expectRevert(
            abi.encodeWithSelector(
                IGroupJoinErrors.InsufficientProviderQuota.selector, PROVIDER_ID, MEMBER2_ID, 80e18, 50e18
            )
        );
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, 80e18, PROVIDER_ID, new string[](0));
    }

    function testExitReturnsOwnAndRestoresProviderQuota() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER2, 20e18);
        _fundJoinTokenFor(PROVIDER, 150e18);
        _join(MEMBER2_ID, 20e18, 0);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 150e18);
        _join(MEMBER2_ID, 150e18, PROVIDER_ID);
        require(joinToken.balanceOf(address(groupJoin)) == 170e18, "GroupJoin holds own and provider parts");

        uint256 memberBefore = joinToken.balanceOf(MEMBER2);
        _exit(MEMBER2_ID);
        require(joinToken.balanceOf(MEMBER2) - memberBefore == 20e18, "own part returned");
        require(joinToken.balanceOf(address(groupJoin)) == 150e18, "provider part stays in the contract");

        JoinInfo memory info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(info.joinedRound == 0 && info.ownAmount + info.providerAmount == 0, "membership cleared");

        (ProviderQuotaInfo[] memory grants, uint256 total) =
            groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_ID, 0, 10, false);
        require(total == 1 && grants[0].memberId == MEMBER2_ID, "grant enumerated");
        require(grants[0].quotaAmount == 150e18 && grants[0].usedAmount == 0, "invested restored as quota");

        _join(MEMBER2_ID, 150e18, PROVIDER_ID);
        require(joinToken.balanceOf(address(groupJoin)) == 150e18, "re-join moves no new tokens");
        info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(info.joinedRound == 2 && info.ownAmount + info.providerAmount == 150e18, "restored quota reused");
    }

    function testWithdrawPartialKeepsStateAndFullWithdrawAutoExits() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);
        _fundJoinTokenFor(MEMBER2, 10e18);
        _fundJoinTokenFor(PROVIDER, 150e18);
        _join(MEMBER1_ID, 100e18, 0);
        _join(MEMBER2_ID, 10e18, 0);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 150e18);
        _join(MEMBER2_ID, 150e18, PROVIDER_ID);

        _withdraw(MEMBER1_ID, 40e18);
        JoinInfo memory info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID);
        require(
            info.joinedRound == 2 && info.ownAmount + info.providerAmount == 60e18, "partial withdraw stays joined"
        );

        _withdraw(MEMBER1_ID, 60e18);
        info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID);
        require(info.joinedRound == 0 && info.ownAmount + info.providerAmount == 0, "full own withdraw without provider exits");

        _withdraw(MEMBER2_ID, 10e18);
        info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(info.joinedRound == 2 && info.ownAmount + info.providerAmount == 150e18, "provider keeps membership alive");

        info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID);
        require(info.joinedRound == 0 && info.ownAmount + info.providerAmount == 0, "full exit leaves no history in this round");
    }

    function testProviderQuotaWithdrawLeavesParticipationIntact() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 150e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 150e18);
        _join(MEMBER2_ID, 100e18, PROVIDER_ID);

        uint256 before = joinToken.balanceOf(PROVIDER);
        vm.prank(PROVIDER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(50e18));
        require(joinToken.balanceOf(PROVIDER) - before == 50e18, "unused quota paid out");
        JoinInfo memory info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(
            info.joinedRound == 2 && info.ownAmount + info.providerAmount == 100e18, "participation untouched"
        );
        require(executor.isGroupMember(GROUP_ID, MEMBER2_ID), "member stays joined");

        before = joinToken.balanceOf(PROVIDER);
        _quotaRemove(PROVIDER_ID, MEMBER2_ID);
        require(joinToken.balanceOf(PROVIDER) - before == 100e18, "revoke returns the used part");
        info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(info.joinedRound == 0 && info.ownAmount + info.providerAmount == 0, "revoke without quota exits");
    }

    function testJoinRejectsUnboundedVerificationValues() external {
        string[] memory keys = new string[](1);
        keys[0] = "k";
        string[] memory descriptions = new string[](1);
        descriptions[0] = "d";
        _deployFreshExecutor();
        vm.prank(address(submit));
        executor.onProposalCreated(address(token), ACTION_ID, _targetDataWithSchema(keys, descriptions));

        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);

        string[] memory values = new string[](17);
        for (uint256 i = 0; i < 17; i++) {
            values[i] = "v";
        }
        vm.prank(MEMBER1);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupJoinErrors.TooManyVerificationValues.selector, 17, 16)
        );
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 1e18, 0, values);

        string[] memory longValues = new string[](1);
        longValues[0] = string(new bytes(1025));
        vm.prank(MEMBER1);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupJoinErrors.VerificationValueTooLong.selector, 0, 1025, 1024)
        );
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 1e18, 0, longValues);
    }

    function testJoinReverts() external {
        _openJoinPhase();

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.ZeroParticipationAmount.selector));
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 0, 0, new string[](0));

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.ZeroGroupId.selector));
        groupJoin.join(address(token), ACTION_ID, 0, MEMBER1_ID, 1e18, 0, new string[](0));

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.GroupNotExist.selector, uint256(99)));
        groupJoin.join(address(token), ACTION_ID, 99, MEMBER1_ID, 1e18, 0, new string[](0));

        _fundJoinTokenFor(MEMBER1, 10e18);
        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.BelowMinJoinAmount.selector, 5e17, 1e18));
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 5e17, 0, new string[](0));

        _join(MEMBER1_ID, 1e18, 0);
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        _activateGroupWith(GROUP_B_ID, "group");
        vm.prank(MEMBER1);
        vm.expectRevert(
            abi.encodeWithSelector(
                IGroupJoinErrors.AlreadyInOtherGroup.selector, MEMBER1_ID, GROUP_ID, GROUP_B_ID
            )
        );
        groupJoin.join(address(token), ACTION_ID, GROUP_B_ID, MEMBER1_ID, 1e18, 0, new string[](0));
    }

    function testActionMinimumFollowsEachFundingSourceAcrossGroups() external {
        _openJoinPhase();
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        _activateGroupWith(GROUP_B_ID, "b");
        _fundJoinTokenFor(MEMBER2, 60e18);
        _fundJoinTokenFor(PROVIDER, 60e18);
        require(executor.minJoinAmount(address(token), ACTION_ID) == 1e18, "action minimum");
        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.BelowMinJoinAmount.selector, 1e18 - 1, 1e18));
        groupJoin.join(address(token), ACTION_ID, GROUP_B_ID, MEMBER2_ID, 1e18 - 1, 0, new string[](0));

        _joinAt(GROUP_B_ID, MEMBER2_ID, 1e18, 0);
        _joinAt(GROUP_B_ID, MEMBER2_ID, 1, 0);
        _joinAt(GROUP_B_ID, PROVIDER_ID, 60e18, 0);
        _joinAt(GROUP_B_ID, MEMBER2_ID, 58e18, 0);
        require(groupJoin.joinedAmountByGroupId(address(token), 2, ACTION_ID, GROUP_B_ID) == 119e18 + 1, "group total");
    }

    function testEachFundingSourceMustMeetMinimum() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 10e18);
        _fundJoinTokenFor(MEMBER2, 10e18);
        _fundJoinTokenFor(PROVIDER, 10e18);
        _establishProvider(GROUP_ID, PROVIDER_ID);

        _join(MEMBER1_ID, 1e18, 0);
        _join(MEMBER1_ID, 1, 0);
        require(
            groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID).ownAmount == 1e18 + 1,
            "small own top-up keeps an already qualifying bucket"
        );

        _grantQuota(PROVIDER_ID, MEMBER2_ID, 2e18);

        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.BelowMinJoinAmount.selector, 1e18 - 1, 1e18));
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, 1e18 - 1, PROVIDER_ID, new string[](0));

        _join(MEMBER2_ID, 1e18, PROVIDER_ID);
        _join(MEMBER2_ID, 1, PROVIDER_ID);
        require(
            groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID).providerAmount == 1e18 + 1,
            "small provider top-up keeps an already qualifying bucket"
        );

        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.BelowMinJoinAmount.selector, 1, 1e18));
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, 1, 0, new string[](0));
    }

    function testWithdrawCannotLeaveOwnBelowMinimum() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 3e18);
        _join(MEMBER1_ID, 3e18, 0);

        vm.prank(MEMBER1);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionExecutorErrors.WithdrawBelowMinJoinAmount.selector, 1e18 - 1, 1e18)
        );
        groupJoin.withdraw(address(token), ACTION_ID, MEMBER1_ID, 2e18 + 1);
        require(
            groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID).ownAmount == 3e18,
            "rejected withdrawal leaves the balance"
        );

        _withdraw(MEMBER1_ID, 2e18);
        JoinInfo memory info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID);
        require(info.joinedRound == 2 && info.ownAmount == 1e18, "withdrawal may leave the minimum");

        _withdraw(MEMBER1_ID, 1e18);
        info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID);
        require(info.joinedRound == 0 && info.ownAmount == 0, "full own withdrawal still exits");
    }

    function testZeroOwnBucketAllowedWhileProviderFundsRemain() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(MEMBER2, 2e18);
        _fundJoinTokenFor(PROVIDER, 1e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 1e18);
        _join(MEMBER2_ID, 1e18, 0);
        _join(MEMBER2_ID, 1e18, PROVIDER_ID);

        _withdraw(MEMBER2_ID, 1e18);
        JoinInfo memory info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(
            info.joinedRound == 2 && info.ownAmount == 0 && info.providerAmount == 1e18,
            "provider bucket keeps membership"
        );
        require(executor.isJoined(address(token), ACTION_ID, MEMBER2_ID), "still joined");

        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.BelowMinJoinAmount.selector, 1, 1e18));
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, 1, 0, new string[](0));

        _join(MEMBER2_ID, 1e18, 0);
        info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(info.ownAmount == 1e18 && info.providerAmount == 1e18, "own bucket must re-enter at the minimum");
    }

    function testQuotaRevokeKeepsOwnBucketAndAllowsNewProviderWithoutRewritingHistory() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(MEMBER2, 1e18);
        _fundJoinTokenFor(PROVIDER, 2e18);
        _fundJoinTokenFor(GROUP_OWNER, 3e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 2e18);
        _grantQuota(GROUP_ID, MEMBER2_ID, 3e18);
        _join(MEMBER2_ID, 1e18, 0);
        _join(MEMBER2_ID, 2e18, PROVIDER_ID);

        _atPhase(4);
        vote.setVotesNum(address(token), 3, 1000e18);
        vote.setVotesNumByProposalId(address(token), 3, ACTION_ID, 1000e18);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupJoinErrors.ProviderSourceConflict.selector, MEMBER2_ID, PROVIDER_ID, GROUP_ID)
        );
        _join(MEMBER2_ID, 1e18, GROUP_ID);
        _quotaRemove(PROVIDER_ID, MEMBER2_ID);
        JoinInfo memory info = groupJoin.joinInfo(address(token), 3, ACTION_ID, MEMBER2_ID);
        require(
            info.joinedRound == 2 && info.ownAmount == 1e18 && info.providerId == 0 && info.providerAmount == 0,
            "own floor survives quota revoke"
        );
        require(executor.isJoined(address(token), ACTION_ID, MEMBER2_ID), "not force exited");
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.BelowMinJoinAmount.selector, 1, 1e18));
        _join(MEMBER2_ID, 1, GROUP_ID);
        _join(MEMBER2_ID, 1e18, GROUP_ID);
        info = groupJoin.joinInfo(address(token), 3, ACTION_ID, MEMBER2_ID);
        require(info.providerId == GROUP_ID && info.providerAmount == 1e18, "replacement provider");
        require(info.joinedRound == 2 && info.ownAmount == 1e18, "continued membership");
        info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(info.providerId == PROVIDER_ID && info.providerAmount == 2e18, "original provider in closed round");
    }

    function testQuotaGrantAndWithdrawalAreIndependentOfActionMinimum() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 2e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 1e18 - 1);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.BelowMinJoinAmount.selector, 1e18 - 1, 1e18));
        _join(MEMBER2_ID, 1e18 - 1, PROVIDER_ID);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 2);
        vm.prank(PROVIDER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(2));
        (ProviderQuotaInfo[] memory quotas, uint256 count) =
            groupJoin.providerQuotasByMemberId(MEMBER2_ID, address(joinToken), GROUP_ID, 0, 2, false);
        require(count == 1 && quotas[0].quotaAmount == 1e18 - 1, "small remainder after top-up");
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 1);
        _join(MEMBER2_ID, 1e18, PROVIDER_ID);
        require(executor.isJoined(address(token), ACTION_ID, MEMBER2_ID), "joined at minimum");
    }

    function testProviderQuotaWithdrawUsesTotalWhenUsedExists() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 3e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 3e18);
        _join(MEMBER2_ID, 2e18, PROVIDER_ID);

        vm.prank(PROVIDER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(0.5e18));

        (ProviderQuotaInfo[] memory grants, uint256 total) =
            groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_ID, 0, 10, false);
        require(total == 1 && grants[0].memberId == MEMBER2_ID, "remaining grant stays listed");
        require(grants[0].quotaAmount == 2.5e18 && grants[0].usedAmount == 2e18, "total quota, not unused quota, is checked");
        require(grants[0].unusedAmount == 0.5e18, "unused remainder may be below the minimum");
        require(
            groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID).providerAmount == 2e18,
            "participation stays"
        );
    }

    function testWithdrawAndExitGuards() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(MEMBER1, 10e18);
        _join(MEMBER1_ID, 1e18, 0);

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.ZeroParticipationAmount.selector));
        groupJoin.withdraw(address(token), ACTION_ID, MEMBER1_ID, 0);

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.WithdrawAmountExceeded.selector, 2e18, 1e18));
        groupJoin.withdraw(address(token), ACTION_ID, MEMBER1_ID, 2e18);

        vm.prank(MEMBER2);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupJoinErrors.NotJoined.selector, address(token), ACTION_ID, MEMBER2_ID)
        );
        groupJoin.exit(address(token), ACTION_ID, MEMBER2_ID);

        _fundJoinTokenFor(PROVIDER, 1e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 1e18);
        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.ZeroQuotaAmount.selector, MEMBER2_ID));
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(0));
    }

    function testProviderQuotaWithdrawAmountExceeded() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 2e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 2e18);
        _join(MEMBER2_ID, 1e18, PROVIDER_ID);

        vm.prank(PROVIDER);
        vm.expectRevert(
            abi.encodeWithSelector(
                IGroupJoinErrors.InsufficientProviderQuota.selector, PROVIDER_ID, MEMBER2_ID, 1e18 + 1, 1e18
            )
        );
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(1e18 + 1));
    }

    function testProviderQuotaReverts() external {
        _openJoinPhase();
        _fundJoinTokenFor(PROVIDER, 100e18);

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.ZeroGroupId.selector));
        groupJoin.addProviderQuotas(address(joinToken), 0, PROVIDER_ID, _ids(MEMBER2_ID), _ids(1e18));

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.ZeroGroupId.selector));
        groupJoin.removeProviderQuotas(address(joinToken), 0, PROVIDER_ID, _ids(MEMBER2_ID));

        uint256[] memory memberIds = new uint256[](2);
        memberIds[0] = MEMBER2_ID;
        memberIds[1] = PROVIDER_ID;
        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.QuotaArrayLengthMismatch.selector, 2, 1));
        groupJoin.addProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, memberIds, _ids(1e18));

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.ZeroGroupId.selector));
        groupJoin.addProviderQuotas(address(joinToken), 0, PROVIDER_ID, memberIds, _ids(1e18));

        vm.prank(PROVIDER);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupJoinErrors.QuotaMemberIsProvider.selector, PROVIDER_ID)
        );
        groupJoin.addProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(PROVIDER_ID), _ids(1e18));

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.QuotaMemberIsGroupOwner.selector, GROUP_ID));
        groupJoin.addProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(GROUP_ID), _ids(0));

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.ZeroQuotaAmount.selector, MEMBER2_ID));
        groupJoin.addProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(0));

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, uint256(0)));
        groupJoin.addProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(0), _ids(1e18));

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.ProviderNotInGroup.selector, GROUP_ID, PROVIDER_ID, MEMBER2_ID));
        groupJoin.addProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(1e18));

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.QuotaNotGranted.selector, GROUP_ID, PROVIDER_ID, MEMBER2_ID));
        groupJoin.removeProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID));

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, PROVIDER_ID));
        groupJoin.addProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(1e18));

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, PROVIDER_ID));
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(1e18));
    }
}
