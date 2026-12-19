// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {IGroupActionJoinErrors, JoinInfo} from "../src/interfaces/IGroupActionJoin.sol";
import {IGroupManagerErrors} from "../src/interfaces/IGroupManager.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";

contract GroupActionJoinTest is GroupActionExecutorTestBase {
    function testFuzzCommunityJoinTokenNeedsNoReceiptReads(uint8 seed) external {
        joinToken = token;
        _deployFreshExecutor();
        _createAction(ACTION_ID);
        _openJoinPhase();
        uint256 route = seed % 4;
        address recipient = route < 2 ? MEMBER1 : PROVIDER;
        if (route >= 2) _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(recipient, 100e18);
        vm.mockCallRevert(address(token), abi.encodeWithSignature("balanceOf(address)"), bytes("unexpected receipt read"));

        if (route < 2) _join(MEMBER1_ID, 100e18, 0);
        else _grantQuota(PROVIDER_ID, MEMBER2_ID, 100e18);
        vm.prank(recipient);
        if (route == 0) executor.withdraw(address(token), ACTION_ID, MEMBER1_ID, 100e18);
        else if (route == 1) executor.exit(address(token), ACTION_ID, MEMBER1_ID);
        else if (route == 2) {
            executor.removeProviderQuota(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID));
        } else {
            executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, PROVIDER_ID, 100e18);
        }

        vm.clearMockedCalls();
        require(token.balanceOf(recipient) == 100e18, "full refund");
        require(executor.joinedAmountByActionId(address(token), 2, ACTION_ID) == 0, "participation cleared");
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
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.InexactJoinTokenTransfer.selector, 100e18, 90e18));
        if (route == 0) executor.withdraw(address(token), ACTION_ID, MEMBER1_ID, 100e18);
        else if (route == 1) executor.exit(address(token), ACTION_ID, MEMBER1_ID);
        else if (route == 2) {
            executor.removeProviderQuota(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID));
        } else {
            executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, PROVIDER_ID, 100e18);
        }

        require(joinToken.balanceOf(recipient) == 0, "refund rolls back");
        require(joinToken.balanceOf(address(executor)) == 100e18, "deposit preserved");
        if (route < 2) {
            require(executor.joinedAmountByActionId(address(token), 2, ACTION_ID) == 100e18, "participation preserved");
        } else {
            (, uint256[] memory amounts,, uint256 total) =
                executor.providerQuotas(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 10, false);
            require(total == 1 && amounts[0] == 100e18, "quota preserved");
        }
    }

    function testJoinRejectsTaxedOwnDepositWithoutCreditingTheMember() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);
        joinToken.setTransferFeeBps(1000);
        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.InexactJoinTokenTransfer.selector, 100e18, 90e18));
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 100e18, 0, new string[](0));
        require(executor.joinedAmountByActionId(address(token), 2, ACTION_ID) == 0, "no unbacked credit");
        require(joinToken.balanceOf(MEMBER1) == 100e18, "deposit rolled back");
    }

    function testQuotaRejectsTaxedDepositWithoutCreditingTheProvider() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 100e18);
        joinToken.setTransferFeeBps(1000);
        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.InexactJoinTokenTransfer.selector, 100e18, 90e18));
        executor.addProviderQuota(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, _ids(MEMBER1_ID), _ids(100e18));
        (,,, uint256 total) = executor.providerQuotas(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 0, "no unbacked quota");
        require(joinToken.balanceOf(PROVIDER) == 100e18, "deposit rolled back");
    }

    function testJoinChecksOwnerBeforeAmount() external {
        _openJoinPhase();
        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, MEMBER1_ID));
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 0, 0, new string[](0));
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
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 1e18, 0, new string[](0));

        uint256 nonexistentGroupId = 99;
        vm.expectRevert(
            abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, nonexistentGroupId)
        );
        memberNFT.ownerOf(nonexistentGroupId);

        vm.prank(MEMBER1);
        vm.expectRevert(
            abi.encodeWithSelector(IActionExecutorErrors.ActionNotCreated.selector, address(token), ACTION_ID)
        );
        executor.join(address(token), ACTION_ID, nonexistentGroupId, MEMBER1_ID, 1e18, 0, new string[](0));
    }

    function testWithdrawChecksOwnerBeforeAmount() external {
        _openJoinPhase();
        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, MEMBER1_ID));
        executor.withdraw(address(token), ACTION_ID, MEMBER1_ID, 0);
    }

    function testExitChecksOwnerBeforeJoined() external {
        _openJoinPhase();
        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, MEMBER1_ID));
        executor.exit(address(token), ACTION_ID, MEMBER1_ID);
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

        JoinInfo memory info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID);
        require(info.joinedRound == 2 && info.groupId == GROUP_ID, "member 1 round and group");
        require(
            info.ownAmount == 150e18 && info.providerAmount == 0 && info.ownAmount + info.providerAmount == 150e18,
            "member 1 amounts"
        );

        info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(info.groupId == GROUP_ID && info.ownAmount == 0 && info.providerAmount == 80e18, "member 2 provider only");
        require(info.ownAmount + info.providerAmount == 80e18, "member 2 total");

        require(
            executor.joinedAmountByGroupId(address(token), 2, ACTION_ID, GROUP_ID) == 230e18,
            "group total"
        );
        require(executor.joinedAmountByActionId(address(token), 2, ACTION_ID) == 230e18, "action total");
        require(joinToken.balanceOf(MEMBER1) == 0, "own tokens pulled");
        require(joinToken.balanceOf(PROVIDER) == 0, "quota tokens deposited");
        (uint256[] memory memberIds, uint256 total) =
            executor.memberIdsByGroupId(address(token), 2, ACTION_ID, GROUP_ID, 0, 10, false);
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
            executor.joinedActionIdsByGroupId(address(token), GROUP_ID, 2, 0, 1, false);
        require(total == 1 && actionIds[0] == ACTION_ID, "another member keeps the action indexed");

        _atPhase(4);
        _exit(MEMBER2_ID);
        (, total) = executor.joinedActionIdsByGroupId(address(token), GROUP_ID, 3, 0, 1, false);
        require(total == 0, "last exit removes the action for the current join round");
        (actionIds, total) = executor.joinedActionIdsByGroupId(address(token), GROUP_ID, 2, 0, 1, true);
        require(total == 1 && actionIds[0] == ACTION_ID, "last exit preserves the prior round");
    }

    function testProviderQuotaRemoveTakesBackTheWholeGrant() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 200e18);

        _grantQuota(PROVIDER_ID, MEMBER2_ID, 200e18);
        require(joinToken.balanceOf(address(executor)) == 200e18, "quota grant deposits");

        _join(MEMBER2_ID, 150e18, PROVIDER_ID);
        require(joinToken.balanceOf(address(executor)) == 200e18, "join moves no tokens");
        require(executor.isGroupMember(GROUP_ID, MEMBER2_ID), "member joined");

        (uint256[] memory memberIds, uint256[] memory quotaAmounts, uint256[] memory used, uint256 total) =
            executor.providerQuotas(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && memberIds[0] == MEMBER2_ID, "grant enumerated");
        require(quotaAmounts[0] == 200e18 && used[0] == 150e18, "granted and used tracked");

        uint256 providerBefore = joinToken.balanceOf(PROVIDER);
        _quotaRemove(PROVIDER_ID, MEMBER2_ID);
        require(joinToken.balanceOf(PROVIDER) - providerBefore == 200e18, "whole grant refunded");
        require(joinToken.balanceOf(address(executor)) == 0, "used part leaves with the grant");

        (memberIds, quotaAmounts, used, total) =
            executor.providerQuotas(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 0 && quotaAmounts.length == 0, "removed grant leaves the list");
        require(!executor.isGroupMember(GROUP_ID, MEMBER2_ID), "without quota the member exits");

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.QuotaNotGranted.selector, GROUP_ID, PROVIDER_ID, MEMBER2_ID));
        executor.removeProviderQuota(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID));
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
        executor.addProviderQuota(address(token), ACTION_ID, GROUP_B_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(100e18));

        _exit(MEMBER2_ID);
        _joinAt(GROUP_B_ID, MEMBER2_ID, 70e18, PROVIDER_ID);

        (uint256[] memory ids, uint256[] memory quotaAmounts, uint256[] memory used, uint256 total) =
            executor.providerQuotas(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && ids[0] == MEMBER2_ID, "old group grant kept");
        require(quotaAmounts[0] == 100e18 && used[0] == 0, "usage not attributed to the old group");

        (ids, quotaAmounts, used, total) =
            executor.providerQuotas(address(token), ACTION_ID, GROUP_B_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && ids[0] == MEMBER2_ID, "new group grant listed");
        require(quotaAmounts[0] == 100e18 && used[0] == 70e18, "usage attributed to the current group");

        vm.prank(PROVIDER);
        executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, PROVIDER_ID, 60e18);

        (ids, quotaAmounts, used, total) =
            executor.providerQuotas(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && quotaAmounts[0] == 40e18 && used[0] == 0, "stale group grant shrinks by the withdrawn part");

        (ids, quotaAmounts, used, total) =
            executor.providerQuotas(address(token), ACTION_ID, GROUP_B_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && ids[0] == MEMBER2_ID, "current group grant untouched");
        require(quotaAmounts[0] == 100e18 && used[0] == 70e18, "current group usage untouched");

        vm.prank(PROVIDER);
        executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_B_ID, MEMBER2_ID, PROVIDER_ID, 30e18);

        (ids, quotaAmounts, used, total) =
            executor.providerQuotas(address(token), ACTION_ID, GROUP_B_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && quotaAmounts[0] == 70e18 && used[0] == 70e18, "current group withdraw capped by availability");

        JoinInfo memory info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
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
        executor.addProviderQuota(address(token), ACTION_ID, GROUP_B_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(100e18));
        _exit(MEMBER2_ID);
        _joinAt(GROUP_B_ID, MEMBER2_ID, 70e18, PROVIDER_ID);

        uint256 providerBefore = joinToken.balanceOf(PROVIDER);
        _quotaRemove(PROVIDER_ID, MEMBER2_ID);
        require(joinToken.balanceOf(PROVIDER) - providerBefore == 100e18, "stale grant refunded in full");

        (uint256[] memory ids, uint256[] memory quotaAmounts, uint256[] memory used, uint256 total) =
            executor.providerQuotas(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 0, "released stale grant leaves the list");

        (ids, quotaAmounts, used, total) =
            executor.providerQuotas(address(token), ACTION_ID, GROUP_B_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && ids[0] == MEMBER2_ID, "current group grant untouched");
        require(quotaAmounts[0] == 100e18 && used[0] == 70e18, "current group usage untouched");
    }

    function testProviderQuotaWithdrawIsPartialAndKeepsParticipation() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 100e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 100e18);
        _join(MEMBER2_ID, 40e18, PROVIDER_ID);

        vm.prank(PROVIDER);
        executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, PROVIDER_ID, 40e18);
        (uint256[] memory ids, uint256[] memory quotaAmounts, uint256[] memory used, uint256 total) =
            executor.providerQuotas(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && ids[0] == MEMBER2_ID, "partially withdrawn grant stays listed");
        require(quotaAmounts[0] == 60e18 && used[0] == 40e18, "withdraw only takes the unused part");

        vm.prank(PROVIDER);
        executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, PROVIDER_ID, 20e18);
        (ids, quotaAmounts, used, total) =
            executor.providerQuotas(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && quotaAmounts[0] == 40e18 && used[0] == 40e18, "fully used grant stays listed");

        (uint256[] memory groupIds, uint256 groupCount) = executor.groupIdsWithQuotaByProviderId(
            address(token), PROVIDER_ID, 0, 1, false
        );
        require(groupCount == 1 && groupIds[0] == GROUP_ID, "fully used grant keeps its group");
        (uint256[] memory actionIds, uint256 actionCount) = executor.actionIdsWithQuotaByProviderIdByGroupId(
            address(token), PROVIDER_ID, GROUP_ID, 0, 1, true
        );
        require(actionCount == 1 && actionIds[0] == ACTION_ID, "fully used grant keeps its action");

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.InsufficientProviderQuota.selector, PROVIDER_ID, 1, 0));
        executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, PROVIDER_ID, 1);

        JoinInfo memory info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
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

        (uint256[] memory groupIds, uint256 groupCount) = executor.groupIdsWithQuotaByProviderId(
            address(token), PROVIDER_ID, 0, 1, false
        );
        require(groupCount == 1 && groupIds[0] == GROUP_ID, "quota indexes its group");
        (uint256[] memory actionIds, uint256 actionCount) = executor.actionIdsWithQuotaByProviderIdByGroupId(
            address(token), PROVIDER_ID, GROUP_ID, 0, 1, true
        );
        require(actionCount == 1 && actionIds[0] == ACTION_ID, "quota indexes its action");

        vm.prank(PROVIDER);
        executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, PROVIDER_ID, 50e18);
        (, , , uint256 total) =
            executor.providerQuotas(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 0, "withdrawn unused grant leaves the list");
        (, groupCount) = executor.groupIdsWithQuotaByProviderId(address(token), PROVIDER_ID, 0, 0, false);
        (, actionCount) = executor.actionIdsWithQuotaByProviderIdByGroupId(
            address(token), PROVIDER_ID, GROUP_ID, 0, 0, false
        );
        require(groupCount == 0 && actionCount == 0, "withdrawing the last quota removes both entries");
    }

    function testProviderQuotaAddAfterRemoveStartsFromZero() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 200e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 100e18);
        _join(MEMBER2_ID, 60e18, PROVIDER_ID);

        _quotaRemove(PROVIDER_ID, MEMBER2_ID);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 25e18);

        (uint256[] memory ids, uint256[] memory quotaAmounts, uint256[] memory used, uint256 total) =
            executor.providerQuotas(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && ids[0] == MEMBER2_ID, "regrant listed");
        require(quotaAmounts[0] == 25e18 && used[0] == 0, "regrant starts from zero");

        _join(MEMBER2_ID, 25e18, PROVIDER_ID);
        vm.prank(MEMBER2);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionJoinErrors.InsufficientProviderQuota.selector, PROVIDER_ID, 1, 0)
        );
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, 1, PROVIDER_ID, new string[](0));
    }

    function testJoinRejectsAmountAboveProviderQuota() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 100e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 50e18);

        vm.prank(MEMBER2);
        vm.expectRevert(
            abi.encodeWithSelector(
                IGroupActionJoinErrors.InsufficientProviderQuota.selector, PROVIDER_ID, 80e18, 50e18
            )
        );
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, 80e18, PROVIDER_ID, new string[](0));
    }

    function testExitReturnsOwnAndRestoresProviderQuota() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER2, 20e18);
        _fundJoinTokenFor(PROVIDER, 150e18);
        _join(MEMBER2_ID, 20e18, 0);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 150e18);
        _join(MEMBER2_ID, 150e18, PROVIDER_ID);
        require(joinToken.balanceOf(address(executor)) == 170e18, "executor holds own and provider parts");

        uint256 memberBefore = joinToken.balanceOf(MEMBER2);
        _exit(MEMBER2_ID);
        require(joinToken.balanceOf(MEMBER2) - memberBefore == 20e18, "own part returned");
        require(joinToken.balanceOf(address(executor)) == 150e18, "provider part stays in the contract");

        JoinInfo memory info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(info.joinedRound == 0 && info.ownAmount + info.providerAmount == 0, "membership cleared");

        (uint256[] memory memberIds, uint256[] memory quotaAmounts, uint256[] memory used, uint256 total) =
            executor.providerQuotas(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && memberIds[0] == MEMBER2_ID, "grant enumerated");
        require(quotaAmounts[0] == 150e18 && used[0] == 0, "invested restored as quota");

        _join(MEMBER2_ID, 150e18, PROVIDER_ID);
        require(joinToken.balanceOf(address(executor)) == 150e18, "re-join moves no new tokens");
        info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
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
        JoinInfo memory info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID);
        require(
            info.joinedRound == 2 && info.ownAmount + info.providerAmount == 60e18, "partial withdraw stays joined"
        );

        _withdraw(MEMBER1_ID, 60e18);
        info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID);
        require(info.joinedRound == 0 && info.ownAmount + info.providerAmount == 0, "full own withdraw without provider exits");

        _withdraw(MEMBER2_ID, 10e18);
        info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(info.joinedRound == 2 && info.ownAmount + info.providerAmount == 150e18, "provider keeps membership alive");

        info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID);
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
        executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, PROVIDER_ID, 50e18);
        require(joinToken.balanceOf(PROVIDER) - before == 50e18, "unused quota paid out");
        JoinInfo memory info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(
            info.joinedRound == 2 && info.ownAmount + info.providerAmount == 100e18, "participation untouched"
        );
        require(executor.isGroupMember(GROUP_ID, MEMBER2_ID), "member stays joined");

        before = joinToken.balanceOf(PROVIDER);
        _quotaRemove(PROVIDER_ID, MEMBER2_ID);
        require(joinToken.balanceOf(PROVIDER) - before == 100e18, "revoke returns the used part");
        info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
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
            abi.encodeWithSelector(IGroupActionJoinErrors.TooManyVerificationValues.selector, 17, 16)
        );
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 1e18, 0, values);

        string[] memory longValues = new string[](1);
        longValues[0] = string(new bytes(1025));
        vm.prank(MEMBER1);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionJoinErrors.VerificationValueTooLong.selector, 0, 1025, 1024)
        );
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 1e18, 0, longValues);
    }

    function testJoinReverts() external {
        _openJoinPhase();

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.ZeroParticipationAmount.selector));
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 0, 0, new string[](0));

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.ZeroGroupId.selector));
        executor.join(address(token), ACTION_ID, 0, MEMBER1_ID, 1e18, 0, new string[](0));

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.GroupNotExist.selector, uint256(99)));
        executor.join(address(token), ACTION_ID, 99, MEMBER1_ID, 1e18, 0, new string[](0));

        _fundJoinTokenFor(MEMBER1, 10e18);
        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.BelowMinJoinAmount.selector, 5e17, 1e18));
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 5e17, 0, new string[](0));

        _join(MEMBER1_ID, 1e18, 0);
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        _activateGroupWith(GROUP_B_ID, "group");
        vm.prank(MEMBER1);
        vm.expectRevert(
            abi.encodeWithSelector(
                IGroupActionJoinErrors.AlreadyInOtherGroup.selector, MEMBER1_ID, GROUP_ID, GROUP_B_ID
            )
        );
        executor.join(address(token), ACTION_ID, GROUP_B_ID, MEMBER1_ID, 1e18, 0, new string[](0));
    }

    function testActionMinimumFollowsEachFundingSourceAcrossGroups() external {
        _openJoinPhase();
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        _activateGroupWith(GROUP_B_ID, "b");
        _fundJoinTokenFor(MEMBER2, 60e18);
        _fundJoinTokenFor(PROVIDER, 60e18);
        require(executor.minJoinAmount(address(token), ACTION_ID) == 1e18, "action minimum");
        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.BelowMinJoinAmount.selector, 1e18 - 1, 1e18));
        executor.join(address(token), ACTION_ID, GROUP_B_ID, MEMBER2_ID, 1e18 - 1, 0, new string[](0));

        _joinAt(GROUP_B_ID, MEMBER2_ID, 1e18, 0);
        _joinAt(GROUP_B_ID, MEMBER2_ID, 1, 0);
        _joinAt(GROUP_B_ID, PROVIDER_ID, 60e18, 0);
        _joinAt(GROUP_B_ID, MEMBER2_ID, 58e18, 0);
        require(executor.joinedAmountByGroupId(address(token), 2, ACTION_ID, GROUP_B_ID) == 119e18 + 1, "group total");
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
            executor.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID).ownAmount == 1e18 + 1,
            "small own top-up keeps an already qualifying bucket"
        );

        vm.expectRevert(
            abi.encodeWithSelector(
                IGroupActionJoinErrors.QuotaBelowMinJoinAmount.selector, MEMBER2_ID, 1e18 - 1, 1e18
            )
        );
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 1e18 - 1);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 2e18);

        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.BelowMinJoinAmount.selector, 1e18 - 1, 1e18));
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, 1e18 - 1, PROVIDER_ID, new string[](0));

        _join(MEMBER2_ID, 1e18, PROVIDER_ID);
        _join(MEMBER2_ID, 1, PROVIDER_ID);
        require(
            executor.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID).providerAmount == 1e18 + 1,
            "small provider top-up keeps an already qualifying bucket"
        );

        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.BelowMinJoinAmount.selector, 1, 1e18));
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, 1, 0, new string[](0));
    }

    function testWithdrawCannotLeaveOwnBelowMinimum() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 3e18);
        _join(MEMBER1_ID, 3e18, 0);

        vm.prank(MEMBER1);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionJoinErrors.WithdrawBelowMinJoinAmount.selector, 1e18 - 1, 1e18)
        );
        executor.withdraw(address(token), ACTION_ID, MEMBER1_ID, 2e18 + 1);
        require(
            executor.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID).ownAmount == 3e18,
            "rejected withdrawal leaves the balance"
        );

        _withdraw(MEMBER1_ID, 2e18);
        JoinInfo memory info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID);
        require(info.joinedRound == 2 && info.ownAmount == 1e18, "withdrawal may leave the minimum");

        _withdraw(MEMBER1_ID, 1e18);
        info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID);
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
        JoinInfo memory info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(
            info.joinedRound == 2 && info.ownAmount == 0 && info.providerAmount == 1e18,
            "provider bucket keeps membership"
        );
        require(executor.isJoined(address(token), ACTION_ID, MEMBER2_ID), "still joined");

        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.BelowMinJoinAmount.selector, 1, 1e18));
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, 1, 0, new string[](0));

        _join(MEMBER2_ID, 1e18, 0);
        info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(info.ownAmount == 1e18 && info.providerAmount == 1e18, "own bucket must re-enter at the minimum");
    }

    function testQuotaRevokeKeepsOwnBucketAndMembership() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(MEMBER2, 1e18);
        _fundJoinTokenFor(PROVIDER, 2e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 2e18);
        _join(MEMBER2_ID, 1e18, 0);
        _join(MEMBER2_ID, 1e18, PROVIDER_ID);

        _quotaRemove(PROVIDER_ID, MEMBER2_ID);
        JoinInfo memory info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(
            info.joinedRound == 2 && info.ownAmount == 1e18 && info.providerAmount == 0,
            "own floor survives quota revoke"
        );
        require(executor.isJoined(address(token), ACTION_ID, MEMBER2_ID), "not force exited");
    }

    function testProviderQuotaKeepsMinimumOnGrantAndUnusedWithdraw() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 5e18);

        vm.expectRevert(
            abi.encodeWithSelector(
                IGroupActionJoinErrors.QuotaBelowMinJoinAmount.selector, MEMBER2_ID, 1e18 - 1, 1e18
            )
        );
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 1e18 - 1);

        _grantQuota(PROVIDER_ID, MEMBER2_ID, 1e18);
        vm.prank(PROVIDER);
        executor.addProviderQuota(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(1));

        vm.prank(PROVIDER);
        vm.expectRevert(
            abi.encodeWithSelector(
                IGroupActionJoinErrors.QuotaBelowMinJoinAmount.selector, MEMBER2_ID, 1e18 - 1, 1e18
            )
        );
        executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, PROVIDER_ID, 2);

        vm.prank(PROVIDER);
        executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, PROVIDER_ID, 1);
        vm.prank(PROVIDER);
        executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, PROVIDER_ID, 1e18);
        (, , , uint256 total) =
            executor.providerQuotas(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 0, "zero quota is allowed");
    }

    function testProviderQuotaWithdrawUsesTotalWhenUsedExists() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 3e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 3e18);
        _join(MEMBER2_ID, 2e18, PROVIDER_ID);

        vm.prank(PROVIDER);
        executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, PROVIDER_ID, 0.5e18);

        (uint256[] memory memberIds, uint256[] memory quotaAmounts, uint256[] memory used, uint256 total) =
            executor.providerQuotas(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 10, false);
        require(total == 1 && memberIds[0] == MEMBER2_ID, "remaining grant stays listed");
        require(quotaAmounts[0] == 2.5e18 && used[0] == 2e18, "total quota, not unused quota, is checked");
        require(quotaAmounts[0] - used[0] == 0.5e18, "unused remainder may be below the minimum");
        require(
            executor.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID).providerAmount == 2e18,
            "participation stays"
        );
    }

    function testWithdrawAndExitGuards() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(MEMBER1, 10e18);
        _join(MEMBER1_ID, 1e18, 0);

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.ZeroParticipationAmount.selector));
        executor.withdraw(address(token), ACTION_ID, MEMBER1_ID, 0);

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.WithdrawAmountExceeded.selector, 2e18, 1e18));
        executor.withdraw(address(token), ACTION_ID, MEMBER1_ID, 2e18);

        vm.prank(MEMBER2);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionJoinErrors.NotJoined.selector, address(token), ACTION_ID, MEMBER2_ID)
        );
        executor.exit(address(token), ACTION_ID, MEMBER2_ID);

        _fundJoinTokenFor(PROVIDER, 1e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 1e18);
        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.ZeroQuotaAmount.selector, MEMBER2_ID));
        executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, PROVIDER_ID, 0);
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
                IGroupActionJoinErrors.InsufficientProviderQuota.selector, PROVIDER_ID, 1e18 + 1, 1e18
            )
        );
        executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, PROVIDER_ID, 1e18 + 1);
    }

    function testProviderQuotaReverts() external {
        _openJoinPhase();
        _fundJoinTokenFor(PROVIDER, 100e18);

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.ZeroGroupId.selector));
        executor.addProviderQuota(address(token), ACTION_ID, 0, PROVIDER_ID, _ids(MEMBER2_ID), _ids(1e18));

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.ZeroGroupId.selector));
        executor.removeProviderQuota(address(token), ACTION_ID, 0, PROVIDER_ID, _ids(MEMBER2_ID));

        uint256[] memory memberIds = new uint256[](2);
        memberIds[0] = MEMBER2_ID;
        memberIds[1] = PROVIDER_ID;
        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.QuotaArrayLengthMismatch.selector, 2, 1));
        executor.addProviderQuota(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, memberIds, _ids(1e18));

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.ZeroGroupId.selector));
        executor.addProviderQuota(address(token), ACTION_ID, 0, PROVIDER_ID, memberIds, _ids(1e18));

        vm.prank(PROVIDER);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionJoinErrors.QuotaMemberIsProvider.selector, PROVIDER_ID)
        );
        executor.addProviderQuota(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, _ids(PROVIDER_ID), _ids(1e18));

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.QuotaMemberIsGroupOwner.selector, GROUP_ID));
        executor.addProviderQuota(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, _ids(GROUP_ID), _ids(0));

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.ZeroQuotaAmount.selector, MEMBER2_ID));
        executor.addProviderQuota(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(0));

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, uint256(0)));
        executor.addProviderQuota(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, _ids(0), _ids(1e18));

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.ProviderNotInGroup.selector, GROUP_ID, PROVIDER_ID, ACTION_ID));
        executor.addProviderQuota(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(1e18));

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.QuotaNotGranted.selector, GROUP_ID, PROVIDER_ID, MEMBER2_ID));
        executor.removeProviderQuota(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID));

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, PROVIDER_ID));
        executor.addProviderQuota(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(1e18));

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, PROVIDER_ID));
        executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, PROVIDER_ID, 1e18);
    }
}
