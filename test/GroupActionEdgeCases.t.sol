// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IGroupActionExecutorErrors} from "../src/interfaces/IGroupActionExecutor.sol";

import {IGroupJoinErrors} from "../src/interfaces/IGroupJoin.sol";
import {IGroupManagerErrors} from "../src/interfaces/IGroupManager.sol";
import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";

contract GroupActionEdgeCasesTest is GroupActionExecutorTestBase {
    function testDescriptionLengthBoundary() external {
        _openJoinPhase();
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);

        bytes memory atLimit = new bytes(1024);
        for (uint256 i = 0; i < atLimit.length; i++) {
            atLimit[i] = 0x61;
        }
        string memory description = string(atLimit);
        _activateGroupWith(GROUP_B_ID, description);
        require(
            bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_B_ID, 3)).length == 1024,
            "1024 bytes accepted"
        );
    }

    function testActionMaxJoinAmountBoundary() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 20e18);
        // Leave funds for the over-limit deposit so the executor can reject it after transfer.
        vote.setVotesNumByProposalId(address(token), CREATION_PHASE, ACTION_ID, 500e18);
        _join(MEMBER1_ID, 10e18, 0);
        require(executor.maxJoinAmount(address(token), ACTION_ID) == 10e18, "cap derived");

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.ActionMaxJoinAmountExceeded.selector, MEMBER1_ID, 10e18 + 1, 10e18));
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 1, 0, new string[](0));
        require(joinToken.balanceOf(MEMBER1) == 10e18, "over-limit deposit refunded");
    }

    function testReactivateGroupFlow() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER2, 10e18);

        _atPhase(4);
        _deactivateGroup(GROUP_ID);
        require(groupManager.activationStakeByActionId(address(token), ACTION_ID) == 0, "stake returned on deactivation");
        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.GroupNotActive.selector, GROUP_ID));
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, 1e18, 0, new string[](0));

        _atPhase(5);
        vote.setVotesNum(address(token), 4, 1000e18);
        vote.setVotesNumByProposalId(address(token), 4, ACTION_ID, 1000e18);
        _activateGroup();
        string memory description = groupManager.groupDescription(address(token), ACTION_ID, GROUP_ID);
        (bool active, uint256 activatedPhase, uint256 deactivatedPhase,) =
            groupManager.groupActivation(address(token), ACTION_ID, GROUP_ID);
        require(active && activatedPhase == 5 && deactivatedPhase == 0, "reactivated at the new phase");
        require(keccak256(bytes(description)) == keccak256(bytes("group")), "description restored");
        require(groupManager.activationStakeByActionId(address(token), ACTION_ID) == ACTIVATION_STAKE, "stake taken again");

        _join(MEMBER2_ID, 1e18, 0);
        require(groupJoin.joinedAmountByMemberId(address(token), 4, ACTION_ID, MEMBER2_ID) == 1e18, "join resumed");
    }

    function testGroupRoundSnapshotAfterLastExit() external {
        _openJoinPhase();
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        _activateGroupOn(address(token), ACTION_ID, GROUP_B_ID);
        _fundJoinTokenFor(MEMBER2, 10e18);
        _joinOn(address(token), ACTION_ID, GROUP_B_ID, MEMBER2_ID, 1e18);

        (uint256[] memory groupIds, uint256 total) =
            groupJoin.groupIdsByActionId(address(token), 2, ACTION_ID, 0, 10, false);
        require(total == 1 && groupIds[0] == GROUP_B_ID, "group registered for the join round");

        _atPhase(4);
        _exitOn(address(token), ACTION_ID, MEMBER2_ID);
        (groupIds, total) = groupJoin.groupIdsByActionId(address(token), 3, ACTION_ID, 0, 10, false);
        require(total == 0, "empty group leaves the later round");
        (groupIds, total) = groupJoin.groupIdsByActionId(address(token), 2, ACTION_ID, 0, 10, false);
        require(total == 1 && groupIds[0] == GROUP_B_ID, "join-round history kept");
        require(groupManager.isGroupActive(address(token), ACTION_ID, GROUP_B_ID), "group stays active");
    }
}
