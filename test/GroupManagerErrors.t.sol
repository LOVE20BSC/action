// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";
import {GroupManager} from "../src/GroupManager.sol";
import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {IGroupManagerErrors} from "../src/interfaces/IGroupManager.sol";
import {IGroupManagerExecutorErrors} from "../src/interfaces/IGroupManagerExecutor.sol";
import {ISubmitErrors} from "@core/interfaces/ISubmit.sol";

/// @dev Token surface used by the GroupManager stake path plus a test-only balance loss.
///      The manager's own accounting cannot shrink, so the reserve guard is only reachable
///      when the token itself loses balances (issuer sweep, rebasing supply, blacklist burn).
contract MockDrainingGroupActionToken {
    mapping(address => uint256) internal _balanceOf;
    mapping(address => mapping(address => uint256)) internal _allowance;

    function mint(address to, uint256 amount) external {
        _balanceOf[to] += amount;
    }

    function balanceOf(address account) external view returns (uint256) {
        return _balanceOf[account];
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        _allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _balanceOf[msg.sender] -= amount;
        _balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = _allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            _allowance[from][msg.sender] = allowed - amount;
        }
        _balanceOf[from] -= amount;
        _balanceOf[to] += amount;
        return true;
    }

    function drain(address account, uint256 amount) external {
        _balanceOf[account] -= amount;
    }
}

contract GroupManagerErrorsTest is GroupActionExecutorTestBase {
    uint256 internal constant ACTION_2 = 22;
    uint256 internal constant GROUP_8 = 8;

    function testActivationRequiresRegistrationEvenWithAProposalExecutor() external {
        _atPhase(3);
        memberNFT.setOwner(GROUP_8, GROUP_OWNER);
        submit.setProposalExecutor(address(token), ACTION_2, address(executor));
        require(groupManager.actionExecutor(address(token), ACTION_2) == address(0), "unregistered action");

        vm.prank(GROUP_OWNER);
        vm.expectRevert(
            abi.encodeWithSelector(IActionExecutorErrors.ActionNotCreated.selector, address(token), ACTION_2)
        );
        groupManager.activateGroup(address(token), ACTION_2, GROUP_8, "group");
    }

    function testRegistrationRequiresTheProposalExecutorAndItsConfiguredManager() external {
        vm.expectRevert(abi.encodeWithSelector(ISubmitErrors.ProposalNotFound.selector, address(token), ACTION_2));
        vm.prank(address(executor));
        groupManager.registerAction(address(token), ACTION_2, 0);

        submit.setProposalExecutor(address(token), ACTION_2, address(this));
        vm.expectRevert(abi.encodeWithSelector(
            IGroupManagerErrors.InvalidGroupManagerExecutor.selector, address(token), ACTION_2, address(executor)
        ));
        vm.prank(address(executor));
        groupManager.registerAction(address(token), ACTION_2, 0);

        submit.setProposalExecutor(address(token), ACTION_2, address(executor));
        GroupManager otherManager = new GroupManager(address(mint));
        vm.expectRevert(abi.encodeWithSelector(
            IGroupManagerErrors.InvalidGroupManagerExecutor.selector, address(token), ACTION_2, address(executor)
        ));
        vm.prank(address(executor));
        otherManager.registerAction(address(token), ACTION_2, 0);
    }

    function testExecutorCallbackRejectsCallersOtherThanTheGroupManager() external {
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerExecutorErrors.NotGroupManager.selector, address(this)));
        executor.onGroupDeactivated(address(token), 3, ACTION_ID, GROUP_ID, ACTIVATION_STAKE);
    }

    function testPhaseHistoryGettersRejectFuturePhasesEvenForMissingRecords() external {
        _atPhase(0);
        uint256 unknownId = 999;
        bytes memory expected = abi.encodeWithSelector(IGroupManagerErrors.PhaseNotStarted.selector, 1, 0);
        vm.expectRevert(expected);
        groupManager.groupDescriptionByPhase(address(token), unknownId, unknownId, 1);
        vm.expectRevert(expected);
        groupManager.totalActivationStakeByPhase(address(token), 1);
        vm.expectRevert(expected);
        groupManager.activationStakeByPhaseByGroupId(address(token), 1, unknownId);

        _atPhase(2);
        expected = abi.encodeWithSelector(IGroupManagerErrors.PhaseNotStarted.selector, 3, 2);
        vm.expectRevert(expected);
        groupManager.groupDescriptionByPhase(address(0), ACTION_ID, GROUP_ID, 3);
        vm.expectRevert(expected);
        groupManager.totalActivationStakeByPhase(address(0), 3);
        vm.expectRevert(expected);
        groupManager.activationStakeByPhaseByGroupId(address(0), 3, GROUP_ID);
    }

    function testRegistrationRejectsAProposalExecutorWithoutCode() external {
        submit.setProposalExecutor(address(token), ACTION_2, address(0xBEEF));
        vm.expectRevert(abi.encodeWithSelector(
            IGroupManagerErrors.InvalidGroupManagerExecutor.selector, address(token), ACTION_2, address(0xBEEF)
        ));
        vm.prank(address(0xBEEF));
        groupManager.registerAction(address(token), ACTION_2, 0);
    }

    function testActivationRejectsAStakeTransferThatDeliversLessThanRequired() external {
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        token.setTransferFeeBps(100);
        uint256 received = ACTIVATION_STAKE - ACTIVATION_STAKE * 100 / 10_000;

        vm.prank(GROUP_OWNER);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupManagerErrors.InexactStakeTransfer.selector, ACTIVATION_STAKE, received)
        );
        groupManager.activateGroup(address(token), ACTION_ID, GROUP_ID, "group");
    }

    function testDeactivationRejectsAStakeRefundThatDeliversLessThanRecorded() external {
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        _activateGroup();
        token.setTransferFeeBps(50);
        _atPhase(4);
        uint256 received = ACTIVATION_STAKE - ACTIVATION_STAKE * 50 / 10_000;

        vm.prank(GROUP_OWNER);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupManagerErrors.InexactStakeTransfer.selector, ACTIVATION_STAKE, received)
        );
        groupManager.deactivateGroup(address(token), ACTION_ID, GROUP_ID);

        require(groupManager.isGroupActive(address(token), ACTION_ID, GROUP_ID), "deactivation rolled back");
        require(
            groupManager.totalActivationStakeByPhase(address(token), 3) == ACTIVATION_STAKE,
            "activation phase snapshot preserved"
        );
        require(
            groupManager.totalActivationStakeByPhase(address(token), 4) == ACTIVATION_STAKE,
            "failed deactivation preserved carry-forward total"
        );
        require(
            groupManager.activationStakeByPhaseByGroupId(address(token), 3, GROUP_ID) == ACTIVATION_STAKE,
            "activation phase group snapshot preserved"
        );
        require(
            groupManager.activationStakeByPhaseByGroupId(address(token), 4, GROUP_ID) == ACTIVATION_STAKE,
            "failed deactivation preserved carry-forward group"
        );
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_ID, 4)))
                == keccak256(bytes("group")),
            "description history preserved"
        );
    }

    function testDeactivationRejectsARefundThatWouldBreakTheStakeReserve() external {
        MockDrainingGroupActionToken stakeToken = new MockDrainingGroupActionToken();
        _createActionOn(address(stakeToken), ACTION_ID, _targetData());
        stakeToken.mint(GROUP_OWNER, ACTIVATION_STAKE);
        vm.prank(GROUP_OWNER);
        stakeToken.approve(address(groupManager), type(uint256).max);
        _atPhase(3);
        vm.prank(GROUP_OWNER);
        groupManager.activateGroup(address(stakeToken), ACTION_ID, GROUP_ID, "group");
        require(
            groupManager.totalActivationStake(address(stakeToken)) == ACTIVATION_STAKE, "stake is locked on activation"
        );

        stakeToken.drain(address(groupManager), 1e18);
        uint256 available = ACTIVATION_STAKE - 1e18;
        _atPhase(4);

        vm.prank(GROUP_OWNER);
        vm.expectRevert(
            abi.encodeWithSelector(
                IGroupManagerErrors.InsufficientStakeReserve.selector,
                address(stakeToken),
                ACTIVATION_STAKE,
                available
            )
        );
        groupManager.deactivateGroup(address(stakeToken), ACTION_ID, GROUP_ID);

        require(groupManager.isGroupActive(address(stakeToken), ACTION_ID, GROUP_ID), "group remains active");
        (bool active, uint256 activatedPhase, uint256 deactivatedPhase,) =
            groupManager.groupActivation(address(stakeToken), ACTION_ID, GROUP_ID);
        require(active && activatedPhase == 3 && deactivatedPhase == 0, "activation record preserved");
        require(
            groupManager.totalActivationStakeByPhase(address(stakeToken), 3) == ACTIVATION_STAKE,
            "reserve failure preserves activation phase"
        );
        require(
            groupManager.totalActivationStakeByPhase(address(stakeToken), 4) == ACTIVATION_STAKE,
            "reserve failure preserves carried phase"
        );
        require(
            groupManager.activationStakeByPhaseByGroupId(address(stakeToken), 4, GROUP_ID) == ACTIVATION_STAKE,
            "reserve failure preserves group phase history"
        );
        require(
            keccak256(bytes(groupManager.groupDescriptionByPhase(address(stakeToken), ACTION_ID, GROUP_ID, 4)))
                == keccak256(bytes("group")),
            "reserve failure preserves description history"
        );
    }
}
