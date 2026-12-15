// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IGroupActionJoinErrors} from "../src/interfaces/IGroupActionJoin.sol";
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
            bytes(groupManager.groupDescriptionByRound(address(token), ACTION_ID, GROUP_B_ID, 3)).length == 1024,
            "1024 bytes accepted"
        );
    }

    function testActionMaxJoinAmountBoundary() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 10e18);
        // Supply 10e18 with a full vote rate and a 1e18 ratio caps joins at 10e18.
        _join(MEMBER1_ID, 10e18, 0);
        require(executor.maxJoinAmount(address(token), ACTION_ID) == 10e18, "cap derived");

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.ActionMaxJoinAmountExceeded.selector, MEMBER1_ID, 10e18 + 1, 10e18));
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 1, 0, new string[](0));
    }

    function testReactivateGroupFlow() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER2, 10e18);

        _atPhase(4);
        _deactivateGroup(GROUP_ID);
        require(groupManager.activationStakeByActionId(address(token), ACTION_ID) == 0, "stake returned on deactivation");
        vm.prank(MEMBER2);
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.GroupNotActive.selector, GROUP_ID));
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, 1e18, 0, new string[](0));

        _atPhase(5);
        vote.setVotesNum(address(token), 4, 1000e18);
        vote.setVotesNumByProposalId(address(token), 4, ACTION_ID, 1000e18);
        _activateGroup();
        string memory description = groupManager.groupDescription(address(token), ACTION_ID, GROUP_ID);
        (bool active, uint256 activatedRound, uint256 deactivatedRound,) =
            groupManager.groupActivation(address(token), ACTION_ID, GROUP_ID);
        require(active && activatedRound == 5 && deactivatedRound == 0, "reactivated at the new round");
        require(keccak256(bytes(description)) == keccak256(bytes("group")), "description restored");
        require(groupManager.activationStakeByActionId(address(token), ACTION_ID) == ACTIVATION_STAKE, "stake taken again");

        _join(MEMBER2_ID, 1e18, 0);
        require(executor.joinedAmountByMemberId(address(token), 4, ACTION_ID, MEMBER2_ID) == 1e18, "join resumed");
    }

    function testGroupRoundSnapshotAfterLastExit() external {
        _openJoinPhase();
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        _activateGroupOn(address(token), ACTION_ID, GROUP_B_ID);
        _fundJoinTokenFor(MEMBER2, 10e18);
        _joinOn(address(token), ACTION_ID, GROUP_B_ID, MEMBER2_ID, 1e18);

        (uint256[] memory groupIds, uint256 total) = executor.groupIdsByRound(address(token), 2, ACTION_ID, 0, 10, false);
        require(total == 1 && groupIds[0] == GROUP_B_ID, "group registered for the join round");

        _atPhase(4);
        _exitOn(address(token), ACTION_ID, MEMBER2_ID);
        (groupIds, total) = executor.groupIdsByRound(address(token), 3, ACTION_ID, 0, 10, false);
        require(total == 0, "empty group leaves the later round");
        (groupIds, total) = executor.groupIdsByRound(address(token), 2, ACTION_ID, 0, 10, false);
        require(total == 1 && groupIds[0] == GROUP_B_ID, "join-round history kept");
        require(groupManager.isGroupActive(address(token), ACTION_ID, GROUP_B_ID), "group stays active");
    }
}
