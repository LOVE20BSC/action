// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IActionParticipationIndexes} from "../src/interfaces/IActionParticipationIndexes.sol";
import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {IGroupActionJoinErrors, IGroupActionJoinEvents, JoinInfo} from "../src/interfaces/IGroupActionJoin.sol";
import {GroupActionExecutorTestBase, GroupActionExecutorVm} from "./GroupActionExecutorTestBase.sol";
import {MockGroupActionToken} from "./mocks/GroupActionExecutorMocks.sol";

interface IRefundViewObserver {
    function checkRefundView() external view;
}

contract RefundObservationToken is ERC20 {
    IRefundViewObserver private immutable _observer;
    bool private _observeRefund;
    bool private _failRefund;
    uint256 private _refundShortfall;

    constructor(IRefundViewObserver observer) ERC20("Refund Observation Token", "REFUND") {
        _observer = observer;
    }

    function mint(address recipient, uint256 amount) external {
        _mint(recipient, amount);
    }

    function configureRefund(
        bool observeRefund,
        uint256 refundShortfall,
        bool failRefund
    ) external {
        _observeRefund = observeRefund;
        _refundShortfall = refundShortfall;
        _failRefund = failRefund;
    }

    function balanceOf(address account) public view override returns (uint256) {
        if (_observeRefund) _observer.checkRefundView();
        return super.balanceOf(account);
    }

    function transfer(
        address recipient,
        uint256 amount
    ) public override returns (bool) {
        if (_observeRefund) _observer.checkRefundView();
        if (_failRefund) return false;
        return super.transfer(recipient, amount - _refundShortfall);
    }
}

contract GroupActionParticipationIndexesTest is GroupActionExecutorTestBase, IRefundViewObserver {
    enum RefundView {
        OwnOnly,
        Mixed,
        ProviderBatch
    }

    uint256 internal constant SECOND_ACTION_ID = ACTION_ID + 1;
    uint256 internal constant OWN_REFUND_AMOUNT = 10e18;
    uint256 internal constant FIRST_MEMBER_QUOTA = 15e18;
    uint256 internal constant FIRST_MEMBER_USED = 8e18;
    uint256 internal constant SECOND_MEMBER_QUOTA = 20e18;
    uint256 internal constant SECOND_MEMBER_USED = 12e18;
    uint256 internal constant SECOND_PROVIDER_ID = VERIFIER_ID;
    uint256 internal constant SECOND_PROVIDER_QUOTA = 9e18;
    uint256 internal constant SECOND_PROVIDER_USED = 7e18;
    uint256 internal constant LARGE_BATCH_SIZE = 33;
    uint256 internal constant LARGE_BATCH_QUOTA = 2e18;
    RefundView private _refundView;

    function testFinalOwnWithdrawalKeepsRefundViewConsistent() external {
        _assertOwnRefundIsAtomic(false);
    }

    function testOwnOnlyExitKeepsRefundViewConsistent() external {
        _assertOwnRefundIsAtomic(true);
    }

    function testFullOwnWithdrawTransfersThenEmitsWithdrawnThenExited() external {
        RefundObservationToken refundToken = _prepareOwnRefundCase();
        vm.recordLogs();

        vm.prank(MEMBER1);
        executor.withdraw(address(token), SECOND_ACTION_ID, MEMBER1_ID, OWN_REFUND_AMOUNT);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();

        require(logs.length == 3, "transfer, amount and exit");
        _assertRefundTransfer(logs[0], refundToken, MEMBER1, OWN_REFUND_AMOUNT);
        _assertOwnWithdrawal(logs[1], OWN_REFUND_AMOUNT);
        _assertBatchExitEvent(logs[2], MEMBER1_ID);
    }

    function testMixedExitKeepsProviderParticipationVisibleUntilOwnRefundCompletes() external {
        RefundObservationToken refundToken = _prepareRefundAction();
        _joinWithOwnRefundToken(refundToken);
        _grantRefundQuota(refundToken, _ids(MEMBER1_ID), _ids(FIRST_MEMBER_QUOTA), FIRST_MEMBER_QUOTA);
        _joinOnProviderQuota(MEMBER1_ID, FIRST_MEMBER_USED);
        refundToken.mint(VERIFIER, SECOND_PROVIDER_QUOTA);
        vm.prank(VERIFIER);
        refundToken.approve(address(executor), SECOND_PROVIDER_QUOTA);
        vm.prank(VERIFIER);
        executor.addProviderQuota(
            address(token),
            SECOND_ACTION_ID,
            GROUP_ID,
            SECOND_PROVIDER_ID,
            _ids(MEMBER1_ID),
            _ids(SECOND_PROVIDER_QUOTA)
        );
        _joinOnProviderQuota(SECOND_PROVIDER_ID, MEMBER1_ID, SECOND_PROVIDER_USED);
        _atPhase(4);

        _refundView = RefundView.Mixed;
        refundToken.configureRefund(true, 0, false);
        vm.recordLogs();
        _exitOn(address(token), SECOND_ACTION_ID, MEMBER1_ID);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();
        refundToken.configureRefund(false, 0, false);

        require(logs.length == 5, "refund, own amount, two restores and exit");
        _assertRefundTransfer(logs[0], refundToken, MEMBER1, OWN_REFUND_AMOUNT);
        _assertOwnWithdrawal(logs[1], OWN_REFUND_AMOUNT);
        _assertProviderRestored(logs[2], PROVIDER_ID, FIRST_MEMBER_USED);
        _assertProviderRestored(logs[3], SECOND_PROVIDER_ID, SECOND_PROVIDER_USED);
        _assertBatchExitEvent(logs[4], MEMBER1_ID);

        _assertRefundParticipation(0);
        _assertProviderQuotaUsage(PROVIDER_ID, FIRST_MEMBER_QUOTA, 0);
        _assertProviderQuotaUsage(SECOND_PROVIDER_ID, SECOND_PROVIDER_QUOTA, 0);
        require(refundToken.balanceOf(MEMBER1) == OWN_REFUND_AMOUNT, "member gets only own funds");
        require(
            refundToken.balanceOf(address(executor)) == FIRST_MEMBER_QUOTA + SECOND_PROVIDER_QUOTA,
            "provider quota remains escrowed"
        );

        JoinInfo memory prior = executor.joinInfo(address(token), 2, SECOND_ACTION_ID, MEMBER1_ID);
        require(prior.joinedRound == 2 && prior.groupId == GROUP_ID, "closed round keeps membership");
        require(
            prior.ownAmount == OWN_REFUND_AMOUNT
                && prior.providerAmount == FIRST_MEMBER_USED + SECOND_PROVIDER_USED,
            "closed round keeps both sources"
        );
        (uint256[] memory memberIds, uint256 count) =
            _indexes().memberIdsByActionId(address(token), 2, SECOND_ACTION_ID, 0, 1, false);
        require(count == 1 && memberIds[0] == MEMBER1_ID, "closed round keeps its member page");
    }

    function testProviderOnlyExitHasNoOwnTransferAndRestoresEachSourceBeforeExited() external {
        RefundObservationToken refundToken = _prepareRefundAction();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _grantRefundQuota(refundToken, _ids(MEMBER1_ID), _ids(FIRST_MEMBER_QUOTA), FIRST_MEMBER_QUOTA);
        _joinOnProviderQuota(MEMBER1_ID, FIRST_MEMBER_USED);
        refundToken.mint(VERIFIER, SECOND_PROVIDER_QUOTA);
        vm.prank(VERIFIER);
        refundToken.approve(address(executor), SECOND_PROVIDER_QUOTA);
        vm.prank(VERIFIER);
        executor.addProviderQuota(
            address(token),
            SECOND_ACTION_ID,
            GROUP_ID,
            SECOND_PROVIDER_ID,
            _ids(MEMBER1_ID),
            _ids(SECOND_PROVIDER_QUOTA)
        );
        _joinOnProviderQuota(SECOND_PROVIDER_ID, MEMBER1_ID, SECOND_PROVIDER_USED);
        _atPhase(4);

        vm.recordLogs();
        _exitOn(address(token), SECOND_ACTION_ID, MEMBER1_ID);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();

        require(logs.length == 3, "two restores and exited, without an own transfer");
        _assertProviderRestored(logs[0], PROVIDER_ID, FIRST_MEMBER_USED);
        _assertProviderRestored(logs[1], SECOND_PROVIDER_ID, SECOND_PROVIDER_USED);
        _assertBatchExitEvent(logs[2], MEMBER1_ID);
        require(refundToken.balanceOf(MEMBER1) == 0, "provider-only exit does not transfer to the member");
        require(
            refundToken.balanceOf(address(executor)) == FIRST_MEMBER_QUOTA + SECOND_PROVIDER_QUOTA,
            "both provider quotas remain escrowed"
        );
        _assertRefundParticipation(0);
        _assertProviderQuotaUsage(PROVIDER_ID, FIRST_MEMBER_QUOTA, 0);
        _assertProviderQuotaUsage(SECOND_PROVIDER_ID, SECOND_PROVIDER_QUOTA, 0);
        JoinInfo memory prior = executor.joinInfo(address(token), 2, SECOND_ACTION_ID, MEMBER1_ID);
        require(
            prior.ownAmount == 0 && prior.providerAmount == FIRST_MEMBER_USED + SECOND_PROVIDER_USED,
            "closed round keeps the provider participation"
        );
    }

    function testRefundTransferFailureRollsBackClearedParticipation() external {
        RefundObservationToken refundToken = _prepareOwnRefundCase();
        refundToken.configureRefund(true, 0, true);

        vm.prank(MEMBER1);
        vm.expectRevert(
            abi.encodeWithSelector(
                SafeERC20.SafeERC20FailedOperation.selector,
                address(refundToken)
            )
        );
        executor.withdraw(address(token), SECOND_ACTION_ID, MEMBER1_ID, OWN_REFUND_AMOUNT);
        refundToken.configureRefund(false, 0, false);

        require(refundToken.balanceOf(MEMBER1) == 0, "failed token refund rolled back");
        require(executor.isGroupMember(GROUP_ID, MEMBER1_ID), "failed refund group membership rolled back");
        require(
            executor.joinedAmountByMemberId(address(token), 3, SECOND_ACTION_ID, MEMBER1_ID) == OWN_REFUND_AMOUNT,
            "failed refund joining balance rolled back"
        );
        _assertJoinedAction(SECOND_ACTION_ID);
        (uint256[] memory memberIds, uint256 memberCount) =
            _indexes().memberIdsByActionId(address(token), 3, SECOND_ACTION_ID, 0, 1, false);
        require(memberCount == 1 && memberIds[0] == MEMBER1_ID, "member page rolled back");
    }

    function testProviderQuotaRemovalRefundsBeforeBatchExitEvents() external {
        RefundObservationToken refundToken = _prepareBatchQuotaRefund();
        _atPhase(4);
        _refundView = RefundView.ProviderBatch;
        refundToken.configureRefund(true, 0, false);
        uint256[] memory memberIds = _quotaRemovalOrder();
        vm.recordLogs();

        vm.prank(PROVIDER);
        executor.removeProviderQuota(address(token), SECOND_ACTION_ID, GROUP_ID, PROVIDER_ID, memberIds);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();

        require(logs.length == 7, "per-member facts, refund and exits");
        _assertBatchWithdrawal(logs[0], MEMBER2_ID, SECOND_MEMBER_USED);
        _assertBatchQuotaRemoval(logs[1], MEMBER2_ID, SECOND_MEMBER_QUOTA);
        _assertBatchWithdrawal(logs[2], MEMBER1_ID, FIRST_MEMBER_USED);
        _assertBatchQuotaRemoval(logs[3], MEMBER1_ID, FIRST_MEMBER_QUOTA);
        _assertProviderRefundTransfer(logs[4], refundToken, FIRST_MEMBER_QUOTA + SECOND_MEMBER_QUOTA);
        _assertBatchExitEvent(logs[5], MEMBER2_ID);
        _assertBatchExitEvent(logs[6], MEMBER1_ID);
    }

    function testProviderQuotaRemovalEmitsExitOnlyForMembershipThatEnds() external {
        RefundObservationToken refundToken = _prepareBatchQuotaRefund();
        _joinWithOwnRefundToken(refundToken);
        uint256 unusedQuota = 7e18;
        _grantRefundQuota(refundToken, _ids(VERIFIER_ID), _ids(unusedQuota), unusedQuota);
        _atPhase(4);

        uint256[] memory memberIds = new uint256[](3);
        memberIds[0] = MEMBER1_ID;
        memberIds[1] = VERIFIER_ID;
        memberIds[2] = MEMBER2_ID;
        vm.recordLogs();
        vm.prank(PROVIDER);
        executor.removeProviderQuota(address(token), SECOND_ACTION_ID, GROUP_ID, PROVIDER_ID, memberIds);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();

        require(logs.length == 7, "two withdrawals, three removals, one refund and one exit");
        _assertBatchWithdrawal(logs[0], MEMBER1_ID, FIRST_MEMBER_USED);
        _assertBatchQuotaRemoval(logs[1], MEMBER1_ID, FIRST_MEMBER_QUOTA);
        _assertBatchQuotaRemoval(logs[2], VERIFIER_ID, unusedQuota);
        _assertBatchWithdrawal(logs[3], MEMBER2_ID, SECOND_MEMBER_USED);
        _assertBatchQuotaRemoval(logs[4], MEMBER2_ID, SECOND_MEMBER_QUOTA);
        _assertProviderRefundTransfer(logs[5], refundToken, FIRST_MEMBER_QUOTA + SECOND_MEMBER_QUOTA + unusedQuota);
        _assertBatchExitEvent(logs[6], MEMBER2_ID);

        require(executor.isGroupMember(GROUP_ID, MEMBER1_ID), "own balance keeps membership");
        require(!executor.isGroupMember(GROUP_ID, MEMBER2_ID), "fully withdrawn member exits");
        require(
            executor.joinedAmountByMemberId(address(token), 3, SECOND_ACTION_ID, MEMBER1_ID) == OWN_REFUND_AMOUNT,
            "member keeps own balance"
        );
        _assertJoinedAction(SECOND_ACTION_ID);
        (uint256[] memory ids, uint256 count) =
            _indexes().memberIdsByActionId(address(token), 3, SECOND_ACTION_ID, 0, 2, false);
        require(count == 1 && ids[0] == MEMBER1_ID, "only the member with participation remains indexed");
    }

    function testProviderQuotaRefundFailureRollsBackBatch() external {
        RefundObservationToken refundToken = _prepareBatchQuotaRefund();
        _atPhase(4);
        _refundView = RefundView.ProviderBatch;
        refundToken.configureRefund(true, 0, true);
        uint256[] memory memberIds = _quotaRemovalOrder();
        vm.recordLogs();

        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, address(refundToken)));
        executor.removeProviderQuota(address(token), SECOND_ACTION_ID, GROUP_ID, PROVIDER_ID, memberIds);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();

        // Foundry records attempted emits even in reverted calls.
        for (uint256 i = 0; i < logs.length; i++) {
            require(
                logs[i].emitter != address(executor)
                    || logs[i].topics[0] != IGroupActionJoinEvents.GroupActionExited.selector,
                "exit emitted before failed refund"
            );
        }
        refundToken.configureRefund(false, 0, false);
        _assertBatchQuotaUnchanged(refundToken);
    }

    function testProviderQuotaRemovalKeepsEmptyAndDuplicateBatchSemantics() external {
        RefundObservationToken refundToken = _prepareBatchQuotaRefund();
        _atPhase(4);
        vm.recordLogs();
        vm.prank(PROVIDER);
        executor.removeProviderQuota(address(token), SECOND_ACTION_ID, GROUP_ID, PROVIDER_ID, new uint256[](0));
        require(vm.getRecordedLogs().length == 0, "empty batch emits no events");
        _assertBatchQuotaUnchanged(refundToken);

        uint256[] memory memberIds = new uint256[](2);
        memberIds[0] = MEMBER1_ID;
        memberIds[1] = MEMBER1_ID;
        vm.prank(PROVIDER);
        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionJoinErrors.QuotaNotGranted.selector, GROUP_ID, PROVIDER_ID, MEMBER1_ID)
        );
        executor.removeProviderQuota(address(token), SECOND_ACTION_ID, GROUP_ID, PROVIDER_ID, memberIds);
        _assertBatchQuotaUnchanged(refundToken);
    }

    function testProviderQuotaEntrypointsAcceptCallerSizedBatchAndRefundOnce() external {
        RefundObservationToken refundToken = _prepareRefundAction();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        uint256[] memory memberIds = new uint256[](LARGE_BATCH_SIZE);
        uint256[] memory amounts = new uint256[](LARGE_BATCH_SIZE);
        uint256[] memory usedAmounts = new uint256[](LARGE_BATCH_SIZE);
        for (uint256 i = 0; i < LARGE_BATCH_SIZE; i++) {
            uint256 memberId = 100 + i;
            memberIds[i] = memberId;
            amounts[i] = LARGE_BATCH_QUOTA;
            memberNFT.setOwner(memberId, MEMBER1);
        }
        usedAmounts[0] = 1e18;
        usedAmounts[LARGE_BATCH_SIZE - 1] = 2e18;
        uint256 totalQuota = LARGE_BATCH_QUOTA * LARGE_BATCH_SIZE;
        _grantRefundQuota(refundToken, memberIds, amounts, totalQuota);

        for (uint256 i = 0; i < LARGE_BATCH_SIZE; i++) {
            if (usedAmounts[i] == 0) continue;
            vm.prank(MEMBER1);
            executor.join(
                address(token),
                SECOND_ACTION_ID,
                GROUP_ID,
                memberIds[i],
                usedAmounts[i],
                PROVIDER_ID,
                new string[](0)
            );
        }
        _atPhase(4);

        vm.recordLogs();
        vm.prank(PROVIDER);
        executor.removeProviderQuota(address(token), SECOND_ACTION_ID, GROUP_ID, PROVIDER_ID, memberIds);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();

        uint256 logIndex = 0;
        for (uint256 i = 0; i < LARGE_BATCH_SIZE; i++) {
            if (usedAmounts[i] != 0) {
                _assertBatchWithdrawal(logs[logIndex], memberIds[i], usedAmounts[i]);
                logIndex++;
            }
            _assertBatchQuotaRemoval(logs[logIndex], memberIds[i], LARGE_BATCH_QUOTA);
            logIndex++;
        }
        _assertProviderRefundTransfer(logs[logIndex], refundToken, totalQuota);
        logIndex++;
        _assertBatchExitEvent(logs[logIndex], memberIds[0]);
        logIndex++;
        _assertBatchExitEvent(logs[logIndex], memberIds[LARGE_BATCH_SIZE - 1]);
        logIndex++;

        require(logIndex == logs.length, "no extra logs");
        require(logs.length == LARGE_BATCH_SIZE + 5, "33 removals, two withdrawals, one refund and two exits");
        require(refundToken.balanceOf(PROVIDER) == totalQuota, "single aggregate provider refund");
        require(refundToken.balanceOf(address(executor)) == 0, "no escrow remains");
        (, , , uint256 quotaCount) =
            executor.providerQuotas(address(token), SECOND_ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 0, false);
        require(quotaCount == 0, "all 33 quota rows removed");
        (, uint256 actionCount) = _indexes().joinedActionIdsByMemberId(address(token), memberIds[0], 0, 0, false);
        require(actionCount == 0, "used member order starts with the first input");
        (, actionCount) =
            _indexes().joinedActionIdsByMemberId(address(token), memberIds[LARGE_BATCH_SIZE - 1], 0, 0, false);
        require(actionCount == 0, "last input member exited from its action");
    }

    function _assertBatchQuotaUnchanged(RefundObservationToken refundToken) private view {
        require(refundToken.balanceOf(PROVIDER) == 0, "no funds refunded");
        require(
            refundToken.balanceOf(address(executor)) == FIRST_MEMBER_QUOTA + SECOND_MEMBER_QUOTA,
            "funds remain escrowed"
        );
        require(executor.isGroupMember(GROUP_ID, MEMBER1_ID), "first membership rolled back");
        require(executor.isGroupMember(GROUP_ID, MEMBER2_ID), "second membership rolled back");
        require(
            executor.joinedAmountByMemberId(address(token), 3, SECOND_ACTION_ID, MEMBER1_ID) == FIRST_MEMBER_USED,
            "first balance rolled back"
        );
        require(
            executor.joinedAmountByMemberId(address(token), 3, SECOND_ACTION_ID, MEMBER2_ID) == SECOND_MEMBER_USED,
            "second balance rolled back"
        );
        _assertJoinedAction(SECOND_ACTION_ID, MEMBER1_ID);
        _assertJoinedAction(SECOND_ACTION_ID, MEMBER2_ID);
        (uint256[] memory ids, uint256 count) = _indexes().memberIdsByActionId(
            address(token), 3, SECOND_ACTION_ID, 0, 2, false
        );
        require(count == 2 && ids[0] == MEMBER1_ID && ids[1] == MEMBER2_ID, "member index rolled back");
        (, uint256 groupMemberCount) = executor.joinedMemberIdsByGroupId(GROUP_ID, 0, 0, false);
        require(groupMemberCount == 2, "group membership index rolled back");
        (uint256[] memory quotaMemberIds, uint256[] memory quotas, uint256[] memory usedAmounts, uint256 quotaCount) =
            executor.providerQuotas(address(token), SECOND_ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 2, false);
        require(
            quotaCount == 2 && quotaMemberIds[0] == MEMBER1_ID && quotaMemberIds[1] == MEMBER2_ID,
            "quota rows rolled back"
        );
        require(quotas[0] == FIRST_MEMBER_QUOTA && quotas[1] == SECOND_MEMBER_QUOTA, "quota grants rolled back");
        require(usedAmounts[0] == FIRST_MEMBER_USED && usedAmounts[1] == SECOND_MEMBER_USED, "quota usage rolled back");
    }

    function checkRefundView() external view override {
        if (_refundView == RefundView.Mixed) {
            _assertRefundParticipation(FIRST_MEMBER_USED + SECOND_PROVIDER_USED);
            _assertProviderQuotaUsage(PROVIDER_ID, FIRST_MEMBER_QUOTA, FIRST_MEMBER_USED);
            _assertProviderQuotaUsage(SECOND_PROVIDER_ID, SECOND_PROVIDER_QUOTA, SECOND_PROVIDER_USED);
        } else {
            _assertRefundParticipation(0);
            if (_refundView == RefundView.ProviderBatch) {
                _assertSecondMemberQuotaRevoked();
            }
        }
    }

    function testProviderOnlyMemberIsRemovedWhenUsedQuotaIsRevoked() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, PROVIDER_QUOTA);
        _grantQuota(PROVIDER_ID, MEMBER1_ID, PROVIDER_QUOTA);
        _assertNoParticipation(2);

        _join(MEMBER1_ID, 10e18, PROVIDER_ID);
        _assertJoinedAction(ACTION_ID);
        _assertRoundMember(2, MEMBER1_ID);

        _atPhase(4);
        joinToken.setTransferFeeBps(1000);
        vm.prank(PROVIDER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.InexactJoinTokenTransfer.selector, 150e18, 135e18));
        executor.removeProviderQuota(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, _ids(MEMBER1_ID));
        _assertJoinedAction(ACTION_ID);
        _assertRoundMember(3, MEMBER1_ID);

        joinToken.setTransferFeeBps(0);
        _quotaRemove(PROVIDER_ID, MEMBER1_ID);
        _assertNoParticipation(3);
        _assertRoundMember(2, MEMBER1_ID);
    }

    function testMembershipSurvivesTopUpsAndOwnWithdrawalWhileProviderBalanceRemains() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 15e18);
        _fundJoinTokenFor(PROVIDER, PROVIDER_QUOTA);
        _join(MEMBER1_ID, 10e18, 0);
        _grantQuota(PROVIDER_ID, MEMBER1_ID, PROVIDER_QUOTA);

        _join(MEMBER1_ID, 5e18, 0);
        _withdraw(MEMBER1_ID, 5e18);
        _assertJoinedAction(ACTION_ID);
        _assertRoundMember(2, MEMBER1_ID);

        _join(MEMBER1_ID, 2e18, PROVIDER_ID);
        _withdraw(MEMBER1_ID, 10e18);
        require(executor.joinedAmountByMemberId(address(token), 2, ACTION_ID, MEMBER1_ID) == 2e18, "only Provider funds remain");
        _assertJoinedAction(ACTION_ID);
        _assertRoundMember(2, MEMBER1_ID);

        _exit(MEMBER1_ID);
        _assertNoParticipation(2);
        _join(MEMBER1_ID, 3e18, 0);
        _assertJoinedAction(ACTION_ID);
        _assertRoundMember(2, MEMBER1_ID);
        _withdraw(MEMBER1_ID, 3e18);
        _assertNoParticipation(2);
    }

    function testHistoricalPagesSpanGroupsAndKeepPreviousRoundOnRejoin() external {
        _openJoinPhase();
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        _activateGroupOn(address(token), ACTION_ID, GROUP_B_ID);
        _fundJoinTokenFor(MEMBER1, 10e18);
        _fundJoinTokenFor(MEMBER2, 10e18);
        _join(MEMBER1_ID, 1e18, 0);
        _joinAt(GROUP_B_ID, MEMBER2_ID, 1e18, 0);

        (uint256[] memory ids, uint256 total) = _indexes().memberIdsByActionId(address(token), 2, ACTION_ID, 0, 1, true);
        require(total == 2 && ids.length == 1 && ids[0] == MEMBER2_ID, "member from second group");
        (ids, total) = _indexes().memberIdsByActionId(address(token), 2, ACTION_ID, 1, type(uint256).max, true);
        require(total == 2 && ids.length == 1 && ids[0] == MEMBER1_ID, "member from first group");
        (ids, total) = _indexes().memberIdsByActionId(address(token), 2, ACTION_ID, 0, 0, true);
        require(total == 2 && ids.length == 0, "member count only");
        (ids, total) = _indexes().memberIdsByActionId(address(token), 2, ACTION_ID, 2, 10, false);
        require(total == 2 && ids.length == 0, "member offset at end");
        (ids, total) = _indexes().memberIdsByActionId(address(token), 0, ACTION_ID, 0, 10, true);
        require(total == 0 && ids.length == 0, "round zero");
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, 3, 2));
        _indexes().memberIdsByActionId(address(token), 3, ACTION_ID, 0, 0, false);

        _atPhase(4);
        _deactivateGroup(GROUP_ID);
        _assertJoinedAction(ACTION_ID);
        _exit(MEMBER1_ID);
        _assertRoundMember(3, MEMBER2_ID);
        vote.setVotesNum(address(token), 3, 1000e18);
        vote.setVotesNumByProposalId(address(token), 3, ACTION_ID, 1000e18);
        _joinAt(GROUP_B_ID, MEMBER1_ID, 2e18, 0);
        _assertJoinedAction(ACTION_ID);

        (ids, total) = _indexes().memberIdsByActionId(address(token), 3, ACTION_ID, 0, 10, false);
        require(total == 2 && ids.length == 2 && ids[0] == MEMBER2_ID && ids[1] == MEMBER1_ID, "current round after rejoin");
        (ids, total) = _indexes().memberIdsByActionId(address(token), 2, ACTION_ID, 0, 10, false);
        require(total == 2 && ids.length == 2 && ids[0] == MEMBER1_ID && ids[1] == MEMBER2_ID, "prior round retains order");
    }

    function testCurrentActionPagesIncludeUnvotedHoldingsAndIsolateCommunities() external {
        _createAction(SECOND_ACTION_ID);
        vote.setVotesNumByProposalId(address(token), 2, SECOND_ACTION_ID, 1000e18);
        MockGroupActionToken otherToken = new MockGroupActionToken();
        _createActionOn(address(otherToken), ACTION_ID, _targetData());
        vote.setVotesNum(address(otherToken), 2, 1000e18);
        vote.setVotesNumByProposalId(address(otherToken), 2, ACTION_ID, 1000e18);

        _openJoinPhase();
        _activateGroupOn(address(token), SECOND_ACTION_ID, GROUP_ID);
        otherToken.mint(GROUP_OWNER, ACTIVATION_STAKE);
        vm.prank(GROUP_OWNER);
        otherToken.approve(address(executor), type(uint256).max);
        _activateGroupOn(address(otherToken), ACTION_ID, GROUP_ID);
        _fundJoinTokenFor(MEMBER1, 2e18);
        _fundJoinTokenFor(MEMBER2, 1e18);
        _join(MEMBER1_ID, 1e18, 0);
        _joinOn(address(token), SECOND_ACTION_ID, GROUP_ID, MEMBER1_ID, 1e18);
        _joinOn(address(otherToken), ACTION_ID, GROUP_ID, MEMBER2_ID, 1e18);

        _atPhase(4);
        require(executor.maxJoinAmount(address(token), ACTION_ID) == 0, "no votes in current join round");
        (uint256[] memory ids, uint256 total) =
            _indexes().joinedActionIdsByMemberId(address(token), MEMBER1_ID, 0, 1, false);
        require(total == 2 && ids.length == 1 && ids[0] == ACTION_ID, "forward action page");
        (ids, total) = _indexes().joinedActionIdsByMemberId(address(token), MEMBER1_ID, 0, 1, true);
        require(total == 2 && ids.length == 1 && ids[0] == SECOND_ACTION_ID, "reverse action page");
        (ids, total) = _indexes().joinedActionIdsByMemberId(address(token), MEMBER1_ID, 0, 0, false);
        require(total == 2 && ids.length == 0, "action count only");
        (ids, total) = _indexes().joinedActionIdsByMemberId(address(token), MEMBER1_ID, type(uint256).max, 1, true);
        require(total == 2 && ids.length == 0, "action offset out of bounds");
        (ids, total) = _indexes().joinedActionIdsByMemberId(address(otherToken), MEMBER1_ID, 0, 10, false);
        require(total == 0 && ids.length == 0, "member has no holdings in the other community");

        _exit(MEMBER1_ID);
        _assertJoinedAction(SECOND_ACTION_ID);
        (ids, total) = _indexes().memberIdsByActionId(address(otherToken), 3, ACTION_ID, 0, 10, false);
        require(total == 1 && ids.length == 1 && ids[0] == MEMBER2_ID, "same action ID belongs to the other community");
    }

    function _assertJoinedAction(uint256 actionId) internal view {
        _assertJoinedAction(actionId, MEMBER1_ID);
    }

    function _assertJoinedAction(
        uint256 actionId,
        uint256 memberId
    ) private view {
        (uint256[] memory actionIds, uint256 totalCount) =
            _indexes().joinedActionIdsByMemberId(address(token), memberId, 0, 5, false);
        require(totalCount == 1 && actionIds.length == 1 && actionIds[0] == actionId, "member's only action");
    }

    function _assertRoundMember(
        uint256 round,
        uint256 memberId
    ) internal view {
        (uint256[] memory memberIds, uint256 totalCount) =
            _indexes().memberIdsByActionId(address(token), round, ACTION_ID, 0, 5, false);
        require(totalCount == 1 && memberIds.length == 1 && memberIds[0] == memberId, "action's only member");
    }

    function _assertNoParticipation(uint256 round) internal view {
        (uint256[] memory actionIds, uint256 actionCount) =
            _indexes().joinedActionIdsByMemberId(address(token), MEMBER1_ID, 0, 5, false);
        (uint256[] memory memberIds, uint256 memberCount) =
            _indexes().memberIdsByActionId(address(token), round, ACTION_ID, 0, 5, false);
        require(actionCount == 0 && actionIds.length == 0, "empty current action page");
        require(memberCount == 0 && memberIds.length == 0, "empty round member page");
    }

    function _indexes() internal view returns (IActionParticipationIndexes) {
        return IActionParticipationIndexes(address(executor));
    }

    function _assertOwnRefundIsAtomic(bool explicitExit) internal {
        RefundObservationToken refundToken = _prepareOwnRefundCase();
        refundToken.configureRefund(true, 1e18, false);

        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionJoinErrors.InexactJoinTokenTransfer.selector, OWN_REFUND_AMOUNT, 9e18)
        );
        _refundOwnAmount(explicitExit);
        refundToken.configureRefund(false, 0, false);

        require(refundToken.balanceOf(MEMBER1) == 0, "token refund rolled back");
        require(executor.isGroupMember(GROUP_ID, MEMBER1_ID), "group membership rolled back");
        require(
            executor.joinedAmountByMemberId(address(token), 3, SECOND_ACTION_ID, MEMBER1_ID) == OWN_REFUND_AMOUNT,
            "joining balance rolled back"
        );
        _assertJoinedAction(SECOND_ACTION_ID);
        (uint256[] memory memberIds, uint256 memberCount) =
            _indexes().memberIdsByActionId(address(token), 3, SECOND_ACTION_ID, 0, 1, false);
        require(memberCount == 1 && memberIds[0] == MEMBER1_ID, "member page rolled back");

        refundToken.configureRefund(true, 0, false);
        _refundOwnAmount(explicitExit);
        require(refundToken.balanceOf(MEMBER1) == OWN_REFUND_AMOUNT, "exact token refund");
        (memberIds, memberCount) = _indexes().memberIdsByActionId(address(token), 2, SECOND_ACTION_ID, 0, 1, false);
        require(memberCount == 1 && memberIds[0] == MEMBER1_ID, "closed round kept its snapshot");
    }

    function _prepareOwnRefundCase() internal returns (RefundObservationToken refundToken) {
        refundToken = _prepareRefundAction();
        _joinWithOwnRefundToken(refundToken);
        _atPhase(4);
    }

    function _joinWithOwnRefundToken(RefundObservationToken refundToken) private {
        refundToken.mint(MEMBER1, OWN_REFUND_AMOUNT);
        vm.prank(MEMBER1);
        refundToken.approve(address(executor), OWN_REFUND_AMOUNT);
        _joinOn(address(token), SECOND_ACTION_ID, GROUP_ID, MEMBER1_ID, OWN_REFUND_AMOUNT);
    }

    function _prepareBatchQuotaRefund() internal returns (RefundObservationToken refundToken) {
        refundToken = _prepareRefundAction();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        uint256[] memory memberIds = new uint256[](2);
        memberIds[0] = MEMBER1_ID;
        memberIds[1] = MEMBER2_ID;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = FIRST_MEMBER_QUOTA;
        amounts[1] = SECOND_MEMBER_QUOTA;
        _grantRefundQuota(refundToken, memberIds, amounts, FIRST_MEMBER_QUOTA + SECOND_MEMBER_QUOTA);
        _joinOnProviderQuota(MEMBER1_ID, FIRST_MEMBER_USED);
        _joinOnProviderQuota(MEMBER2_ID, SECOND_MEMBER_USED);
    }

    function _grantRefundQuota(
        RefundObservationToken refundToken,
        uint256[] memory memberIds,
        uint256[] memory amounts,
        uint256 totalAmount
    ) private {
        refundToken.mint(PROVIDER, totalAmount);
        vm.prank(PROVIDER);
        refundToken.approve(address(executor), totalAmount);
        vm.prank(PROVIDER);
        executor.addProviderQuota(address(token), SECOND_ACTION_ID, GROUP_ID, PROVIDER_ID, memberIds, amounts);
    }

    function _prepareRefundAction() private returns (RefundObservationToken refundToken) {
        refundToken = new RefundObservationToken(this);
        _createActionWith(SECOND_ACTION_ID, _targetDataWith(address(refundToken), 0, PRECISION, 0, 0));
        vote.setVotesNumByProposalId(address(token), 2, SECOND_ACTION_ID, 1000e18);
        _openJoinPhase();
        _activateGroupOn(address(token), SECOND_ACTION_ID, GROUP_ID);
    }

    function _joinOnProviderQuota(
        uint256 memberId,
        uint256 amount
    ) private {
        _joinOnProviderQuota(PROVIDER_ID, memberId, amount);
    }

    function _joinOnProviderQuota(
        uint256 providerId,
        uint256 memberId,
        uint256 amount
    ) private {
        vm.prank(_memberAddress(memberId));
        executor.join(address(token), SECOND_ACTION_ID, GROUP_ID, memberId, amount, providerId, new string[](0));
    }

    function _quotaRemovalOrder() private pure returns (uint256[] memory memberIds) {
        memberIds = new uint256[](2);
        memberIds[0] = MEMBER2_ID;
        memberIds[1] = MEMBER1_ID;
    }

    function _assertRefundParticipation(uint256 providerAmount) private view {
        require(
            executor.joinedAmountByMemberId(address(token), 3, SECOND_ACTION_ID, MEMBER1_ID) == providerAmount,
            "refund participation balance"
        );
        JoinInfo memory info = executor.joinInfo(address(token), 3, SECOND_ACTION_ID, MEMBER1_ID);
        require(info.ownAmount == 0 && info.providerAmount == providerAmount, "refund participation sources");
        bool isJoined = providerAmount != 0;
        require(executor.isGroupMember(GROUP_ID, MEMBER1_ID) == isJoined, "refund group membership");
        require(info.groupId == (isJoined ? GROUP_ID : 0), "refund round group id");

        (uint256[] memory memberIds, uint256 memberCount) =
            _indexes().memberIdsByActionId(address(token), 3, SECOND_ACTION_ID, 0, 1, false);
        if (isJoined) {
            _assertJoinedAction(SECOND_ACTION_ID);
            require(memberCount == 1 && memberIds[0] == MEMBER1_ID, "refund round members");
        } else {
            (, uint256 actionCount) = _indexes().joinedActionIdsByMemberId(address(token), MEMBER1_ID, 0, 0, false);
            require(actionCount == 0 && memberCount == 0 && memberIds.length == 0, "empty refund participation indexes");
        }
    }

    function _assertProviderQuotaUsage(
        uint256 providerId,
        uint256 quotaAmount,
        uint256 usedAmount
    ) private view {
        (uint256[] memory memberIds, uint256[] memory quotaAmounts, uint256[] memory usedAmounts, uint256 count) =
            executor.providerQuotas(address(token), SECOND_ACTION_ID, GROUP_ID, providerId, 0, 1, false);
        require(count == 1 && memberIds[0] == MEMBER1_ID, "member keeps the quota grant");
        require(quotaAmounts[0] == quotaAmount && usedAmounts[0] == usedAmount, "member quota usage");
    }

    function _assertSecondMemberQuotaRevoked() private view {
        require(
            executor.joinedAmountByMemberId(address(token), 3, SECOND_ACTION_ID, MEMBER2_ID) == 0,
            "second balance cleared"
        );
        require(!executor.isGroupMember(GROUP_ID, MEMBER2_ID), "second membership cleared");
        require(executor.joinInfo(address(token), 3, SECOND_ACTION_ID, MEMBER2_ID).groupId == 0, "second round group cleared");
        (, uint256 actionCount) = _indexes().joinedActionIdsByMemberId(address(token), MEMBER2_ID, 0, 0, false);
        require(actionCount == 0, "second action index cleared");
        (, , , uint256 quotaCount) =
            executor.providerQuotas(address(token), SECOND_ACTION_ID, GROUP_ID, PROVIDER_ID, 0, 0, false);
        require(quotaCount == 0, "both quota rows cleared");
    }

    function _assertBatchWithdrawal(
        GroupActionExecutorVm.Log memory log,
        uint256 memberId,
        uint256 amount
    ) private view {
        _assertSecondActionEvent(log, IGroupActionJoinEvents.GroupActionWithdrawn.selector, memberId);
        require(keccak256(log.data) == keccak256(abi.encode(3, GROUP_ID, PROVIDER_ID, amount)), "withdrawal fields");
    }

    function _assertOwnWithdrawal(
        GroupActionExecutorVm.Log memory log,
        uint256 amount
    ) private view {
        _assertSecondActionEvent(log, IGroupActionJoinEvents.GroupActionWithdrawn.selector, MEMBER1_ID);
        require(keccak256(log.data) == keccak256(abi.encode(3, GROUP_ID, uint256(0), amount)), "own withdrawal fields");
    }

    function _assertProviderRestored(
        GroupActionExecutorVm.Log memory log,
        uint256 providerId,
        uint256 amount
    ) private view {
        _assertSecondActionEvent(log, IGroupActionJoinEvents.ProviderQuotaRestored.selector, GROUP_ID);
        require(
            keccak256(log.data) == keccak256(abi.encode(providerId, MEMBER1_ID, amount)),
            "provider restore fields"
        );
    }

    function _assertBatchQuotaRemoval(
        GroupActionExecutorVm.Log memory log,
        uint256 memberId,
        uint256 amount
    ) private view {
        _assertSecondActionEvent(log, IGroupActionJoinEvents.ProviderQuotaRemoved.selector, GROUP_ID);
        require(keccak256(log.data) == keccak256(abi.encode(PROVIDER_ID, memberId, amount, 0)), "quota removal fields");
    }

    function _assertBatchExitEvent(
        GroupActionExecutorVm.Log memory log,
        uint256 memberId
    ) private view {
        _assertSecondActionEvent(log, IGroupActionJoinEvents.GroupActionExited.selector, memberId);
        require(keccak256(log.data) == keccak256(abi.encode(3, GROUP_ID)), "exit fields");
    }

    function _assertSecondActionEvent(
        GroupActionExecutorVm.Log memory log,
        bytes32 signature,
        uint256 indexedId
    ) private view {
        require(log.emitter == address(executor), "executor event emitter");
        require(log.topics.length == 4 && log.topics[0] == signature, "executor event order");
        require(log.topics[1] == bytes32(uint256(uint160(address(token)))), "event community");
        require(log.topics[2] == bytes32(SECOND_ACTION_ID) && log.topics[3] == bytes32(indexedId), "indexed action and ID");
    }

    function _assertProviderRefundTransfer(
        GroupActionExecutorVm.Log memory log,
        RefundObservationToken refundToken,
        uint256 amount
    ) private view {
        _assertRefundTransfer(log, refundToken, PROVIDER, amount);
    }

    function _assertRefundTransfer(
        GroupActionExecutorVm.Log memory log,
        RefundObservationToken refundToken,
        address recipient,
        uint256 amount
    ) private view {
        require(log.emitter == address(refundToken), "refund token emitter");
        require(log.topics.length == 3 && log.topics[0] == IERC20.Transfer.selector, "refund transfer follows quota events");
        require(log.topics[1] == bytes32(uint256(uint160(address(executor)))), "refund sender");
        require(log.topics[2] == bytes32(uint256(uint160(recipient))), "refund recipient");
        require(abi.decode(log.data, (uint256)) == amount, "aggregate refund amount");
    }

    function _refundOwnAmount(bool explicitExit) internal {
        vm.prank(MEMBER1);
        if (explicitExit) {
            executor.exit(address(token), SECOND_ACTION_ID, MEMBER1_ID);
        } else {
            executor.withdraw(address(token), SECOND_ACTION_ID, MEMBER1_ID, OWN_REFUND_AMOUNT);
        }
    }
}
