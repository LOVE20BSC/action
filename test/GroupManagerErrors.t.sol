// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";
import {IGroupManagerErrors} from "../src/interfaces/IGroupManager.sol";
import {IGroupManagerExecutorErrors} from "../src/interfaces/IGroupManagerExecutor.sol";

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

    function testActivationRejectsAnActionThatWasNeverCreated() external {
        _atPhase(3);
        memberNFT.setOwner(GROUP_8, GROUP_OWNER);
        // The submit layer points at the real executor, but this id never reached onProposalCreated.
        submit.setProposalExecutor(address(token), ACTION_2, address(executor));

        vm.prank(GROUP_OWNER);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupManagerExecutorErrors.GroupNotCreated.selector, address(token), ACTION_2)
        );
        groupManager.activateGroup(address(token), ACTION_2, GROUP_8, abi.encode(_defaultConfig()));
    }

    function testExecutorCallbackRejectsCallersOtherThanTheGroupManager() external {
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerExecutorErrors.NotGroupManager.selector, address(this)));
        executor.onGroupActivated(
            address(token), 3, ACTION_ID, GROUP_ID, ACTIVATION_STAKE, abi.encode(_defaultConfig())
        );
    }

    function testActivationRejectsAProposalExecutorWithoutCode() external {
        _atPhase(3);
        memberNFT.setOwner(GROUP_8, GROUP_OWNER);
        submit.setProposalExecutor(address(token), ACTION_2, address(0xBEEF));

        vm.prank(GROUP_OWNER);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupManagerErrors.InvalidProposalExecutor.selector, address(token), ACTION_2)
        );
        groupManager.activateGroup(address(token), ACTION_2, GROUP_8, abi.encode(_defaultConfig()));
    }

    function testActivationRejectsAStakeTransferThatDeliversLessThanQuoted() external {
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        token.setTransferFeeBps(100);
        uint256 received = ACTIVATION_STAKE - ACTIVATION_STAKE * 100 / 10_000;

        vm.prank(GROUP_OWNER);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupManagerErrors.InexactStakeTransfer.selector, ACTIVATION_STAKE, received)
        );
        groupManager.activateGroup(address(token), ACTION_ID, GROUP_ID, abi.encode(_defaultConfig()));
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
    }

    function testDeactivationRejectsARefundThatWouldBreakTheStakeReserve() external {
        MockDrainingGroupActionToken stakeToken = new MockDrainingGroupActionToken();
        _createActionOn(address(stakeToken), ACTION_ID, _targetData());
        stakeToken.mint(GROUP_OWNER, ACTIVATION_STAKE);
        vm.prank(GROUP_OWNER);
        stakeToken.approve(address(groupManager), type(uint256).max);
        _atPhase(3);
        vm.prank(GROUP_OWNER);
        groupManager.activateGroup(address(stakeToken), ACTION_ID, GROUP_ID, abi.encode(_defaultConfig()));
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
    }
}
