// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {ExecutorCoreIntegrationFixture} from "./ExecutorCoreIntegration.t.sol";
import {GroupActionExecutor} from "../../src/GroupActionExecutor.sol";
import {IActionExecutorErrors} from "../../src/interfaces/IActionExecutor.sol";
import {GroupActionCreationParams} from "../../src/interfaces/IGroupActionExecutor.sol";
import {IGroupManagerErrors} from "../../src/interfaces/IGroupManager.sol";
import {ISubmitErrors, ExecutorMode, ProposalBody} from "@core/interfaces/ISubmit.sol";

contract GroupManagerPhaseIntegrationTest is ExecutorCoreIntegrationFixture {
    uint256 private constant ACTIVATION_STAKE = 100;

    function setUp() public {
        _setUpProtocol(5e16, 5e16);
    }

    function testPhaseZeroHasNoGovernancePowerOrGroupActivation() external {
        GroupActionExecutor group = _newGroupActionExecutor();
        vm.roll(PHASE_ORIGIN - 1);
        require(phase.currentPhase() == 0, "protocol has not started");
        require(stake.totalGovPower(address(token), 0) == 0, "no phase zero governance power");
        vm.prank(member1);
        vm.expectRevert(abi.encodeWithSelector(ISubmitErrors.ZeroTotalGovPower.selector, address(token)));
        submit.submitNewProposal(
            address(token),
            1,
            ProposalBody({
                title: "Before protocol start",
                details: "details",
                executor: address(group),
                executorMode: ExecutorMode.Callback,
                creationData: ""
            }),
            "",
            0
        );

        vm.prank(member1);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.ActionNotCreated.selector, address(token), 1));
        groupManager.activateGroup(address(token), 1, 1, "unavailable");
        require(groupManager.totalActivationStakeByPhase(address(token), 0) == 0, "no activation stake");
        require(groupManager.activationStakeByPhaseByGroupId(address(token), 0, 1) == 0, "no group stake");
        require(
            bytes(groupManager.groupDescriptionByPhase(address(token), 1, 1, 0)).length == 0,
            "no group description"
        );
    }

    function testManagerRejectsRegistrationByANonCallbackProposalExecutor() external {
        GroupActionExecutor group = _newGroupActionExecutor();
        uint256 round = phase.currentPhase();
        vm.prank(member1);
        uint256 actionId = submit.submitNewProposal(
            address(token),
            1,
            ProposalBody({
                title: "No callbacks",
                details: "",
                executor: address(group),
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            round
        );

        vm.expectRevert(abi.encodeWithSelector(
            IGroupManagerErrors.InvalidGroupManagerExecutor.selector, address(token), actionId, address(group)
        ));
        vm.prank(address(group));
        groupManager.registerAction(address(token), actionId, ACTIVATION_STAKE);
        require(groupManager.actionExecutor(address(token), actionId) == address(0), "no registration");
    }

    function _submitGroupAction() private returns (uint256 actionId) {
        GroupActionExecutor group = _newGroupActionExecutor();
        actionId = _submitActionProposal(
            1,
            "Group phase history",
            address(group),
            abi.encode(GroupActionCreationParams({
                joinTokenAddress: address(token),
                activationStakeAmount: ACTIVATION_STAKE,
                minJoinAmount: 1,
                maxJoinAmountRatio: 1e18,
                verifierStakeAmount: 0,
                verifierPunishmentRatio: 9e17,
                providerTraceDepth: 2,
                verificationKeys: new string[](0),
                verificationDescriptions: new string[](0)
            }))
        );
    }

    function testPhaseOneActivationDoesNotCreatePhaseZeroHistory() external {
        uint256 actionId = _submitGroupAction();
        vm.roll(PHASE_ORIGIN);
        require(phase.currentPhase() == 1, "first protocol phase");
        vm.startPrank(member1);
        token.approve(address(groupManager), ACTIVATION_STAKE);
        groupManager.activateGroup(address(token), actionId, 1, "phase one");
        vm.stopPrank();

        require(groupManager.totalActivationStakeByPhase(address(token), 0) == 0, "phase zero is empty");
        require(groupManager.activationStakeByPhaseByGroupId(address(token), 0, 1) == 0, "phase zero group is empty");
        require(bytes(groupManager.groupDescriptionByPhase(address(token), actionId, 1, 0)).length == 0, "phase zero description is empty");
        require(groupManager.totalActivationStakeByPhase(address(token), 1) == ACTIVATION_STAKE, "phase one stake");

        vm.roll(PHASE_ORIGIN + BLOCKS_PER_PHASE);
        require(phase.currentPhase() == 2, "second protocol phase");
        require(groupManager.totalActivationStakeByPhase(address(token), 2) == ACTIVATION_STAKE, "phase two carry");
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), actionId, 1, 2)))
                == keccak256(bytes("phase one")),
            "phase two description carries forward"
        );
    }

    function testTransferredGroupRefundsTheNewHolderOnDeactivation() external {
        uint256 actionId = _submitGroupAction();
        vm.startPrank(member1);
        token.approve(address(groupManager), ACTIVATION_STAKE);
        groupManager.activateGroup(address(token), actionId, 1, "group");
        memberNFT.transferFrom(member1, member2, 1);
        vm.stopPrank();

        vm.roll(PHASE_ORIGIN + BLOCKS_PER_PHASE);
        uint256 oldHolderBalance = token.balanceOf(member1);
        uint256 newHolderBalance = token.balanceOf(member2);
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.NotGroupOwner.selector, 1));
        vm.prank(member1);
        groupManager.deactivateGroup(address(token), actionId, 1);
        vm.prank(member2);
        groupManager.deactivateGroup(address(token), actionId, 1);

        require(token.balanceOf(member1) == oldHolderBalance, "former holder receives no refund");
        require(token.balanceOf(member2) == newHolderBalance + ACTIVATION_STAKE, "current holder receives fixed stake");
        require(groupManager.totalActivationStake(address(token)) == 0, "stake released");
    }

    function testRealPhaseBoundaryPreservesActivationHistoryAndRefundsStake() external {
        uint256 actionId = _submitGroupAction();
        (uint256 activationStartBlock, uint256 activationPhaseBlocks) = phase.phaseInfo(11);
        vm.roll(activationStartBlock + activationPhaseBlocks - 1);
        require(phase.currentPhase() == 11, "last block of activation phase");
        uint256 balanceBefore = token.balanceOf(member1);
        vm.startPrank(member1);
        token.approve(address(groupManager), ACTIVATION_STAKE);
        groupManager.activateGroup(address(token), actionId, 1, "phase eleven");
        vm.stopPrank();

        (bool active, uint256 activatedPhase, uint256 deactivatedPhase,) =
            groupManager.groupActivation(address(token), actionId, 1);
        require(active && activatedPhase == 11 && deactivatedPhase == 0, "activation phase");
        require(groupManager.totalActivationStakeByPhase(address(token), 10) == 0, "prior phase unchanged");
        require(groupManager.totalActivationStakeByPhase(address(token), 11) == ACTIVATION_STAKE, "phase eleven stake");
        require(token.balanceOf(member1) == balanceBefore - ACTIVATION_STAKE, "stake collected");

        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.PhaseNotStarted.selector, 12, 11));
        groupManager.totalActivationStakeByPhase(address(token), 12);
        vm.prank(member1);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupManagerErrors.DeactivationLockedInActivatedPhase.selector, 1, 11)
        );
        groupManager.deactivateGroup(address(token), actionId, 1);

        vm.roll(block.number + 1);
        require(phase.currentPhase() == 12, "real phase advanced");
        require(groupManager.totalActivationStakeByPhase(address(token), 12) == ACTIVATION_STAKE, "stake carried forward");
        vm.prank(member1);
        groupManager.deactivateGroup(address(token), actionId, 1);

        (active, activatedPhase, deactivatedPhase,) = groupManager.groupActivation(address(token), actionId, 1);
        require(!active && activatedPhase == 11 && deactivatedPhase == 12, "deactivation phase");
        require(token.balanceOf(member1) == balanceBefore, "stake refunded");
        require(groupManager.totalActivationStakeByPhase(address(token), 11) == ACTIVATION_STAKE, "ended phase preserved");
        require(groupManager.activationStakeByPhaseByGroupId(address(token), 11, 1) == ACTIVATION_STAKE, "group history preserved");
        require(groupManager.totalActivationStakeByPhase(address(token), 12) == 0, "current phase cleared");
        require(groupManager.activationStakeByPhaseByGroupId(address(token), 12, 1) == 0, "group current phase cleared");
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), actionId, 1, 11)))
                == keccak256(bytes("phase eleven")),
            "description shares activation phase"
        );
    }
}
