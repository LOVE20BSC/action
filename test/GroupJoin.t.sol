// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {IGroupJoin, IGroupJoinErrors, IGroupJoinEvents, JoinInfo, ProviderQuotaInfo} from "../src/interfaces/IGroupJoin.sol";
import {IGroupMemberRelation} from "../src/interfaces/IGroupMemberRelation.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {
    GroupJoinContext,
    IGroupJoinExecutor,
    IGroupJoinExecutorErrors,
    IGroupJoinCallback,
    IGroupWithdrawCallback,
    IGroupExitCallback,
    IVerificationInfoCallback,
    IProviderQuotaCallback
} from "../src/interfaces/IGroupJoinExecutor.sol";
import {GroupJoinCallbacks} from "../src/GroupJoinCallbacks.sol";
import {IGroupManagerExecutor} from "../src/interfaces/IGroupManagerExecutor.sol";
import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";
import {ExhaustedGroupCallbacks} from "./mocks/GroupActionExecutorMocks.sol";

// A different business rule, with no dependency on GroupActionExecutor or its libraries.
contract OtherGroupExecutor is IGroupManagerExecutor, IGroupJoinExecutor, IGroupJoinCallback, IGroupWithdrawCallback {
    address public immutable GROUP_JOIN_ADDRESS;
    uint256 public firstJoins;
    uint256 public balanceAtJoin;
    uint256 public balanceAtWithdrawal;
    uint256 private _maximum = 8e18;

    function setMaximum(uint256 newMaximum) external {
        _maximum = newMaximum;
    }

    function maxJoinAmount(address, uint256) external view returns (uint256 amount) {
        return _maximum;
    }

    constructor(address groupJoinAddress) {
        GROUP_JOIN_ADDRESS = groupJoinAddress;
    }

    function requiredGroupActivationStakeAmount(address, uint256) external pure returns (uint256) { return 0; }
    function isGroupActionCreated(address, uint256) external pure returns (bool) { return true; }
    function onGroupActivated(address, uint256, uint256, uint256, uint256) external pure {}
    function onGroupDeactivated(address, uint256, uint256, uint256, uint256) external pure {}

    function onGroupActionJoined(GroupJoinContext calldata context, bool, string[] calldata verificationValues) external {
        if (msg.sender != GROUP_JOIN_ADDRESS) revert NotGroupJoin(msg.sender);
        if (context.ownAmountBefore == 0 && context.providerAmountBefore == 0) ++firstJoins;
        IGroupJoin ledger = IGroupJoin(msg.sender);
        JoinInfo memory info = ledger.joinInfo(context.tokenAddress, context.round, context.actionId, context.memberId);
        require(info.groupId == context.groupId, "membership visible");
        require(IGroupMemberRelation(ledger.GROUP_MEMBER_RELATION_ADDRESS()).hasRelation(context.groupId, context.memberId), "parent visible");
        if (verificationValues.length != 0) _checkSavedValues(context, verificationValues);
        balanceAtJoin = _balance(context);
    }

    function onGroupActionWithdrawn(GroupJoinContext calldata context) external {
        if (msg.sender != GROUP_JOIN_ADDRESS) revert NotGroupJoin(msg.sender);
        balanceAtWithdrawal = _balance(context);
    }

    function _balance(GroupJoinContext calldata context) internal view returns (uint256) {
        address asset = IGroupJoin(msg.sender).joinTokenAddress(context.tokenAddress, context.actionId);
        return IERC20(asset).balanceOf(msg.sender);
    }

    function _checkSavedValues(GroupJoinContext calldata context, string[] calldata values) internal view {
        (, string[] memory saved) = IGroupJoin(msg.sender).verificationInfosByRound(
            context.tokenAddress, context.round, context.actionId, context.memberId
        );
        require(keccak256(abi.encode(saved)) == keccak256(abi.encode(values)), "saved values visible");
    }
}

contract NotifiedGroupExecutor is OtherGroupExecutor, IGroupExitCallback, IProviderQuotaCallback, IVerificationInfoCallback {
    struct QuotaObservation {
        uint256 memberId;
        uint256 beforeAmount;
        uint256 afterAmount;
        uint256 ledgerAmount;
        uint256 balance;
    }

    QuotaObservation[] public observations;
    bool public sawExit;

    constructor(address groupJoinAddress) OtherGroupExecutor(groupJoinAddress) {}

    function onGroupActionExited(GroupJoinContext calldata context, bool) external {
        if (msg.sender != GROUP_JOIN_ADDRESS) revert NotGroupJoin(msg.sender);
        sawExit = !IGroupJoin(msg.sender).isJoined(context.tokenAddress, context.actionId, context.memberId);
    }

    function onProviderQuotaChanged(GroupJoinContext calldata context, uint256 beforeAmount, uint256 afterAmount) external {
        if (msg.sender != GROUP_JOIN_ADDRESS) revert NotGroupJoin(msg.sender);
        IGroupJoin ledger = IGroupJoin(msg.sender);
        address asset = ledger.joinTokenAddress(context.tokenAddress, context.actionId);
        ProviderQuotaInfo memory quota = ledger.providerQuota(asset, context.groupId, context.providerId, context.memberId);
        observations.push(QuotaObservation(context.memberId, beforeAmount, afterAmount, quota.quotaAmount, _balance(context)));
    }

    function onVerificationInfoUpdated(GroupJoinContext calldata context, string[] calldata values) external view {
        if (msg.sender != GROUP_JOIN_ADDRESS) revert NotGroupJoin(msg.sender);
        _checkSavedValues(context, values);
    }
}

contract GroupJoinTest is GroupActionExecutorTestBase, IGroupJoinEvents {
    uint8 private constant FLAGS = GroupJoinCallbacks.JOIN | GroupJoinCallbacks.WITHDRAW;
    uint256 private constant OTHER_ACTION = ACTION_ID + 1;
    OtherGroupExecutor private other;

    function setUp() public override {
        super.setUp();
        other = new OtherGroupExecutor(address(groupJoin));
        submit.setProposalExecutor(address(token), OTHER_ACTION, address(other));
    }

    function _register(uint256 minimum, uint8 flags) private {
        groupJoin.registerAction(
            address(token), OTHER_ACTION, address(joinToken), minimum, new string[](0), new string[](0), flags
        );
    }

    function _openBoth() private {
        vm.prank(address(other));
        _register(2e18, FLAGS);
        _openJoinPhase();
        vm.prank(GROUP_OWNER);
        groupManager.activateGroup(address(token), OTHER_ACTION, GROUP_ID, "other");
        _fundJoinTokenFor(GROUP_OWNER, 10e18);
        _grantQuota(GROUP_ID, MEMBER1_ID, 10e18);
    }

    function _openWithCallbacks(uint8 flags) private returns (NotifiedGroupExecutor observer) {
        observer = new NotifiedGroupExecutor(address(groupJoin));
        submit.setProposalExecutor(address(token), OTHER_ACTION, address(observer));
        vm.prank(address(observer));
        _register(2e18, flags);
        _openJoinPhase();
        vm.prank(GROUP_OWNER);
        groupManager.activateGroup(address(token), OTHER_ACTION, GROUP_ID, "other");
    }

    function _joinOther(uint256 amount, uint256 providerId) private {
        vm.prank(MEMBER1);
        groupJoin.join(address(token), OTHER_ACTION, GROUP_ID, MEMBER1_ID, amount, providerId, new string[](0));
    }

    function _quota() private view returns (ProviderQuotaInfo memory) {
        return groupJoin.providerQuota(address(joinToken), GROUP_ID, GROUP_ID, MEMBER1_ID);
    }

    function testOnlyConfiguredProposalExecutorCanRegisterOnce() external {
        vm.expectRevert(abi.encodeWithSelector(
            IGroupJoinErrors.InvalidGroupJoinExecutor.selector, address(token), OTHER_ACTION, address(this)
        ));
        _register(2e18, FLAGS);
        OtherGroupExecutor mismatch = new OtherGroupExecutor(address(0x123));
        submit.setProposalExecutor(address(token), OTHER_ACTION, address(mismatch));
        vm.expectRevert(abi.encodeWithSelector(
            IGroupJoinErrors.InvalidGroupJoinExecutor.selector, address(token), OTHER_ACTION, address(mismatch)
        ));
        vm.prank(address(mismatch));
        _register(2e18, FLAGS);

        submit.setProposalExecutor(address(token), OTHER_ACTION, address(other));
        vm.expectEmit(true, true, true, true, address(groupJoin));
        emit GroupJoinRegistered({
            tokenAddress: address(token),
            actionId: OTHER_ACTION,
            executor: address(other),
            joinTokenAddress: address(joinToken),
            minJoinAmount: 2e18,
            callbackFlags: FLAGS,
            createdPhase: CREATION_PHASE
        });
        vm.prank(address(other));
        _register(2e18, FLAGS);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.AlreadyCreated.selector, address(token), OTHER_ACTION));
        vm.prank(address(other));
        _register(3e18, FLAGS);
        require(groupJoin.joinTokenAddress(address(token), OTHER_ACTION) == address(joinToken), "registered token");
        require(groupJoin.minJoinAmount(address(token), OTHER_ACTION) == 2e18, "fixed minimum");
        require(groupJoin.minJoinAmount(address(token), ACTION_ID) == 1e18, "separate action minimum");
        require(executor.minJoinAmount(address(token), OTHER_ACTION) == 0, "other executor's action");
        require(executor.joinTokenAddress(address(token), OTHER_ACTION) == address(0), "action belongs to other");
        GroupJoinContext memory context;
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinExecutorErrors.NotGroupJoin.selector, address(this)));
        executor.onGroupActionJoined(context, true, new string[](0));
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinExecutorErrors.NotGroupJoin.selector, address(this)));
        executor.onGroupActionExited(context, true);
    }

    function testZeroFlagsSkipBusinessCallbacksAndRejectUnknownFlags() external {
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.InvalidGroupJoinCallbackFlags.selector, 128));
        vm.prank(address(other));
        _register(0, 128);
        vm.prank(address(other));
        _register(0, 0);
        _openJoinPhase();
        vm.prank(GROUP_OWNER);
        groupManager.activateGroup(address(token), OTHER_ACTION, GROUP_ID, "other");
        _fundJoinTokenFor(MEMBER1, 1e18);
        _joinOther(1e18, 0);
        require(other.firstJoins() == 0, "no join hook");
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.NoVerificationFields.selector, address(token), OTHER_ACTION));
        vm.prank(MEMBER1);
        groupJoin.updateVerificationInfo(address(token), OTHER_ACTION, MEMBER1_ID, new string[](0));
        vm.prank(MEMBER1);
        groupJoin.withdraw(address(token), OTHER_ACTION, MEMBER1_ID, 1);
        _exitOn(address(token), OTHER_ACTION, MEMBER1_ID);
        require(joinToken.balanceOf(MEMBER1) == 1e18, "no withdrawal hook");
    }

    function testRegisteredMinimumAndDynamicMaximumApplyWithoutCallbacks() external {
        NotifiedGroupExecutor observer = _openWithCallbacks(0);
        _fundJoinTokenFor(MEMBER1, 5e18);
        _fundJoinTokenFor(GROUP_OWNER, 4e18);
        _grantQuota(GROUP_ID, MEMBER1_ID, 4e18);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.BelowMinJoinAmount.selector, 1e18, 2e18));
        _joinOther(1e18, 0);
        _joinOther(3e18, 0);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.BelowMinJoinAmount.selector, 1e18, 2e18));
        _joinOther(1e18, GROUP_ID);
        observer.setMaximum(5e18);
        _joinOther(2e18, GROUP_ID);
        vm.expectRevert(abi.encodeWithSelector(
            IGroupJoinErrors.ActionMaxJoinAmountExceeded.selector, MEMBER1_ID, 5e18 + 1, 5e18
        ));
        _joinOther(1, GROUP_ID);
        observer.setMaximum(0);
        vm.expectRevert(abi.encodeWithSelector(
            IGroupJoinErrors.ActionMaxJoinAmountExceeded.selector, MEMBER1_ID, 5e18 + 1, 0
        ));
        _joinOther(1, 0);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.WithdrawBelowMinJoinAmount.selector, 1e18, 2e18));
        vm.prank(MEMBER1);
        groupJoin.withdraw(address(token), OTHER_ACTION, MEMBER1_ID, 2e18);
        vm.prank(MEMBER1);
        groupJoin.withdraw(address(token), OTHER_ACTION, MEMBER1_ID, 1e18);
        require(observer.firstJoins() == 0 && observer.balanceAtWithdrawal() == 0, "callbacks off");
        require(_quota().usedAmount == 2e18 && joinToken.balanceOf(MEMBER1) == 3e18, "minimum retained per source");
    }

    function testLimitChecksPrecedeOptionalCallbacks() external {
        _openBoth();
        _fundJoinTokenFor(MEMBER1, 8e18);
        vm.expectCall(address(other), abi.encodePacked(IGroupJoinCallback.onGroupActionJoined.selector), 2);
        vm.expectCall(address(other), abi.encodePacked(IGroupWithdrawCallback.onGroupActionWithdrawn.selector), 2);
        _joinOther(4e18, 0);
        require(other.balanceAtJoin() == 14e18, "join after deposit");
        other.setMaximum(5e18);
        vm.expectRevert(abi.encodeWithSelector(
            IGroupJoinErrors.ActionMaxJoinAmountExceeded.selector, MEMBER1_ID, 6e18, 5e18
        ));
        _joinOther(2e18, 0);
        require(joinToken.balanceOf(MEMBER1) == 4e18 && other.balanceAtJoin() == 14e18, "deposit rolled back");
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.WithdrawBelowMinJoinAmount.selector, 1e18, 2e18));
        vm.prank(MEMBER1);
        groupJoin.withdraw(address(token), OTHER_ACTION, MEMBER1_ID, 3e18);
        require(joinToken.balanceOf(MEMBER1) == 4e18 && other.balanceAtWithdrawal() == 0, "refund rolled back");
        other.setMaximum(6e18);
        _joinOther(2e18, 0);
        require(other.balanceAtJoin() == 16e18, "append after deposit");
        vm.prank(MEMBER1);
        groupJoin.withdraw(address(token), OTHER_ACTION, MEMBER1_ID, 4e18);
        require(joinToken.balanceOf(MEMBER1) == 6e18 && other.firstJoins() == 1, "updated maximum");
        require(other.balanceAtWithdrawal() == 12e18, "partial withdrawal after refund");
        vm.prank(MEMBER1);
        groupJoin.withdraw(address(token), OTHER_ACTION, MEMBER1_ID, 2e18);
        require(other.balanceAtWithdrawal() == 10e18, "full withdrawal after refund");
    }

    function testOptionalCallbacksSeeVerificationAndQuotaChanges() external {
        other = new NotifiedGroupExecutor(address(groupJoin));
        submit.setProposalExecutor(address(token), OTHER_ACTION, address(other));
        string[] memory data = new string[](1);
        data[0] = "proof";
        vm.prank(address(other));
        groupJoin.registerAction(address(token), OTHER_ACTION, address(joinToken), 2e18, data, data, GroupJoinCallbacks.ALL);
        _openJoinPhase();
        vm.prank(GROUP_OWNER);
        groupManager.activateGroup(address(token), OTHER_ACTION, GROUP_ID, "other");
        _fundJoinTokenFor(GROUP_OWNER, 6e18);
        _grantQuota(GROUP_ID, MEMBER1_ID, 4e18);
        data[0] = "initial";
        vm.prank(MEMBER1);
        groupJoin.join(address(token), OTHER_ACTION, GROUP_ID, MEMBER1_ID, 3e18, GROUP_ID, data);
        GroupJoinContext memory context = GroupJoinContext({
            tokenAddress: address(token),
            actionId: OTHER_ACTION,
            round: 2,
            groupId: GROUP_ID,
            memberId: MEMBER1_ID,
            providerId: GROUP_ID,
            ownAmountBefore: 0,
            providerAmountBefore: 3e18
        });
        data[0] = "new";
        bytes memory update = abi.encodeCall(IVerificationInfoCallback.onVerificationInfoUpdated, (context, data));
        vm.mockCallRevert(address(other), update, abi.encodeWithSignature("Error(string)", "reject"));
        vm.expectRevert(bytes("reject"));
        vm.prank(MEMBER1);
        groupJoin.updateVerificationInfo(address(token), OTHER_ACTION, MEMBER1_ID, data);
        string memory proof = _verificationValue(address(token), OTHER_ACTION, MEMBER1_ID, "proof");
        require(keccak256(bytes(proof)) == keccak256("initial"), "unchanged");
        vm.clearMockedCalls();
        vm.expectCall(address(other), update);
        vm.prank(MEMBER1);
        groupJoin.updateVerificationInfo(address(token), OTHER_ACTION, MEMBER1_ID, data);
        vm.expectCall(address(other), abi.encodeCall(IProviderQuotaCallback.onProviderQuotaChanged, (context, 4e18, 6e18)));
        _grantQuota(GROUP_ID, MEMBER1_ID, 2e18);
        vm.expectCall(address(other), abi.encodeCall(IProviderQuotaCallback.onProviderQuotaChanged, (context, 6e18, 5e18)));
        vm.prank(GROUP_OWNER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, GROUP_ID, _ids(MEMBER1_ID), _ids(1e18));
        vm.expectCall(address(other), abi.encodeCall(IProviderQuotaCallback.onProviderQuotaChanged, (context, 5e18, 0)));
        vm.expectCall(address(other), abi.encodeCall(IGroupExitCallback.onGroupActionExited, (context, true)), 1);
        bytes memory reason = abi.encodeWithSignature("Error(string)", "offline");
        vm.mockCallRevert(address(other), hex"", reason);
        _expectFailure(IProviderQuotaCallback.onProviderQuotaChanged.selector, reason);
        _expectFailure(IGroupExitCallback.onGroupActionExited.selector, reason);
        _quotaRemove(GROUP_ID, MEMBER1_ID);
        require(joinToken.balanceOf(GROUP_OWNER) == 6e18 && !groupJoin.isGroupMember(GROUP_ID, MEMBER1_ID), "refunded");
    }

    function testQuotaRevocationEmitsExitWithoutExitSubscription() external {
        _openBoth();
        _joinOther(2e18, GROUP_ID);
        vm.expectEmit(true, true, true, true, address(groupJoin));
        emit GroupActionExited({
            tokenAddress: address(token),
            actionId: OTHER_ACTION,
            memberId: MEMBER1_ID,
            round: 2,
            groupId: GROUP_ID
        });
        _quotaRemove(GROUP_ID, MEMBER1_ID);
        require(!groupJoin.isJoined(address(token), OTHER_ACTION, MEMBER1_ID), "quota revoked");
    }

    function testOnlyFirstJoinAndLastExitForThisActionAcrossRounds() external {
        NotifiedGroupExecutor observer = _openWithCallbacks(
            GroupJoinCallbacks.FIRST_MEMBER_JOIN | GroupJoinCallbacks.LAST_MEMBER_EXIT
        );
        _fundJoinTokenFor(MEMBER1, 5e18);
        _fundJoinTokenFor(MEMBER2, 2e18);
        _join(MEMBER1_ID, 1e18, 0);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.BelowMinJoinAmount.selector, 1e18, 2e18));
        _joinOther(1e18, 0);

        vm.expectCall(address(observer), abi.encodePacked(IGroupJoinCallback.onGroupActionJoined.selector), 2);
        vm.expectCall(address(observer), abi.encodePacked(IGroupExitCallback.onGroupActionExited.selector), 1);
        _joinOther(2e18, 0);
        _joinOther(1e18, 0);
        _atPhase(4);
        _joinOn(address(token), OTHER_ACTION, GROUP_ID, MEMBER2_ID, 2e18);
        require(observer.firstJoins() == 1, "existing group carried over");
        _exitOn(address(token), OTHER_ACTION, MEMBER1_ID);
        require(!observer.sawExit(), "another member remains");
        vm.prank(MEMBER2);
        groupJoin.withdraw(address(token), OTHER_ACTION, MEMBER2_ID, 2e18);
        require(observer.sawExit(), "last member withdrew");
        _joinOther(2e18, 0);
        require(observer.firstJoins() == 2, "first again in the same round");
    }

    function testOverlappingSubscriptionsReportEachTransitionOnceInBatchOrder() external {
        NotifiedGroupExecutor observer = _openWithCallbacks(GroupJoinCallbacks.ALL);
        _fundJoinTokenFor(GROUP_OWNER, 5e18);
        _grantQuota(GROUP_ID, MEMBER1_ID, 3e18);
        _grantQuota(GROUP_ID, MEMBER2_ID, 2e18);
        GroupJoinContext memory context = GroupJoinContext({
            tokenAddress: address(token),
            actionId: OTHER_ACTION,
            round: 2,
            groupId: GROUP_ID,
            memberId: MEMBER1_ID,
            providerId: GROUP_ID,
            ownAmountBefore: 0,
            providerAmountBefore: 0
        });
        string[] memory values = new string[](0);
        vm.expectCall(address(observer), abi.encodeCall(IGroupJoinCallback.onGroupActionJoined, (context, true, values)), 1);
        _joinOther(2e18, GROUP_ID);
        context.providerAmountBefore = 2e18;
        vm.expectCall(address(observer), abi.encodeCall(IGroupJoinCallback.onGroupActionJoined, (context, false, values)), 1);
        _joinOther(1e18, GROUP_ID);
        context.memberId = MEMBER2_ID;
        context.providerAmountBefore = 0;
        vm.expectCall(address(observer), abi.encodeCall(IGroupJoinCallback.onGroupActionJoined, (context, false, values)), 1);
        vm.prank(MEMBER2);
        groupJoin.join(address(token), OTHER_ACTION, GROUP_ID, MEMBER2_ID, 2e18, GROUP_ID, values);

        uint256[] memory memberIds = new uint256[](2);
        memberIds[0] = MEMBER2_ID;
        memberIds[1] = MEMBER1_ID;
        context.providerAmountBefore = 2e18;
        vm.expectCall(address(observer), abi.encodeCall(IGroupExitCallback.onGroupActionExited, (context, false)), 1);
        context.memberId = MEMBER1_ID;
        context.providerAmountBefore = 3e18;
        vm.expectCall(address(observer), abi.encodeCall(IGroupExitCallback.onGroupActionExited, (context, true)), 1);
        vm.prank(GROUP_OWNER);
        groupJoin.removeProviderQuotas(address(joinToken), GROUP_ID, GROUP_ID, memberIds);
    }

    function testQuotaCallbacksSeeSettledBatchAndEachChangeInOrder() external {
        NotifiedGroupExecutor observer = _openWithCallbacks(GroupJoinCallbacks.ALL);
        _fundJoinTokenFor(GROUP_OWNER, 10e18);
        _grantQuota(GROUP_ID, MEMBER1_ID, 4e18);
        _joinOther(3e18, GROUP_ID);

        uint256[] memory members = new uint256[](3);
        members[0] = MEMBER1_ID;
        members[1] = MEMBER2_ID;
        members[2] = MEMBER1_ID;
        uint256[] memory amounts = new uint256[](3);
        amounts[0] = 1e18;
        amounts[1] = 2e18;
        amounts[2] = 3e18;
        vm.prank(GROUP_OWNER);
        groupJoin.addProviderQuotas(address(joinToken), GROUP_ID, GROUP_ID, members, amounts);
        _checkObservation(observer, 0, 4e18, 5e18, 8e18, 10e18);
        _checkObservation(observer, 1, 5e18, 8e18, 8e18, 10e18);
        vm.prank(GROUP_OWNER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, GROUP_ID, members, amounts);
        _checkObservation(observer, 2, 8e18, 7e18, 4e18, 4e18);
        _checkObservation(observer, 3, 7e18, 4e18, 4e18, 4e18);
        _quotaRemove(GROUP_ID, MEMBER1_ID);
        _checkObservation(observer, 4, 4e18, 0, 0, 0);
        require(observer.sawExit(), "exit after membership removal");
    }

    function _checkObservation(
        NotifiedGroupExecutor observer,
        uint256 index,
        uint256 expectedBefore,
        uint256 expectedAfter,
        uint256 expectedQuota,
        uint256 expectedBalance
    ) private view {
        (uint256 memberId, uint256 prior, uint256 next, uint256 quota, uint256 balance) = observer.observations(index);
        require(memberId == MEMBER1_ID && prior == expectedBefore && next == expectedAfter, "individual change");
        require(quota == expectedQuota && balance == expectedBalance, "settled batch");
    }

    function _expectFailure(bytes4 callbackSelector, bytes memory reason) private {
        vm.expectEmit(true, true, true, true, address(groupJoin));
        emit GroupJoinCallbackFailed({
            tokenAddress: address(token),
            actionId: OTHER_ACTION,
            memberId: MEMBER1_ID,
            round: 2,
            callbackSelector: callbackSelector,
            errorLength: reason.length,
            errorPrefix: bytes32(reason)
        });
    }

    function testWithdrawalFailureRecordsOriginalLengthAndFirstWord() external {
        _openBoth();
        _fundJoinTokenFor(MEMBER1, 2e18);
        bytes memory word = hex"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
        _checkWithdrawalFailure(hex"");
        _checkWithdrawalFailure(hex"abcd01");
        _checkWithdrawalFailure(word);
        _checkWithdrawalFailure(bytes.concat(word, hex"ff"));
        _checkWithdrawalFailure(bytes.concat(word, new bytes(4096)));
    }

    function _checkWithdrawalFailure(bytes memory reason) private {
        _joinOther(2e18, 0);
        bytes4 selector = IGroupWithdrawCallback.onGroupActionWithdrawn.selector;
        vm.mockCallRevert(address(other), abi.encodePacked(selector), reason);
        _expectFailure(selector, reason);
        vm.prank(MEMBER1);
        groupJoin.withdraw(address(token), OTHER_ACTION, MEMBER1_ID, 2e18);
        vm.clearMockedCalls();
        require(joinToken.balanceOf(MEMBER1) == 2e18, "full refund despite callback failure");
        require(!groupJoin.isJoined(address(token), OTHER_ACTION, MEMBER1_ID), "membership ended");
    }

    function testQuotaMovesAcrossExecutorsOnlyAfterRelease() external {
        _openBoth();
        require(_quota().unusedAmount == 10e18, "grant before membership");
        _join(MEMBER1_ID, 3e18, GROUP_ID);
        vm.expectRevert(abi.encodeWithSelector(
            IGroupJoinErrors.ProviderQuotaInUse.selector, GROUP_ID, address(token), ACTION_ID
        ));
        _joinOther(2e18, GROUP_ID);
        require(other.firstJoins() == 0, "failed join rolled back callback");
        _exit(MEMBER1_ID);
        require(_quota().unusedAmount == 10e18 && joinToken.balanceOf(GROUP_OWNER) == 0, "restored in custody");
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.BelowMinJoinAmount.selector, 1e18, 2e18));
        _joinOther(1e18, GROUP_ID);
        _joinOther(3e18, GROUP_ID);
        _joinOther(5e18, GROUP_ID);
        require(other.firstJoins() == 1 && _quota().boundActionId == OTHER_ACTION, "one position at other");
        vm.expectRevert(abi.encodeWithSelector(
            IGroupJoinErrors.ActionMaxJoinAmountExceeded.selector, MEMBER1_ID, 8e18 + 1, 8e18
        ));
        _joinOther(1, GROUP_ID);
        require(groupJoin.isJoined(address(token), OTHER_ACTION, MEMBER1_ID), "shared participation");
        require(!executor.isJoined(address(token), OTHER_ACTION, MEMBER1_ID), "executor scope");
        _fundJoinTokenFor(MEMBER1, 1e18);
        _join(MEMBER1_ID, 1e18, 0);
        _exit(MEMBER1_ID);
        require(executor.isGroupMember(GROUP_ID, MEMBER1_ID), "other action keeps membership");
        _atPhase(4);
        _quotaRemove(GROUP_ID, MEMBER1_ID);
        require(!groupJoin.isGroupMember(GROUP_ID, MEMBER1_ID), "last action released");
        require(groupJoin.joinInfo(address(token), 2, OTHER_ACTION, MEMBER1_ID).providerAmount == 8e18, "frozen amount");
        (uint256 parent, uint256 since) = groupMemberRelation.parentId(GROUP_ID, MEMBER1_ID);
        require(parent == GROUP_ID && since == 3, "permanent relation");
        require(joinToken.balanceOf(GROUP_OWNER) == 10e18, "full refund on removal");
    }

    function testRejectedCallbackLeavesNoParticipationOrParent() external {
        _openBoth();
        vm.mockCallRevert(
            address(other), abi.encodePacked(IGroupJoinCallback.onGroupActionJoined.selector),
            abi.encodeWithSignature("Error(string)", "reject")
        );
        vm.expectRevert(bytes("reject"));
        _joinOther(2e18, GROUP_ID);
        vm.clearMockedCalls();
        require(!groupJoin.isGroupMember(GROUP_ID, MEMBER1_ID) && other.firstJoins() == 0, "rejected");
        require(!groupMemberRelation.hasRelation(GROUP_ID, MEMBER1_ID), "no parent");
        (, uint256 parentGroupCount) = groupMemberRelation.groupIdsWithParentByMemberId(MEMBER1_ID, 0, 0, false);
        require(parentGroupCount == 0, "parent index rolled back");
        require(_quota().usedAmount == 0 && joinToken.balanceOf(address(groupJoin)) == 10e18, "grant intact");
    }

    function testUnavailableExecutorCannotPreventWithdrawExitOrRevoke() external {
        _openBoth();
        _fundJoinTokenFor(MEMBER1, 4e18);
        _joinOther(4e18, 0);
        _joinOther(3e18, GROUP_ID);
        _fundJoinTokenFor(GROUP_OWNER, 2e18);
        _grantQuota(GROUP_ID, MEMBER2_ID, 2e18);
        vm.prank(MEMBER2);
        groupJoin.join(address(token), OTHER_ACTION, GROUP_ID, MEMBER2_ID, 2e18, GROUP_ID, new string[](0));
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.WithdrawBelowMinJoinAmount.selector, 1e18, 2e18));
        vm.prank(MEMBER1);
        groupJoin.withdraw(address(token), OTHER_ACTION, MEMBER1_ID, 3e18);
        bytes memory reason = abi.encodeWithSignature("Error(string)", "offline");
        vm.mockCallRevert(address(other), hex"", reason);
        vm.expectRevert(bytes("offline"));
        vm.prank(MEMBER1);
        groupJoin.withdraw(address(token), OTHER_ACTION, MEMBER1_ID, 2e18);
        vm.prank(GROUP_OWNER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, GROUP_ID, _ids(MEMBER1_ID), _ids(7e18));
        require(joinToken.balanceOf(GROUP_OWNER) == 7e18 && joinToken.balanceOf(MEMBER1) == 0, "only provider refunded");
        _expectFailure(IGroupWithdrawCallback.onGroupActionWithdrawn.selector, reason);
        vm.prank(MEMBER1);
        groupJoin.withdraw(address(token), OTHER_ACTION, MEMBER1_ID, 4e18);
        require(groupJoin.isJoined(address(token), OTHER_ACTION, MEMBER1_ID), "funded position remains");
        _exitOn(address(token), OTHER_ACTION, MEMBER1_ID);
        require(_quota().unusedAmount == 3e18 && joinToken.balanceOf(MEMBER1) == 4e18, "exit");
        _quotaRemove(GROUP_ID, MEMBER1_ID);
        _quotaRemove(GROUP_ID, MEMBER2_ID);
        require(!groupJoin.isGroupMember(GROUP_ID, MEMBER2_ID), "revoked active grant");
        require(joinToken.balanceOf(GROUP_OWNER) == 12e18 && joinToken.balanceOf(address(groupJoin)) == 0, "refunds");
    }

    function testExhaustedWithdrawalNotificationLeavesGasForSubscribedExit() external {
        NotifiedGroupExecutor observer = _openWithCallbacks(GroupJoinCallbacks.WITHDRAW | GroupJoinCallbacks.EXIT);
        _fundJoinTokenFor(MEMBER1, 2e18);
        _joinOther(2e18, 0);
        ExhaustedGroupCallbacks exhausted = new ExhaustedGroupCallbacks();
        vm.etch(address(observer), address(exhausted).code);
        vm.expectCallMinGas(
            address(observer), 0, 1_000_000, abi.encodePacked(IGroupExitCallback.onGroupActionExited.selector)
        );
        _expectFailure(IGroupWithdrawCallback.onGroupActionWithdrawn.selector, hex"");
        _expectFailure(IGroupExitCallback.onGroupActionExited.selector, hex"");
        vm.prank(MEMBER1);
        groupJoin.withdraw{gas: 4_000_000}(address(token), OTHER_ACTION, MEMBER1_ID, 2e18);
        require(joinToken.balanceOf(MEMBER1) == 2e18 && !groupJoin.isJoined(address(token), OTHER_ACTION, MEMBER1_ID));
    }

    function testAmountPagesFollowFrozenMemberOrder() external {
        _openBoth();
        _fundJoinTokenFor(MEMBER1, 2e18);
        _fundJoinTokenFor(MEMBER2, 4e18);
        _joinOther(2e18, 0);
        _joinOther(3e18, GROUP_ID);
        _joinOn(address(token), OTHER_ACTION, GROUP_ID, MEMBER2_ID, 4e18);
        _atPhase(4);
        _exitOn(address(token), OTHER_ACTION, MEMBER1_ID);
        (uint256[] memory ids, uint256[] memory amounts, uint256 count) =
            groupJoin.memberAmountsByGroupId(address(token), 2, OTHER_ACTION, GROUP_ID, 0, 2, true);
        require(count == 2 && ids[0] == MEMBER2_ID && amounts[0] == 4e18, "reverse order");
        require(ids[1] == MEMBER1_ID && amounts[1] == 5e18, "frozen mixed amount");
        (ids, amounts, count) = groupJoin.memberAmountsByGroupId(address(token), 2, OTHER_ACTION, GROUP_ID, 2, 1, false);
        require(count == 2 && ids.length == 0 && amounts.length == 0, "empty page");
        (ids, amounts, count) = groupJoin.memberAmountsByGroupId(address(token), 3, OTHER_ACTION, GROUP_ID, 0, 1, false);
        require(count == 1 && ids[0] == MEMBER2_ID && amounts[0] == 4e18, "current roster");
    }
}
