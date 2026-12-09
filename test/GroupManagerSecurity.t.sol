// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupManager} from "../src/GroupManager.sol";
import {IGroupManagerExecutor} from "../src/interfaces/IGroupManagerExecutor.sol";
import {IGroupMemberRelationErrors} from "../src/interfaces/IGroupMemberRelation.sol";
import {GroupConfig} from "../src/interfaces/IGroupActionManager.sol";
import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";
import {MockGroupActionToken} from "./mocks/GroupActionExecutorMocks.sol";
import {MockGroupActionMemberNFT} from "./mocks/GroupActionMocks.sol";

contract HostileGroupManagerExecutor is IGroupManagerExecutor {
    error ActivationCallbackFailure();
    error DeactivationCallbackFailure();

    GroupManager public immutable manager;
    MockGroupActionMemberNFT public immutable memberNFT;

    uint256 public stakeQuote;
    address public GROUP_MANAGER_ADDRESS;
    bool public failActivation;
    bool public failDeactivation;
    bool public changeGroupOwnerOnDeactivation;
    bool public reentrantDeactivationSucceeded;
    bytes32 public receivedActivationDataHash;

    constructor(GroupManager manager_, MockGroupActionMemberNFT memberNFT_) {
        manager = manager_;
        memberNFT = memberNFT_;
    }

    function setStakeQuote(uint256 amount) external {
        stakeQuote = amount;
    }

    function setGroupManagerAddress(address groupManagerAddress) external {
        GROUP_MANAGER_ADDRESS = groupManagerAddress;
    }

    function setFailActivation(bool value) external {
        failActivation = value;
    }

    function setFailDeactivation(bool value) external {
        failDeactivation = value;
    }

    function setDeactivationAttack(bool changeOwner) external {
        changeGroupOwnerOnDeactivation = changeOwner;
    }

    function requiredGroupActivationStakeAmount(address, uint256) external view returns (uint256) {
        return stakeQuote;
    }

    function onGroupActivated(address, uint256, uint256, uint256, uint256, bytes calldata data) external {
        require(msg.sender == address(manager), "only manager calls activation callback");
        receivedActivationDataHash = keccak256(data);
        if (failActivation) revert ActivationCallbackFailure();
    }

    function onGroupDeactivated(address tokenAddress, uint256, uint256 actionId, uint256 groupId, uint256) external {
        require(msg.sender == address(manager), "only manager calls deactivation callback");
        (reentrantDeactivationSucceeded,) =
            address(manager).call(abi.encodeCall(GroupManager.deactivateGroup, (tokenAddress, actionId, groupId)));
        if (changeGroupOwnerOnDeactivation) memberNFT.setOwner(groupId, address(0xdead));
        if (failDeactivation) revert DeactivationCallbackFailure();
    }
}

contract GroupManagerSecurityTest is GroupActionExecutorTestBase {
    uint256 internal constant ACTION_2 = 22;
    uint256 internal constant GROUP_8 = 8;
    address internal constant ATTACKER = address(0xdead);

    HostileGroupManagerExecutor internal hostileExecutor;

    function setUp() public override {
        super.setUp();
        hostileExecutor = new HostileGroupManagerExecutor(groupManager, memberNFT);
        hostileExecutor.setGroupManagerAddress(address(groupManager));
        submit.setProposalExecutor(address(token), ACTION_ID, address(hostileExecutor));
        hostileExecutor.setStakeQuote(ACTIVATION_STAKE);
    }

    function testActivationCallbackFailureRollsBackStakeAndAuthorization() external {
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        hostileExecutor.setFailActivation(true);

        vm.prank(GROUP_OWNER);
        vm.expectRevert(abi.encodeWithSelector(HostileGroupManagerExecutor.ActivationCallbackFailure.selector));
        groupManager.activateGroup(address(token), ACTION_ID, GROUP_ID, abi.encode(_defaultConfig()));

        require(!groupManager.isGroupActive(address(token), ACTION_ID, GROUP_ID), "activation rolled back");
        (bool active,,, address recordedExecutor) = groupManager.groupActivation(address(token), ACTION_ID, GROUP_ID);
        require(!active && recordedExecutor == address(0), "failed activation leaves no record");
        require(groupManager.totalActivationStake(address(token)) == 0, "no stake locked");
        require(token.balanceOf(address(groupManager)) == 0, "no token retained");
        require(token.balanceOf(GROUP_OWNER) == ACTIVATION_STAKE, "stake collection rolled back");
    }

    function testManagerForwardsOpaqueActivationDataWithoutDecodingIt() external {
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        bytes memory opaqueData = hex"deadbeef010203";

        vm.expectCall(
            address(hostileExecutor),
            abi.encodeCall(
                IGroupManagerExecutor.onGroupActivated,
                (address(token), 3, ACTION_ID, GROUP_ID, ACTIVATION_STAKE, opaqueData)
            )
        );
        vm.prank(GROUP_OWNER);
        groupManager.activateGroup(address(token), ACTION_ID, GROUP_ID, opaqueData);

        require(
            hostileExecutor.receivedActivationDataHash() == keccak256(opaqueData), "opaque bytes forwarded unchanged"
        );
        require(
            groupManager.isGroupActive(address(token), ACTION_ID, GROUP_ID), "hostile executor may define its own data"
        );
    }

    function testDeactivationUsesRecordedStakeAndCachesRefundRecipientBeforeCallback() external {
        _activateHostileGroup(GROUP_ID);
        hostileExecutor.setStakeQuote(ACTIVATION_STAKE * 100);
        hostileExecutor.setDeactivationAttack(true);
        _atPhase(4);

        uint256 ownerBalanceBefore = token.balanceOf(GROUP_OWNER);
        uint256 attackerBalanceBefore = token.balanceOf(ATTACKER);
        vm.expectCall(
            address(hostileExecutor),
            abi.encodeCall(
                IGroupManagerExecutor.onGroupDeactivated, (address(token), 4, ACTION_ID, GROUP_ID, ACTIVATION_STAKE)
            )
        );
        _deactivateHostileGroup(ACTION_ID, GROUP_ID);

        require(
            token.balanceOf(GROUP_OWNER) == ownerBalanceBefore + ACTIVATION_STAKE,
            "original owner receives actual stake"
        );
        require(token.balanceOf(ATTACKER) == attackerBalanceBefore, "callback cannot redirect refund");
        require(memberNFT.ownerOf(GROUP_ID) == ATTACKER, "callback changed the mock NFT owner");
        require(!hostileExecutor.reentrantDeactivationSucceeded(), "callback cannot reenter manager");
        (bool active,,, address recordedExecutor) = groupManager.groupActivation(address(token), ACTION_ID, GROUP_ID);
        require(
            !active && recordedExecutor == address(hostileExecutor), "executor record is retained after deactivation"
        );
        require(groupManager.totalActivationStake(address(token)) == 0, "reserve released");
        require(token.balanceOf(address(groupManager)) == 0, "recorded amount fully refunded");
    }

    function testDeactivationCallbackFailureDoesNotBlockRefundOrAuthorizationRevocation() external {
        _activateHostileGroup(GROUP_ID);
        hostileExecutor.setFailDeactivation(true);
        _atPhase(4);

        uint256 ownerBalanceBefore = token.balanceOf(GROUP_OWNER);
        _deactivateHostileGroup(ACTION_ID, GROUP_ID);

        require(
            token.balanceOf(GROUP_OWNER) == ownerBalanceBefore + ACTIVATION_STAKE, "refund survives callback failure"
        );
        require(!groupManager.isGroupActive(address(token), ACTION_ID, GROUP_ID), "activation revoked");
        (bool active,,, address recordedExecutor) = groupManager.groupActivation(address(token), ACTION_ID, GROUP_ID);
        require(
            !active && recordedExecutor == address(hostileExecutor), "executor record is retained after deactivation"
        );
        require(groupManager.totalActivationStake(address(token)) == 0, "stake reserve cleared");
    }

    function testSameExecutorActivationsRemainScopedToTheirActionIds() external {
        _createActionWith(ACTION_2, _targetData());
        submit.setProposalExecutor(address(token), ACTION_2, address(hostileExecutor));
        memberNFT.setOwner(GROUP_8, GROUP_OWNER);
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE * 2);
        _activateHostileGroup(GROUP_ID);
        _activateHostileGroup(ACTION_2, GROUP_8);

        _atPhase(4);
        _deactivateHostileGroup(ACTION_ID, GROUP_ID);

        require(!groupManager.isGroupActive(address(token), ACTION_ID, GROUP_ID), "first action deactivated");
        require(groupManager.isGroupActive(address(token), ACTION_2, GROUP_8), "second action stays active");
        (bool firstActive,,, address firstExecutor) = groupManager.groupActivation(address(token), ACTION_ID, GROUP_ID);
        (bool secondActive,,, address secondExecutor) = groupManager.groupActivation(address(token), ACTION_2, GROUP_8);
        require(!firstActive && firstExecutor == address(hostileExecutor), "first action record retained but inactive");
        require(secondActive && secondExecutor == address(hostileExecutor), "second action remains authorized");
        require(
            groupManager.totalActivationStake(address(token)) == ACTIVATION_STAKE,
            "second action stake remains reserved"
        );
    }

    function testRelationWriteAuthorizationExpiresForOnlyTheDeactivatedAction() external {
        _createActionWith(ACTION_2, _targetData());
        submit.setProposalExecutor(address(token), ACTION_2, address(hostileExecutor));
        memberNFT.setOwner(GROUP_8, GROUP_OWNER);
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE * 2);
        _activateHostileGroup(GROUP_ID);
        _activateHostileGroup(ACTION_2, GROUP_8);

        _atPhase(4);
        _deactivateHostileGroup(ACTION_ID, GROUP_ID);

        vm.prank(address(hostileExecutor));
        vm.expectRevert(
            abi.encodeWithSelector(
                IGroupMemberRelationErrors.UnauthorizedExecutor.selector, address(hostileExecutor), GROUP_ID
            )
        );
        groupMemberRelation.setParent(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, GROUP_ID);
        require(!groupMemberRelation.hasRelation(GROUP_ID, MEMBER1_ID), "expired authorization writes no relation");

        vm.prank(address(hostileExecutor));
        groupMemberRelation.setParent(address(token), ACTION_2, GROUP_8, MEMBER1_ID, GROUP_8);
        require(
            groupMemberRelation.hasRelation(GROUP_8, MEMBER1_ID),
            "other action retains independent relation write permission"
        );
        (uint256 parent,) = groupMemberRelation.parentId(GROUP_8, MEMBER1_ID);
        require(parent == GROUP_8, "relation records the group owner as the parent");
    }

    function _activateHostileGroup(uint256 groupId) private {
        _activateHostileGroup(ACTION_ID, groupId);
    }

    function _activateHostileGroup(uint256 actionId, uint256 groupId) private {
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        vm.prank(GROUP_OWNER);
        groupManager.activateGroup(address(token), actionId, groupId, abi.encode(_defaultConfig()));
    }

    function _deactivateHostileGroup(uint256 actionId, uint256 groupId) private {
        vm.prank(GROUP_OWNER);
        groupManager.deactivateGroup(address(token), actionId, groupId);
    }
}
