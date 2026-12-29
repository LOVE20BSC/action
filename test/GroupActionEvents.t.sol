// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupJoinCallbacks} from "../src/GroupJoinCallbacks.sol";
import {IActionExecutorErrors, IActionExecutorEvents} from "../src/interfaces/IActionExecutor.sol";
import {IGroupActionExecutorEvents} from "../src/interfaces/IGroupActionExecutor.sol";
import {IGroupJoinErrors, IGroupJoinEvents} from "../src/interfaces/IGroupJoin.sol";
import {IGroupActionVerifyEvents} from "../src/interfaces/IGroupActionVerify.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {GroupActionExecutorTestBase, GroupActionExecutorVm} from "./GroupActionExecutorTestBase.sol";
import {IGroupMemberRelationEvents} from "../src/interfaces/IGroupMemberRelation.sol";
import {IGroupManagerEvents} from "../src/interfaces/IGroupManager.sol";

contract GroupActionEventsTest is
    GroupActionExecutorTestBase,
    IGroupJoinEvents,
    IGroupActionVerifyEvents,
    IGroupManagerEvents,
    IGroupActionExecutorEvents,
    IActionExecutorEvents,
    IGroupMemberRelationEvents
{
    uint256 internal constant ACTION_2 = 22;

    function testGroupActionCreatedEvent() external {
        _atPhase(CREATION_PHASE);
        vm.recordLogs();
        _createAction(ACTION_2);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();
        require(logs.length == 3, "two registrations and creation");
        for (uint256 i; i < logs.length; ++i) {
            require(logs[i].topics[1] == bytes32(uint256(uint160(address(token)))), "token topic");
            require(logs[i].topics[2] == bytes32(ACTION_2), "action topic");
        }
        require(logs[0].emitter == address(groupManager), "manager emitter");
        require(logs[0].topics[0] == GroupManagerRegistered.selector, "manager registration signature");
        require(logs[0].topics[3] == bytes32(uint256(uint160(address(executor)))), "manager executor");
        require(keccak256(logs[0].data) == keccak256(abi.encode(ACTIVATION_STAKE)), "registered stake");
        require(logs[1].emitter == address(groupJoin), "join emitter");
        require(logs[1].topics[0] == GroupJoinRegistered.selector, "join registration signature");
        require(logs[1].topics[3] == bytes32(uint256(uint160(address(executor)))), "join executor");
        uint8 flags = GroupJoinCallbacks.FIRST_MEMBER_JOIN | GroupJoinCallbacks.LAST_MEMBER_EXIT;
        require(
            keccak256(logs[1].data) == keccak256(abi.encode(address(joinToken), 1e18, flags, CREATION_PHASE)),
            "registration data"
        );
        require(logs[2].emitter == address(executor), "emitter is the executor");
        require(
            logs[2].topics[0]
                == keccak256("GroupActionCreated(address,uint256,address,uint256,uint256,uint256,uint256,uint256,uint256,string[],string[])"),
            "creation signature"
        );
        (
            address joinTokenAddress,
            uint256 activationStakeAmount,
            uint256 minJoinAmount,
            uint256 maxJoinAmountRatio,
            uint256 verifierStakeAmount,
            uint256 verifierPunishmentRatio,
            uint256 providerTraceDepth,
            string[] memory keys,
            string[] memory descriptions
        ) = abi.decode(logs[2].data, (address, uint256, uint256, uint256, uint256, uint256, uint256, string[], string[]));
        require(joinTokenAddress == address(joinToken), "join token");
        require(activationStakeAmount == ACTIVATION_STAKE, "activation stake");
        require(minJoinAmount == 1e18, "min join amount");
        require(maxJoinAmountRatio == PRECISION, "max join ratio");
        require(verifierStakeAmount == VERIFIER_STAKE, "verifier stake");
        require(verifierPunishmentRatio == 9e17, "verifier punishment ratio");
        require(providerTraceDepth == 2, "default provider trace depth");
        require(keys.length == 0 && descriptions.length == 0, "empty schema");
    }

    function testGroupActionCreatedCarriesTheVerificationSchema() external {
        string[] memory keys = _strings("twitter", "github");
        string[] memory descriptions = _strings("Twitter handle", "GitHub handle");
        bytes memory data = _targetDataWithSchema(keys, descriptions);

        submit.setProposalExecutor(address(token), ACTION_2, address(executor));
        vm.prank(address(submit));
        vm.expectEmit(true, true, true, true, address(executor));
        emit GroupActionCreated({
            tokenAddress: address(token),
            actionId: ACTION_2,
            joinTokenAddress: address(joinToken),
            activationStakeAmount: ACTIVATION_STAKE,
            minJoinAmount: 1e18,
            maxJoinAmountRatio: PRECISION,
            verifierStakeAmount: VERIFIER_STAKE,
            verifierPunishmentRatio: 9e17,
            providerTraceDepth: 2,
            verificationKeys: keys,
            verificationDescriptions: descriptions
        });
        executor.onProposalCreated(address(token), ACTION_2, data);
    }

    function testQuotaAndJoinEvents() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 150e18);

        uint256[] memory memberIds = new uint256[](2);
        memberIds[0] = MEMBER2_ID;
        memberIds[1] = MEMBER1_ID;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 60e18;
        amounts[1] = 40e18;

        vm.recordLogs();
        vm.prank(PROVIDER);
        groupJoin.addProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, memberIds, amounts);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();
        require(logs.length == 2, "one quota event per member");
        require(logs[0].emitter == address(groupJoin), "quota event emitted by GroupJoin");
        require(
            logs[0].topics[0]
                == keccak256("ProviderQuotaAdded(address,uint256,uint256,uint256,uint256,uint256)"),
            "quota event signature"
        );
        require(logs[0].topics[1] == bytes32(uint256(uint160(address(joinToken)))), "quota token topic");
        require(logs[0].topics[2] == bytes32(GROUP_ID), "quota group topic");
        require(logs[0].topics[3] == bytes32(MEMBER2_ID), "first member topic");
        (uint256 providerId, uint256 amount, uint256 quotaAmount) = abi.decode(logs[0].data, (uint256, uint256, uint256));
        require(providerId == PROVIDER_ID && amount == 60e18, "first grant decoded");
        require(quotaAmount == 60e18, "first grant total");
        (providerId, amount, quotaAmount) = abi.decode(logs[1].data, (uint256, uint256, uint256));
        require(logs[1].topics[3] == bytes32(MEMBER1_ID), "second member topic");
        require(providerId == PROVIDER_ID && amount == 40e18, "second grant decoded");
        require(quotaAmount == 40e18, "second grant total");

        vm.prank(PROVIDER);
        vm.expectEmit(true, true, true, true, address(groupJoin));
        emit ProviderQuotaAdded({
            quotaTokenAddress: address(joinToken),
            groupId: GROUP_ID,
            memberId: MEMBER2_ID,
            providerId: PROVIDER_ID,
            amount: 10e18,
            quotaAmount: 70e18
        });
        groupJoin.addProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(10e18));

        vm.expectEmit(true, true, true, true, address(groupJoin));
        emit GroupActionJoined({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            memberId: MEMBER2_ID,
            round: 2,
            groupId: GROUP_ID,
            providerId: PROVIDER_ID,
            amount: 60e18,
            verificationValues: _strings()
        });
        _join(MEMBER2_ID, 60e18, PROVIDER_ID);

        vm.expectEmit(true, true, true, true, address(groupJoin));
        emit ProviderQuotaRemoved({
            quotaTokenAddress: address(joinToken),
            groupId: GROUP_ID,
            memberId: MEMBER1_ID,
            providerId: PROVIDER_ID,
            amount: 40e18,
            quotaAmount: 0
        });
        _quotaRemove(PROVIDER_ID, MEMBER1_ID);
    }

    function testGroupActionJoinedCarriesVerificationValues() external {
        string[] memory keys = _strings("twitter", "github");
        string[] memory descriptions = _strings("Twitter handle", "GitHub handle");
        bytes memory data = _targetDataWithSchema(keys, descriptions);
        _deployFreshExecutor();
        vm.prank(address(submit));
        executor.onProposalCreated(address(token), ACTION_ID, data);
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);

        string[] memory values = _strings("alice", "alice-gh");
        vm.prank(MEMBER1);
        vm.expectEmit(true, true, true, true, address(groupJoin));
        emit GroupActionJoined({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            memberId: MEMBER1_ID,
            round: 2,
            groupId: GROUP_ID,
            providerId: 0,
            amount: 100e18,
            verificationValues: values
        });
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 100e18, 0, values);
    }

    /// 追加加入不提交验证值：事件里的空数组表示「本次无新值」，折叠不得清空既有值。
    function testGroupActionJoinedTopUpCarriesNoVerificationValues() external {
        string[] memory keys = _strings("twitter");
        string[] memory descriptions = _strings("Twitter handle");
        _deployFreshExecutor();
        vm.prank(address(submit));
        executor.onProposalCreated(address(token), ACTION_ID, _targetDataWithSchema(keys, descriptions));
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 200e18);

        vm.prank(MEMBER1);
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 100e18, 0, _strings("alice"));

        vm.prank(MEMBER1);
        vm.expectEmit(true, true, true, true, address(groupJoin));
        emit GroupActionJoined({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            memberId: MEMBER1_ID,
            round: 2,
            groupId: GROUP_ID,
            providerId: 0,
            amount: 100e18,
            verificationValues: _strings()
        });
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 100e18, 0, _strings());

        require(
            keccak256(bytes(_verificationValue(address(token), ACTION_ID, MEMBER1_ID, "twitter")))
                == keccak256(bytes("alice")),
            "stored value survives the top-up"
        );
    }

    function testVerificationRequiredOnFirstJoinAndReentryAndUpdatedSeparately() external {
        _deployFreshExecutor();
        _createActionWith(ACTION_ID, _targetDataWithSchema(_strings("proof"), _strings("Link")));
        _openJoinPhase();
        _fundJoinTokenFor(GROUP_OWNER, 4e18);
        _grantQuota(GROUP_ID, MEMBER1_ID, 4e18);
        _fundJoinTokenFor(MEMBER1, 2e18);

        bytes memory notJoined = abi.encodeWithSelector(IGroupJoinErrors.NotJoined.selector, address(token), ACTION_ID, MEMBER1_ID);
        vm.expectRevert(notJoined);
        _updateProof("early");
        bytes memory missing = abi.encodeWithSelector(IGroupJoinErrors.VerificationInfoLengthMismatch.selector, 1, 0);
        vm.expectRevert(missing);
        _join(MEMBER1_ID, 2e18, GROUP_ID);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.VerificationValueEmpty.selector, 0));
        vm.prank(MEMBER1);
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 2e18, GROUP_ID, _strings(""));
        require(!groupJoin.isJoined(address(token), ACTION_ID, MEMBER1_ID), "missing proof");
        require(groupJoin.providerQuota(address(joinToken), GROUP_ID, GROUP_ID, MEMBER1_ID).usedAmount == 0, "unused");

        vm.prank(MEMBER1);
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 2e18, GROUP_ID, _strings("first"));
        _join(MEMBER1_ID, 2e18, 0);
        _withdraw(MEMBER1_ID, 2e18);
        _assertProof(2, "first");
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, MEMBER1_ID));
        vm.prank(MEMBER2);
        groupJoin.updateVerificationInfo(address(token), ACTION_ID, MEMBER1_ID, _strings("other"));
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.VerificationValueEmpty.selector, 0));
        _updateProof("");
        _updateProof("second");
        vm.expectEmit(true, true, true, true, address(groupJoin));
        emit GroupActionVerificationInfoUpdated({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            memberId: MEMBER1_ID,
            round: 2,
            verificationValues: _strings("last")
        });
        _updateProof("last");
        _assertProof(2, "last");
        require(groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID).providerAmount == 2e18, "still funded");

        _atPhase(4);
        _deactivateGroup(GROUP_ID);
        _updateProof("updated");
        _assertProof(2, "last");
        _assertProof(3, "updated");
        _exit(MEMBER1_ID);
        vm.expectRevert(notJoined);
        _updateProof("late");
        _atPhase(5);
        _activateGroup();
        vote.setVotesNum(address(token), 4, 1000e18);
        vote.setVotesNumByProposalId(address(token), 4, ACTION_ID, 1000e18);
        vm.expectRevert(missing);
        _join(MEMBER1_ID, 1e18, 0);
        vm.prank(MEMBER1);
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 1e18, 0, _strings("again"));
        _assertProof(3, "updated");
        _assertProof(4, "again");
    }

    function _updateProof(string memory value) private {
        vm.prank(MEMBER1);
        groupJoin.updateVerificationInfo(address(token), ACTION_ID, MEMBER1_ID, _strings(value));
    }

    function _assertProof(uint256 round, string memory expected) private view {
        (, string[] memory values) = groupJoin.verificationInfosByRound(address(token), round, ACTION_ID, MEMBER1_ID);
        require(values.length == 1 && keccak256(bytes(values[0])) == keccak256(bytes(expected)), "proof at round");
    }

    function testGroupActionJoinedEmitsFromGroupJoin() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);
        vm.recordLogs();
        _join(MEMBER1_ID, 100e18, 0);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();
        require(logs.length == 2, "relation and join events");
        require(logs[0].emitter == address(groupMemberRelation), "parent event is emitted by the registry");
        require(
            logs[0].topics[0]
                == keccak256("ParentSet(uint256,uint256,uint256,uint256)"),
            "parent event signature"
        );
        require(logs[0].topics.length == 4, "three indexed relation fields");
        require(logs[0].topics[1] == bytes32(GROUP_ID), "relation group");
        require(logs[0].topics[2] == bytes32(MEMBER1_ID), "relation member");
        require(logs[0].topics[3] == bytes32(GROUP_ID), "relation parent");
        require(logs[0].data.length == 32 && abi.decode(logs[0].data, (uint256)) == phase.currentPhase(), "phase");
        require(logs[1].emitter == address(groupJoin), "join event is emitted by GroupJoin");
        require(logs[1].topics.length == 4, "three indexed fields");
        require(
            logs[1].topics[0]
                == keccak256("GroupActionJoined(address,uint256,uint256,uint256,uint256,uint256,uint256,string[])"),
            "join signature"
        );
        require(logs[1].topics[1] == bytes32(uint256(uint160(address(token)))), "token topic");
        require(logs[1].topics[2] == bytes32(ACTION_ID), "action topic");
        require(logs[1].topics[3] == bytes32(MEMBER1_ID), "member topic");
    }

    function testExitEmitsPerSourceWithdrawnThenExited() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER2, 20e18);
        _fundJoinTokenFor(PROVIDER, 150e18);
        _join(MEMBER2_ID, 20e18, 0);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 150e18);
        _join(MEMBER2_ID, 150e18, PROVIDER_ID);

        vm.recordLogs();
        _exit(MEMBER2_ID);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();
        require(logs.length == 3, "own leg, provider restore, exited");
        require(
            logs[0].topics[0]
                == keccak256("GroupActionWithdrawn(address,uint256,uint256,uint256,uint256,uint256,uint256)"),
            "withdrawn signature"
        );
        (uint256 round, uint256 groupId, uint256 providerId, uint256 amount) =
            abi.decode(logs[0].data, (uint256, uint256, uint256, uint256));
        require(round == 2 && amount == 20e18 && providerId == 0 && groupId == GROUP_ID, "own leg fields");
        require(
            logs[1].topics[0]
                == keccak256("ProviderQuotaRestored(address,uint256,uint256,uint256,uint256)"),
            "provider restore signature"
        );
        (uint256 restoredProviderId, uint256 restoredAmount) = abi.decode(logs[1].data, (uint256, uint256));
        require(restoredProviderId == PROVIDER_ID && logs[1].topics[3] == bytes32(MEMBER2_ID), "provider restore parties");
        require(restoredAmount == 150e18, "provider restore amount");
        require(logs[1].topics[1] == bytes32(uint256(uint160(address(joinToken)))), "provider restore token topic");
        require(logs[1].topics[2] == bytes32(GROUP_ID), "provider restore group topic");
        require(
            logs[2].topics[0] == keccak256("GroupActionExited(address,uint256,uint256,uint256,uint256)"),
            "exited signature"
        );
        (round, groupId) = abi.decode(logs[2].data, (uint256, uint256));
        require(round == 2 && groupId == GROUP_ID, "exited fields");
    }

    function testWithdrawAndProviderQuotaWithdrawEvents() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(MEMBER1, 100e18);
        _fundJoinTokenFor(PROVIDER, 150e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 150e18);

        vm.expectEmit(true, true, true, true, address(groupJoin));
        emit GroupActionJoined({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            memberId: MEMBER1_ID,
            round: 2,
            groupId: GROUP_ID,
            providerId: 0,
            amount: 100e18,
            verificationValues: _strings()
        });
        _join(MEMBER1_ID, 100e18, 0);
        _join(MEMBER2_ID, 100e18, PROVIDER_ID);

        vm.recordLogs();
        _withdraw(MEMBER1_ID, 40e18);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();
        require(logs.length == 1, "partial withdraw has one amount event");
        _assertWithdrawal(logs[0], MEMBER1_ID, 0, 40e18);

        vm.expectEmit(true, true, true, true, address(groupJoin));
        emit ProviderQuotaRemoved({
            quotaTokenAddress: address(joinToken),
            groupId: GROUP_ID,
            memberId: MEMBER2_ID,
            providerId: PROVIDER_ID,
            amount: 50e18,
            quotaAmount: 100e18
        });
        vm.prank(PROVIDER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(50e18));
    }

    function testProviderQuotaRemoveWithdrawsTheUsedPart() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 100e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 100e18);
        _join(MEMBER2_ID, 60e18, PROVIDER_ID);

        vm.expectEmit(true, true, true, true, address(groupJoin));
        emit GroupActionWithdrawn({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            memberId: MEMBER2_ID,
            round: 2,
            groupId: GROUP_ID,
            providerId: PROVIDER_ID,
            amount: 60e18
        });
        vm.expectEmit(true, true, true, true, address(groupJoin));
        emit ProviderQuotaRemoved({
            quotaTokenAddress: address(joinToken),
            groupId: GROUP_ID,
            memberId: MEMBER2_ID,
            providerId: PROVIDER_ID,
            amount: 100e18,
            quotaAmount: 0
        });
        vm.expectEmit(true, true, true, true, address(groupJoin));
        emit GroupActionExited({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            memberId: MEMBER2_ID,
            round: 2,
            groupId: GROUP_ID
        });
        _quotaRemove(PROVIDER_ID, MEMBER2_ID);
    }

    /// E4：`GroupActionWithdrawn` → `GroupActionExited`，终态标记最后发。
    function testExitOrdersWithdrawnThenExited() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);
        _join(MEMBER1_ID, 100e18, 0);

        vm.recordLogs();
        _exit(MEMBER1_ID);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();

        require(logs.length == 2, "withdrawn, exited");
        _assertJoinEvent(logs[0], GroupActionWithdrawn.selector, MEMBER1_ID);
        _assertJoinEvent(logs[1], GroupActionExited.selector, MEMBER1_ID);
        require(
            logs[0].topics[0]
                == keccak256("GroupActionWithdrawn(address,uint256,uint256,uint256,uint256,uint256,uint256)"),
            "withdrawn first"
        );
        require(
            logs[1].topics[0] == keccak256("GroupActionExited(address,uint256,uint256,uint256,uint256)"),
            "exited last"
        );
        (uint256 round, uint256 groupId) = abi.decode(logs[1].data, (uint256, uint256));
        require(round == 2 && groupId == GROUP_ID, "exited payload");
    }

    /// `GroupDeactivated` 是可逆状态迁移，不是终态：停用后可再次激活并重置 deactivatedPhase。
    function testGroupDeactivatedIsReversible() external {
        _joinVerifierCandidate();
        _castVerifierVotes();
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE * 5);
        _activateGroup();

        _atPhase(4);
        vm.recordLogs();
        _deactivateGroup(GROUP_ID);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();
        require(
            logs[0].topics[0] == keccak256("GroupDeactivated(address,uint256,uint256,uint256,uint256)"),
            "deactivated"
        );
        (uint256 deactivatedPhase, uint256 deactivatedStake) = abi.decode(logs[0].data, (uint256, uint256));
        require(deactivatedPhase == 4 && deactivatedStake == ACTIVATION_STAKE, "deactivation phase payload");
        (bool active, uint256 activatedPhase, uint256 recordedDeactivatedPhase, address inactiveExecutor) =
            groupManager.groupActivation(address(token), ACTION_ID, GROUP_ID);
        require(!active && recordedDeactivatedPhase == 4, "inactive with deactivated phase");
        require(activatedPhase == 3 && inactiveExecutor == address(executor), "original activation retained");

        _atPhase(5);
        vm.recordLogs();
        _activateGroup();
        logs = vm.getRecordedLogs();
        require(logs[0].emitter == address(groupManager), "manager emits activation event");
        (bool activeAfter, uint256 reactivatedPhase, uint256 deactivatedPhaseAfter, address activeExecutor) =
            groupManager.groupActivation(address(token), ACTION_ID, GROUP_ID);
        require(activeExecutor == address(executor), "active executor recorded");
        require(activeAfter, "active again");
        require(reactivatedPhase == 5, "reactivation phase");
        require(deactivatedPhaseAfter == 0, "reactivation resets the deactivation phase");
    }

    function _assertWithdrawal(
        GroupActionExecutorVm.Log memory log,
        uint256 memberId,
        uint256 providerId,
        uint256 amount
    ) private view {
        _assertJoinEvent(log, GroupActionWithdrawn.selector, memberId);
        require(
            keccak256(log.data) == keccak256(abi.encode(2, GROUP_ID, providerId, amount)),
            "withdrawal payload"
        );
    }

    function _assertJoinEvent(
        GroupActionExecutorVm.Log memory log,
        bytes32 signature,
        uint256 indexedId
    ) private view {
        require(log.emitter == address(groupJoin), "group join emitter");
        require(log.topics.length == 4 && log.topics[0] == signature, "event signature");
        require(log.topics[1] == bytes32(uint256(uint160(address(token)))), "community topic");
        require(log.topics[2] == bytes32(ACTION_ID), "action topic");
        require(log.topics[3] == bytes32(indexedId), "indexed member or group");
    }

    function testGroupLifecycleEvents() external {
        _joinVerifierCandidate();
        _castVerifierVotes();
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE * 5);

        vm.expectEmit(true, true, true, true, address(groupManager));
        emit IGroupManagerEvents.GroupActivated({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            phase: 3,
            groupId: GROUP_ID,
            stakeAmount: ACTIVATION_STAKE,
            description: "group"
        });
        _activateGroup();

        _atPhase(4);
        string memory updated = "v2";
        vm.expectEmit(true, true, true, true, address(groupManager));
        emit IGroupManagerEvents.GroupDescriptionChanged({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            phase: 4,
            groupId: GROUP_ID,
            description: "v2",
            prevDescription: "group"
        });
        vm.prank(GROUP_OWNER);
        groupManager.setGroupDescription(address(token), ACTION_ID, GROUP_ID, updated);

        vm.expectEmit(true, true, true, true, address(groupManager));
        emit IGroupManagerEvents.GroupDeactivated({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            phase: 4,
            groupId: GROUP_ID,
            stakeAmount: ACTIVATION_STAKE
        });
        _deactivateGroup(GROUP_ID);
    }

    function testVerificationEvents() external {
        vm.expectEmit(true, true, true, true, address(executor));
        emit VerifierStakeDeposited({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            verifierId: VERIFIER_ID,
            round: 2,
            amount: VERIFIER_STAKE
        });
        vm.expectEmit(true, true, true, true, address(executor));
        emit VerifierCandidateJoined({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            verifierId: VERIFIER_ID,
            round: 2,
            description: "verifier"
        });
        _joinVerifierCandidate();

        _castVerifierVotes();
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE * 5);
        _activateGroup();
        _fundJoinTokenFor(MEMBER1, 100e18);
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, PROVIDER_QUOTA);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, PROVIDER_QUOTA);
        _join(MEMBER1_ID, 100e18, 0);
        _join(MEMBER2_ID, PROVIDER_QUOTA, PROVIDER_ID);

        _atPhase(4);
        uint256[] memory scores = _scores(100, 60);
        uint256 expectedTotal = 100e18 * 100 + PROVIDER_QUOTA * 60;
        vm.expectEmit(true, true, true, true, address(executor));
        emit OriginScoresSubmitted({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            groupId: GROUP_ID,
            round: 2,
            verifierId: VERIFIER_ID,
            startIndex: 0,
            totalActionFinalScore: expectedTotal,
            verifiedGroupCount: 1,
            roundVerified: true,
            groupVerified: true,
            submittedMemberCount: scores.length
        });
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 0, scores, 2);

        require(executor.totalActionFinalScore(address(token), 2, ACTION_ID) == expectedTotal, "ledger total");
        require(executor.isRoundVerified(address(token), 2, ACTION_ID), "round verified");
    }

    function testVerifierVoteRecordedEmitsFromTheExecutor() external {
        _joinVerifierCandidate();
        vm.recordLogs();
        _castVotesFrom(MEMBER2_ID, VERIFIER_ID, 100e18);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 topic =
            keccak256("VerifierVoteRecorded(address,uint256,uint256,uint256,uint256,uint256,uint256)");
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(executor) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != topic) continue;
            require(logs[i].topics.length == 4, "three indexed fields");
            found = true;
        }
        require(found, "missing VerifierVoteRecorded from executor");
    }

    function testVerifierVoteRecordedSeparatesRounds() external {
        _joinVerifierCandidate();
        _castVotesFor(VERIFIER_ID, 100e18);
        _atPhase(4);

        vm.expectEmit(true, true, true, true, address(executor));
        emit VerifierVoteRecorded({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            voterId: MEMBER2_ID,
            round: 4,
            verifierId: VERIFIER_ID,
            voteAmountAdded: 60e18,
            voteAmountTotal: 60e18
        });
        _castVotesFromAt(MEMBER2_ID, VERIFIER_ID, 60e18, 4);
    }

    function testVerifierVoteRecordedEvent() external {
        _joinVerifierCandidate();

        // Distinct integers for every uint256 field so a swapped argument cannot pass: voter 4,
        // round 2, verifier 6, votes 100e18 / 60e18.
        vm.expectEmit(true, true, true, true, address(executor));
        emit VerifierVoteRecorded({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            voterId: PROVIDER_ID,
            round: CREATION_PHASE,
            verifierId: VERIFIER_ID,
            voteAmountAdded: 100e18,
            voteAmountTotal: 100e18
        });
        _castVotesFrom(PROVIDER_ID, VERIFIER_ID, 100e18);

        vm.expectEmit(true, true, true, true, address(executor));
        emit VerifierVoteRecorded({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            voterId: PROVIDER_ID,
            round: CREATION_PHASE,
            verifierId: VERIFIER_ID,
            voteAmountAdded: 60e18,
            voteAmountTotal: 160e18
        });
        _castVotesFrom(PROVIDER_ID, VERIFIER_ID, 60e18);

        (uint256[] memory voterIds, uint256[] memory votes, ) =
            executor.voterIdsByVerifierId(address(token), CREATION_PHASE, ACTION_ID, VERIFIER_ID, 0, 10, false);
        require(voterIds.length == 1 && voterIds[0] == PROVIDER_ID, "the event names the voter the roster holds");
        require(votes[0] == 160e18, "the roster agrees with the emitted cumulative total");
    }

    function testVerifierExitAndWithdrawalEventsCarryTheirRounds() external {
        _joinVerifierCandidate();
        _atPhase(3);
        vm.expectEmit(true, true, true, true, address(executor));
        emit VerifierCandidateExited({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            verifierId: VERIFIER_ID,
            round: 3
        });
        vm.prank(VERIFIER);
        executor.exitVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID);

        _atPhase(4);
        vm.expectEmit(true, true, true, true, address(executor));
        emit VerifierStakeWithdrawn({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            verifierId: VERIFIER_ID,
            round: 4,
            stakeStartRound: 2,
            refundedAmount: VERIFIER_STAKE,
            burnedAmount: 0,
            failedRounds: new uint256[](0)
        });
        vm.prank(VERIFIER);
        executor.withdrawVerifierStake(address(token), ACTION_ID, VERIFIER_ID);
    }

    function testVerifierWithdrawalEventIncludesBurnAndFailedRounds() external {
        _prepareRound();
        _atPhase(5);
        vm.prank(VERIFIER);
        executor.exitVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID);

        uint256[] memory failedRounds = new uint256[](1);
        failedRounds[0] = 2;
        vm.expectEmit(true, true, true, true, address(executor));
        emit VerifierStakeWithdrawn({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            verifierId: VERIFIER_ID,
            round: 5,
            stakeStartRound: 2,
            refundedAmount: 28e18,
            burnedAmount: 12e18,
            failedRounds: failedRounds
        });
        vm.prank(VERIFIER);
        executor.withdrawVerifierStake(address(token), ACTION_ID, VERIFIER_ID);
    }

    function testVerifierCandidateResumeEmitsWithFreshStakeDeposit() external {
        _joinVerifierCandidate();
        _fundVerifierStakeFor(MEMBER1);
        vm.prank(MEMBER1);
        executor.joinVerifierCandidate(address(token), ACTION_ID, MEMBER1_ID, "another candidate");
        _castVotesFor(VERIFIER_ID, 1);
        _castVotesFor(MEMBER1_ID, 2);
        vm.prank(VERIFIER);
        executor.exitVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID);
        vm.prank(VERIFIER);
        executor.withdrawVerifierStake(address(token), ACTION_ID, VERIFIER_ID);

        vm.expectEmit(true, true, true, true, address(executor));
        emit VerifierStakeDeposited({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            verifierId: VERIFIER_ID,
            round: CREATION_PHASE,
            amount: VERIFIER_STAKE
        });
        vm.expectEmit(true, true, true, true, address(executor));
        emit VerifierCandidateResumed({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            verifierId: VERIFIER_ID,
            round: CREATION_PHASE
        });
        vm.prank(VERIFIER);
        executor.resumeVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID);
    }

    function testVerifierDescriptionUpdateCarriesItsEffectiveRound() external {
        _joinVerifierCandidate();
        vm.expectEmit(true, true, true, true, address(executor));
        emit VerifierCandidateDescriptionUpdated({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            verifierId: VERIFIER_ID,
            effectiveRound: 3,
            description: "updated"
        });
        vm.prank(VERIFIER);
        executor.updateVerifierCandidateNextRound(address(token), ACTION_ID, VERIFIER_ID, "updated");

        vm.recordLogs();
        vm.prank(VERIFIER);
        executor.updateVerifierCandidateNextRound(address(token), ACTION_ID, VERIFIER_ID, "updated");
        require(vm.getRecordedLogs().length == 0, "a repeated edit emits no event");
    }

    function testVerifierStakeEventsFireOncePerPayment() external {
        vm.recordLogs();
        _joinVerifierCandidate();
        vm.prank(VERIFIER);
        executor.updateVerifierCandidateNextRound(address(token), ACTION_ID, VERIFIER_ID, "updated");
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();

        uint256 deposits;
        uint256 registrations;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].topics[0] == keccak256("VerifierStakeDeposited(address,uint256,uint256,uint256,uint256)")) {
                deposits++;
                (uint256 round, uint256 amount) = abi.decode(logs[i].data, (uint256, uint256));
                require(round == CREATION_PHASE && amount == VERIFIER_STAKE, "deposit payload");
                require(logs[i].topics[3] == bytes32(VERIFIER_ID), "deposit member topic");
            }
            if (logs[i].topics[0] == keccak256("VerifierCandidateJoined(address,uint256,uint256,uint256,string)")) {
                registrations++;
            }
        }
        require(deposits == 1 && registrations == 1, "editing preserves the single registration and deposit");
    }

    function testMemberRewardMintedEvent() external {
        _prepareRound();
        _atPhase(4);
        _submitScores(_scores(100, 60), 2);

        _atPhase(5);
        _fundExecutor(PROPOSAL_REWARD);
        _setProposalReward(address(token), 2, ACTION_ID, PROPOSAL_REWARD);
        mint.setMintReturnAmount(PROPOSAL_REWARD);

        uint256 expected1 = Math.mulDiv(PROPOSAL_REWARD, 100e18 * 100, 100e18 * 100 + PROVIDER_QUOTA * 60);
        vm.expectEmit(true, true, true, true, address(executor));
        emit MemberRewardMinted({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            memberId: MEMBER1_ID,
            round: 2,
            mintAmount: expected1,
            burnAmount: 0
        });
        _settle(2, MEMBER1_ID);
    }

    function _scores(uint256 a, uint256 b) internal pure returns (uint256[] memory out) {
        out = new uint256[](2);
        out[0] = a;
        out[1] = b;
    }

    function _strings() internal pure returns (string[] memory out) {
        out = new string[](0);
    }

    function _strings(string memory a) internal pure returns (string[] memory out) {
        out = new string[](1);
        out[0] = a;
    }

    function _strings(string memory a, string memory b) internal pure returns (string[] memory out) {
        out = new string[](2);
        out[0] = a;
        out[1] = b;
    }

    /// 边界成功值：16 个 verification key/value 恰好等于上限时接受。
    function testGroupActionCreatedAcceptsSixteenVerificationKeys() external {
        string[] memory keys = new string[](16);
        string[] memory descriptions = new string[](16);
        for (uint256 i; i < 16; ++i) {
            keys[i] = _letter(i);
            descriptions[i] = "d";
        }
        bytes memory data = _targetDataWithSchema(keys, descriptions);
        submit.setProposalExecutor(address(token), ACTION_2, address(executor));

        vm.prank(address(submit));
        vm.expectEmit(true, true, true, true, address(executor));
        emit GroupActionCreated({
            tokenAddress: address(token),
            actionId: ACTION_2,
            joinTokenAddress: address(joinToken),
            activationStakeAmount: ACTIVATION_STAKE,
            minJoinAmount: 1e18,
            maxJoinAmountRatio: PRECISION,
            verifierStakeAmount: VERIFIER_STAKE,
            verifierPunishmentRatio: 9e17,
            providerTraceDepth: 2,
            verificationKeys: keys,
            verificationDescriptions: descriptions
        });
        executor.onProposalCreated(address(token), ACTION_2, data);
    }

    /// 累计值：`OriginScoresSubmitted.totalActionFinalScore` 必须等于按日志顺序折叠的加权分；
    /// 两个布尔必须各自取自本群游标与整轮游标——首批 false/false、末批 true/true。
    function testOriginScoresSubmittedTotalFinalScoreMatchesFold() external {
        _prepareRound();
        _atPhase(4);

        vm.recordLogs();
        uint256[] memory firstBatch = new uint256[](1);
        firstBatch[0] = 10;
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 0, firstBatch, 2);

        uint256[] memory secondBatch = new uint256[](1);
        secondBatch[0] = 20;
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 1, secondBatch, 2);

        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 topic = keccak256(
            "OriginScoresSubmitted(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256,bool,bool,uint256)"
        );
        uint256 seen;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics.length == 0 || logs[i].topics[0] != topic) continue;
            (,,
                uint256 startIndex,
                uint256 totalActionFinalScore,
                uint256 verifiedGroupCount,
                bool roundVerified,
                bool groupVerified,
                uint256 submittedMemberCount
            ) = abi.decode(logs[i].data, (uint256, uint256, uint256, uint256, uint256, bool, bool, uint256));
            if (seen == 0) {
                require(startIndex == 0, "first batch start index");
                require(totalActionFinalScore == 100e18 * 10, "first batch total");
                require(verifiedGroupCount == 0 && !roundVerified && !groupVerified, "first batch still open");
                require(submittedMemberCount == 1, "first batch member count");
            } else {
                require(startIndex == 1, "second batch start index");
                require(totalActionFinalScore == 100e18 * 10 + PROVIDER_QUOTA * 20, "totalActionFinalScore equals fold");
                require(verifiedGroupCount == 1, "second batch counts the group");
                require(roundVerified && groupVerified, "second batch closes group and round");
                require(submittedMemberCount == 1, "second batch member count");
            }
            seen++;
        }
        require(seen == 2, "missing OriginScoresSubmitted");
    }

    function _letter(uint256 index) private pure returns (string memory) {
        bytes memory out = new bytes(2);
        out[0] = bytes1(uint8(97 + index));
        out[1] = "x";
        return string(out);
    }

    /// 边界成功值：16 个 verification value 恰好等于上限时接受。
    function testGroupActionJoinedAcceptsSixteenVerificationValues() external {
        string[] memory keys = new string[](16);
        string[] memory descriptions = new string[](16);
        string[] memory values = new string[](16);
        for (uint256 i; i < 16; ++i) {
            keys[i] = _letter(i);
            descriptions[i] = "d";
            values[i] = _letter(i);
        }

        _deployFreshExecutor();
        vm.prank(address(submit));
        executor.onProposalCreated(address(token), ACTION_ID, _targetDataWithSchema(keys, descriptions));
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);

        vm.prank(MEMBER1);
        vm.expectEmit(true, true, true, true, address(groupJoin));
        emit GroupActionJoined({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            memberId: MEMBER1_ID,
            round: 2,
            groupId: GROUP_ID,
            providerId: 0,
            amount: 100e18,
            verificationValues: values
        });
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 100e18, 0, values);
    }

    /// 边界：17 个 verification value 超过上限时回滚。
    function testGroupActionJoinedRejectsSeventeenVerificationValues() external {
        string[] memory keys = new string[](16);
        string[] memory descriptions = new string[](16);
        for (uint256 i; i < 16; ++i) {
            keys[i] = _letter(i);
            descriptions[i] = "d";
        }

        _deployFreshExecutor();
        vm.prank(address(submit));
        executor.onProposalCreated(address(token), ACTION_ID, _targetDataWithSchema(keys, descriptions));
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);

        string[] memory values = new string[](17);
        for (uint256 i; i < 17; ++i) {
            values[i] = "v";
        }
        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.TooManyVerificationValues.selector, 17, 16));
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 100e18, 0, values);
    }

    /// 边界成功值：1024 字节 description 恰好等于上限时接受，并写入激活所在的 phase。
    function testGroupActivatedAcceptsMaxDescription() external {
        _joinVerifierCandidate();
        _castVerifierVotes();
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);

        string memory description = _repeat("D", 1024);
        _activateGroupWith(GROUP_ID, description);

        require(bytes(groupManager.groupDescription(address(token), ACTION_ID, GROUP_ID)).length == 1024, "max description stored");
        require(keccak256(bytes(groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_ID, 3)))
            == keccak256(bytes(description)), "description history uses the activation phase");
    }

    function _repeat(bytes1 char, uint256 count) private pure returns (string memory result) {
        bytes memory out = new bytes(count);
        for (uint256 i; i < count; ++i) {
            out[i] = char;
        }
        result = string(out);
    }
}
