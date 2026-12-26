// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IGroupManagerErrors, IGroupManagerEvents} from "../src/interfaces/IGroupManager.sol";
import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";

contract GroupManagerPhaseHistoryTest is GroupActionExecutorTestBase {
    uint256 internal constant ACTION_2 = 22;
    uint256 internal constant GROUP_8 = 8;

    function testActivationAtPhaseElevenAndDeactivationAtPhaseTwelveRecordDirectSnapshots() external {
        _atPhase(11);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        uint256 balanceBefore = token.balanceOf(GROUP_OWNER);

        vm.expectEmit(true, true, true, true, address(groupManager));
        emit IGroupManagerEvents.GroupActivated({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            phase: 11,
            groupId: GROUP_ID,
            stakeAmount: ACTIVATION_STAKE,
            description: "group"
        });
        _activateGroup();

        (bool active, uint256 activatedPhase, uint256 deactivatedPhase, address executorAddress) =
            groupManager.groupActivation(address(token), ACTION_ID, GROUP_ID);
        require(active && activatedPhase == 11 && deactivatedPhase == 0, "activation phase state");
        require(executorAddress == address(executor), "executor recorded");
        require(groupManager.totalActivationStakeByPhase(address(token), 10) == 0, "no phase 10 total");
        require(groupManager.totalActivationStakeByPhase(address(token), 11) == ACTIVATION_STAKE, "phase 11 total");
        require(
            groupManager.activationStakeByPhaseByGroupId(address(token), 11, GROUP_ID) == ACTIVATION_STAKE,
            "phase 11 group stake"
        );
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_ID, 11)))
                == keccak256(bytes("group")),
            "phase 11 description"
        );
        require(
            bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_ID, 10)).length == 0,
            "no phase 10 description"
        );

        bytes memory future = abi.encodeWithSelector(IGroupManagerErrors.PhaseNotStarted.selector, 12, 11);
        vm.expectRevert(future);
        groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_ID, 12);
        vm.expectRevert(future);
        groupManager.totalActivationStakeByPhase(address(token), 12);
        vm.expectRevert(future);
        groupManager.activationStakeByPhaseByGroupId(address(token), 12, GROUP_ID);

        _atPhase(12);
        vm.expectEmit(true, true, true, true, address(groupManager));
        emit IGroupManagerEvents.GroupDeactivated({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            phase: 12,
            groupId: GROUP_ID,
            stakeAmount: ACTIVATION_STAKE
        });
        _deactivateGroup(GROUP_ID);

        (active, activatedPhase, deactivatedPhase, executorAddress) =
            groupManager.groupActivation(address(token), ACTION_ID, GROUP_ID);
        require(!active && activatedPhase == 11 && deactivatedPhase == 12, "deactivation phase state");
        require(executorAddress == address(executor), "inactive executor retained");
        require(groupManager.totalActivationStakeByPhase(address(token), 11) == ACTIVATION_STAKE, "phase 11 fixed");
        require(groupManager.totalActivationStakeByPhase(address(token), 12) == 0, "phase 12 cleared");
        require(
            groupManager.activationStakeByPhaseByGroupId(address(token), 11, GROUP_ID) == ACTIVATION_STAKE,
            "phase 11 group fixed"
        );
        require(
            groupManager.activationStakeByPhaseByGroupId(address(token), 12, GROUP_ID) == 0,
            "phase 12 group cleared"
        );
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_ID, 11)))
                == keccak256(bytes("group")),
            "phase 11 description fixed"
        );
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_ID, 12)))
                == keccak256(bytes("group")),
            "phase 12 description carried forward"
        );
        require(token.balanceOf(GROUP_OWNER) == balanceBefore, "stake refunded");
    }

    function testSamePhaseReactivationUsesLatestSnapshotAndLocksDeactivation() external {
        _openJoinPhase();
        _atPhase(4);

        vm.expectEmit(true, true, true, true, address(groupManager));
        emit IGroupManagerEvents.GroupDeactivated({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            phase: 4,
            groupId: GROUP_ID,
            stakeAmount: ACTIVATION_STAKE
        });
        _deactivateGroup(GROUP_ID);
        require(groupManager.totalActivationStakeByPhase(address(token), 4) == 0, "phase 4 deactivated");

        vm.expectEmit(true, true, true, true, address(groupManager));
        emit IGroupManagerEvents.GroupActivated({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            phase: 4,
            groupId: GROUP_ID,
            stakeAmount: ACTIVATION_STAKE,
            description: "reopened"
        });
        _activateGroupWith(GROUP_ID, "reopened");

        (bool active, uint256 activatedPhase, uint256 deactivatedPhase,) =
            groupManager.groupActivation(address(token), ACTION_ID, GROUP_ID);
        require(active && activatedPhase == 4 && deactivatedPhase == 0, "same-phase reactivation state");
        require(groupManager.totalActivationStakeByPhase(address(token), 4) == ACTIVATION_STAKE, "latest total");
        require(
            groupManager.activationStakeByPhaseByGroupId(address(token), 4, GROUP_ID) == ACTIVATION_STAKE,
            "latest group stake"
        );
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_ID, 3)))
                == keccak256(bytes("group")),
            "phase 3 description fixed"
        );
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_ID, 4)))
                == keccak256(bytes("reopened")),
            "latest same-phase description"
        );

        vm.expectRevert(
            abi.encodeWithSelector(IGroupManagerErrors.DeactivationLockedInActivatedPhase.selector, GROUP_ID, 4)
        );
        _deactivateGroup(GROUP_ID);

        _atPhase(5);
        _deactivateGroup(GROUP_ID);
        require(groupManager.totalActivationStakeByPhase(address(token), 3) == ACTIVATION_STAKE, "phase 3 fixed");
        require(groupManager.totalActivationStakeByPhase(address(token), 4) == ACTIVATION_STAKE, "phase 4 fixed");
        require(groupManager.totalActivationStakeByPhase(address(token), 5) == 0, "phase 5 cleared");
        require(
            groupManager.activationStakeByPhaseByGroupId(address(token), 4, GROUP_ID) == ACTIVATION_STAKE,
            "phase 4 group fixed"
        );
        require(
            groupManager.activationStakeByPhaseByGroupId(address(token), 5, GROUP_ID) == 0,
            "phase 5 group cleared"
        );
    }

    function testDescriptionUpdatesKeepLatestSamePhaseAndFixEndedPhases() external {
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        _activateGroupWith(GROUP_ID, "v1");

        _atPhase(4);
        vm.prank(GROUP_OWNER);
        groupManager.setGroupDescription(address(token), ACTION_ID, GROUP_ID, "v2");
        vm.expectEmit(true, true, true, true, address(groupManager));
        emit IGroupManagerEvents.GroupDescriptionChanged({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            phase: 4,
            groupId: GROUP_ID,
            description: "v3",
            prevDescription: "v2"
        });
        vm.prank(GROUP_OWNER);
        groupManager.setGroupDescription(address(token), ACTION_ID, GROUP_ID, "v3");
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_ID, 3)))
                == keccak256(bytes("v1")),
            "phase 3 description"
        );
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_ID, 4)))
                == keccak256(bytes("v3")),
            "phase 4 latest description"
        );

        _atPhase(5);
        vm.prank(GROUP_OWNER);
        groupManager.setGroupDescription(address(token), ACTION_ID, GROUP_ID, "v4");
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_ID, 3)))
                == keccak256(bytes("v1")),
            "phase 3 remains fixed"
        );
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_ID, 4)))
                == keccak256(bytes("v3")),
            "phase 4 remains fixed"
        );
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_ID, 5)))
                == keccak256(bytes("v4")),
            "phase 5 updated"
        );

        _atPhase(6);
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_ID, 6)))
                == keccak256(bytes("v4")),
            "description carries forward"
        );
        require(
            keccak256(bytes(groupManager.groupDescription(address(token), ACTION_ID, GROUP_ID)))
                == keccak256(bytes("v4")),
            "current description"
        );
    }

    function testSameActionIdInDifferentCommunitiesUsesEachRegisteredStake() external {
        _createActionOn(address(joinToken), ACTION_ID, _targetDataWith(address(token), 1e18, PRECISION, 0));
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        joinToken.mint(GROUP_OWNER, 1e18);
        _activateGroup();
        _activateGroupOn(address(joinToken), ACTION_ID, GROUP_ID);
        require(groupManager.totalActivationStake(address(token)) == ACTIVATION_STAKE, "first community stake");
        require(groupManager.totalActivationStake(address(joinToken)) == 1e18, "second community stake");

        _atPhase(3);
        vm.prank(GROUP_OWNER);
        groupManager.deactivateGroup(address(joinToken), ACTION_ID, GROUP_ID);
        require(joinToken.balanceOf(GROUP_OWNER) == 1e18, "second community refunded");
        require(groupManager.isGroupActive(address(token), ACTION_ID, GROUP_ID), "first community still active");
    }

    function testZeroStakeActivationRecordsPhaseHistory() external {
        _atPhase(11);
        _createActionWith(ACTION_2, _targetDataWith(address(joinToken), 0, PRECISION, VERIFIER_STAKE));
        require(groupManager.actionExecutor(address(token), ACTION_2) == address(executor), "zero stake registered");
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.AlreadyCreated.selector, address(token), ACTION_2));
        vm.prank(address(executor));
        groupManager.registerAction(address(token), ACTION_2, ACTIVATION_STAKE);
        require(groupManager.requiredGroupActivationStakeAmount(address(token), ACTION_2) == 0, "zero stake fixed");
        (,,, address beforeActivation) = groupManager.groupActivation(address(token), ACTION_2, GROUP_8);
        require(beforeActivation == address(0), "no group activation yet");
        memberNFT.setOwner(GROUP_8, GROUP_OWNER);
        vm.prank(GROUP_OWNER);
        groupManager.activateGroup(address(token), ACTION_2, GROUP_8, "zero");

        (bool active, uint256 activatedPhase, uint256 deactivatedPhase, address executorAddress) =
            groupManager.groupActivation(address(token), ACTION_2, GROUP_8);
        require(active && activatedPhase == 11 && deactivatedPhase == 0, "zero stake activation phase");
        require(executorAddress == address(executor), "zero stake executor");
        require(groupManager.totalActivationStakeByPhase(address(token), 11) == 0, "zero stake total");
        require(
            groupManager.activationStakeByPhaseByGroupId(address(token), 11, GROUP_8) == 0,
            "zero stake group snapshot"
        );
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_2, GROUP_8, 11)))
                == keccak256(bytes("zero")),
            "zero stake description"
        );

        _atPhase(12);
        vm.prank(GROUP_OWNER);
        groupManager.deactivateGroup(address(token), ACTION_2, GROUP_8);
        require(!groupManager.isGroupActive(address(token), ACTION_2, GROUP_8), "zero stake deactivated");
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_2, GROUP_8, 12)))
                == keccak256(bytes("zero")),
            "zero stake description carries forward"
        );
    }
}
