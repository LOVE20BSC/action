// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IActionExecutorEvents} from "../src/interfaces/IActionExecutor.sol";
import {IGroupActionExecutorEvents} from "../src/interfaces/IGroupActionExecutor.sol";
import {IGroupActionJoinErrors, IGroupActionJoinEvents} from "../src/interfaces/IGroupActionJoin.sol";
import {IGroupActionManagerEvents} from "../src/interfaces/IGroupActionManager.sol";
import {IGroupActionVerifyEvents} from "../src/interfaces/IGroupActionVerify.sol";
import {GroupConfig} from "../src/interfaces/IGroupActionManager.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {GroupActionExecutorTestBase, GroupActionExecutorVm} from "./GroupActionExecutorTestBase.sol";
import {IGroupMemberRelationEvents} from "../src/interfaces/IGroupMemberRelation.sol";
import {IGroupManagerEvents} from "../src/interfaces/IGroupManager.sol";
import {IGroupActionManagerEvents} from "../src/interfaces/IGroupActionManager.sol";

contract GroupActionEventsTest is
    GroupActionExecutorTestBase,
    IGroupActionJoinEvents,
    IGroupActionVerifyEvents,
    IGroupActionManagerEvents,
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
        require(logs.length == 1, "one creation event");
        require(logs[0].emitter == address(executor), "emitter is the executor");
        require(
            logs[0].topics[0]
                == keccak256("GroupActionCreated(address,uint256,address,uint256,uint256,uint256,uint256,uint256,uint256,string[],string[])"),
            "creation signature"
        );
        require(logs[0].topics[1] == bytes32(uint256(uint160(address(token)))), "token topic");
        require(logs[0].topics[2] == bytes32(ACTION_2), "action topic");
        (
            address joinTokenAddress,
            uint256 activationStakeAmount,
            uint256 maxJoinAmountRatio,
            uint256 activationMinGovRatio,
            uint256 verifierStakeAmount,
            uint256 verifierPunishmentRatio,
            uint256 providerTraceDepth,
            string[] memory keys,
            string[] memory descriptions
        ) = abi.decode(logs[0].data, (address, uint256, uint256, uint256, uint256, uint256, uint256, string[], string[]));
        require(joinTokenAddress == address(joinToken), "join token");
        require(activationStakeAmount == ACTIVATION_STAKE, "activation stake");
        require(maxJoinAmountRatio == PRECISION, "max join ratio");
        require(activationMinGovRatio == 0, "activation min gov ratio");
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
            maxJoinAmountRatio: PRECISION,
            activationMinGovRatio: 0,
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
        executor.addProviderQuota(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, memberIds, amounts);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();
        require(logs.length == 2, "one quota event per member");
        require(logs[0].emitter == address(executor), "quota event emitted by the executor");
        require(
            logs[0].topics[0]
                == keccak256("ProviderQuotaAdded(address,uint256,uint256,uint256,uint256,uint256,uint256)"),
            "quota event signature"
        );
        require(logs[0].topics[3] == bytes32(GROUP_ID), "quota group topic");
        (uint256 providerId, uint256 memberId, uint256 amount, uint256 quotaTotal) =
            abi.decode(logs[0].data, (uint256, uint256, uint256, uint256));
        require(providerId == PROVIDER_ID && memberId == MEMBER2_ID && amount == 60e18, "first grant decoded");
        require(quotaTotal == 60e18, "first grant total");
        (, memberId, amount, quotaTotal) = abi.decode(logs[1].data, (uint256, uint256, uint256, uint256));
        require(memberId == MEMBER1_ID && amount == 40e18, "second grant decoded");
        require(quotaTotal == 40e18, "second grant total");

        vm.prank(PROVIDER);
        vm.expectEmit(true, true, true, true, address(executor));
        emit ProviderQuotaAdded({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            groupId: GROUP_ID,
            providerId: PROVIDER_ID,
            memberId: MEMBER2_ID,
            amount: 10e18,
            quotaTotal: 70e18
        });
        executor.addProviderQuota(address(token), ACTION_ID, GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(10e18));

        vm.expectEmit(true, true, true, true, address(executor));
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

        vm.expectEmit(true, true, true, true, address(executor));
        emit ProviderQuotaRemoved({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            groupId: GROUP_ID,
            providerId: PROVIDER_ID,
            memberId: MEMBER1_ID,
            amount: 40e18,
            quotaTotal: 0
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
        vm.expectEmit(true, true, true, true, address(executor));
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
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 100e18, 0, values);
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
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 100e18, 0, _strings("alice"));

        vm.prank(MEMBER1);
        vm.expectEmit(true, true, true, true, address(executor));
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
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 100e18, 0, _strings());

        require(
            keccak256(bytes(_verificationValue(address(token), ACTION_ID, MEMBER1_ID, "twitter")))
                == keccak256(bytes("alice")),
            "stored value survives the top-up"
        );
    }

    function testGroupActionJoinedEmitsFromTheExecutor() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);
        vm.recordLogs();
        _join(MEMBER1_ID, 100e18, 0);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();
        require(logs.length == 2, "relation and join events");
        require(logs[0].emitter == address(groupMemberRelation), "parent event is emitted by the registry");
        require(
            logs[0].topics[0]
                == keccak256("ParentSet(uint256,uint256,uint256,uint256,address)"),
            "parent event signature"
        );
        require(logs[1].emitter == address(executor), "join event is emitted by the executor");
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
                == keccak256("ProviderQuotaRestored(address,uint256,uint256,uint256,uint256,uint256)"),
            "provider restore signature"
        );
        (uint256 restoredProviderId, uint256 restoredMemberId, uint256 restoredAmount) =
            abi.decode(logs[1].data, (uint256, uint256, uint256));
        require(restoredProviderId == PROVIDER_ID && restoredMemberId == MEMBER2_ID, "provider restore parties");
        require(restoredAmount == 150e18, "provider restore amount");
        require(logs[1].topics[3] == bytes32(GROUP_ID), "provider restore group topic");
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

        vm.expectEmit(true, true, true, true, address(executor));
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

        vm.expectEmit(true, true, true, true, address(executor));
        emit ProviderQuotaRemoved({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            groupId: GROUP_ID,
            providerId: PROVIDER_ID,
            memberId: MEMBER2_ID,
            amount: 50e18,
            quotaTotal: 100e18
        });
        vm.prank(PROVIDER);
        executor.withdrawProviderQuota(address(token), ACTION_ID, GROUP_ID, MEMBER2_ID, PROVIDER_ID, 50e18);
    }

    function testProviderQuotaRemoveWithdrawsTheUsedPart() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 100e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 100e18);
        _join(MEMBER2_ID, 60e18, PROVIDER_ID);

        vm.expectEmit(true, true, true, true, address(executor));
        emit GroupActionWithdrawn({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            memberId: MEMBER2_ID,
            round: 2,
            groupId: GROUP_ID,
            providerId: PROVIDER_ID,
            amount: 60e18
        });
        vm.expectEmit(true, true, true, true, address(executor));
        emit ProviderQuotaRemoved({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            groupId: GROUP_ID,
            providerId: PROVIDER_ID,
            memberId: MEMBER2_ID,
            amount: 100e18,
            quotaTotal: 0
        });
        vm.expectEmit(true, true, true, true, address(executor));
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
        _assertExecutorEvent(logs[0], GroupActionWithdrawn.selector, MEMBER1_ID);
        _assertExecutorEvent(logs[1], GroupActionExited.selector, MEMBER1_ID);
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

    /// `GroupDeactivated` 是可逆状态迁移，不是终态：停用后可再次激活并重置 deactivatedRound。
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
        (bool active, uint256 activatedRound, uint256 deactivatedRound, address inactiveExecutor) =
            groupManager.groupActivation(address(token), ACTION_ID, GROUP_ID);
        require(!active && deactivatedRound == 4, "inactive with deactivated round");
        require(activatedRound == 3 && inactiveExecutor == address(executor), "original activation retained");

        _atPhase(5);
        vm.recordLogs();
        _activateGroup();
        logs = vm.getRecordedLogs();
        require(
            logs[0].emitter == address(executor),
            "executor emits decoded business event"
        );
        require(
            logs[0].topics[0]
                == keccak256("GroupActivated(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,string)"),
            "executor event signature"
        );
        require(
            logs[1].emitter == address(groupManager),
            "manager emits opaque activation data"
        );
        require(
            logs[1].topics[0]
                == keccak256("GroupActivated(address,uint256,uint256,uint256,uint256,bytes)"),
            "manager records activation data"
        );
        (bool activeAfter, uint256 reactivatedRound, uint256 deactivatedRoundAfter, address activeExecutor) =
            groupManager.groupActivation(address(token), ACTION_ID, GROUP_ID);
        require(activeExecutor == address(executor), "active executor recorded");
        require(activeAfter, "active again");
        require(reactivatedRound == 5, "reactivation round");
        require(deactivatedRoundAfter == 0, "reactivation resets the deactivation round");
    }

    function _assertWithdrawal(
        GroupActionExecutorVm.Log memory log,
        uint256 memberId,
        uint256 providerId,
        uint256 amount
    ) private view {
        _assertExecutorEvent(log, GroupActionWithdrawn.selector, memberId);
        require(
            keccak256(log.data) == keccak256(abi.encode(2, GROUP_ID, providerId, amount)),
            "withdrawal payload"
        );
    }

    function _assertExecutorEvent(
        GroupActionExecutorVm.Log memory log,
        bytes32 signature,
        uint256 indexedId
    ) private view {
        require(log.emitter == address(executor), "executor emitter");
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

        vm.expectEmit(true, true, true, true, address(executor));
        emit IGroupActionManagerEvents.GroupActivated({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            round: 3,
            groupId: GROUP_ID,
            stakeAmount: ACTIVATION_STAKE,
            maxCapacity: 0,
            minJoinAmount: 1e18,
            maxJoinAmount: 0,
            maxAccounts: 0,
            description: "group"
        });
        vm.expectEmit(true, true, true, true, address(groupManager));
        emit IGroupManagerEvents.GroupActivated({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            round: 3,
            groupId: GROUP_ID,
            stakeAmount: ACTIVATION_STAKE,
            data: abi.encode(_defaultConfig())
        });
        _activateGroup();

        _atPhase(4);
        GroupConfig memory updated = GroupConfig({
            description: "v2",
            maxCapacity: 500e18,
            minJoinAmount: 2e18,
            maxJoinAmount: 20e18,
            maxAccounts: 3
        });
        vm.expectEmit(true, true, true, true, address(executor));
        emit GroupConfigChanged({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            round: 4,
            groupId: GROUP_ID,
            maxCapacity: 500e18,
            minJoinAmount: 2e18,
            maxJoinAmount: 20e18,
            maxAccounts: 3,
            description: "v2",
            prevMaxCapacity: 0,
            prevMinJoinAmount: 1e18,
            prevMaxJoinAmount: 0,
            prevMaxAccounts: 0,
            prevDescription: "group"
        });
        vm.prank(GROUP_OWNER);
        executor.setGroupConfig(address(token), ACTION_ID, GROUP_ID, updated);

        vm.expectEmit(true, true, true, true, address(groupManager));
        emit IGroupManagerEvents.GroupDeactivated({
            tokenAddress: address(token),
            actionId: ACTION_ID,
            round: 4,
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
            scores: scores
        });
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 0, scores);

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
        _submitScores(_scores(100, 60));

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

        vm.prank(address(submit));
        vm.expectEmit(true, true, true, true, address(executor));
        emit GroupActionCreated({
            tokenAddress: address(token),
            actionId: ACTION_2,
            joinTokenAddress: address(joinToken),
            activationStakeAmount: ACTIVATION_STAKE,
            maxJoinAmountRatio: PRECISION,
            activationMinGovRatio: 0,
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
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 0, firstBatch);

        uint256[] memory secondBatch = new uint256[](1);
        secondBatch[0] = 20;
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 1, secondBatch);

        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 topic = keccak256(
            "OriginScoresSubmitted(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256,bool,bool,uint256[])"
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
                uint256[] memory scores
            ) = abi.decode(logs[i].data, (uint256, uint256, uint256, uint256, uint256, bool, bool, uint256[]));
            if (seen == 0) {
                require(startIndex == 0, "first batch start index");
                require(totalActionFinalScore == 100e18 * 10, "first batch total");
                require(verifiedGroupCount == 0 && !roundVerified && !groupVerified, "first batch still open");
                require(scores.length == 1 && scores[0] == 10, "first batch scores");
            } else {
                require(startIndex == 1, "second batch start index");
                require(totalActionFinalScore == 100e18 * 10 + PROVIDER_QUOTA * 20, "totalActionFinalScore equals fold");
                require(verifiedGroupCount == 1, "second batch counts the group");
                require(roundVerified && groupVerified, "second batch closes group and round");
                require(scores.length == 1 && scores[0] == 20, "second batch scores");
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
        vm.expectEmit(true, true, true, true, address(executor));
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
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 100e18, 0, values);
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
        vm.expectRevert(abi.encodeWithSelector(IGroupActionJoinErrors.TooManyVerificationValues.selector, 17, 16));
        executor.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 100e18, 0, values);
    }

    /// 边界成功值：1024 字节 description 恰好等于上限时接受，并写入激活所在的 phase。
    function testGroupActivatedAcceptsMaxDescription() external {
        _joinVerifierCandidate();
        _castVerifierVotes();
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);

        GroupConfig memory config = _defaultConfig();
        config.description = _repeat("D", 1024);
        _activateGroupWith(GROUP_ID, config);

        GroupConfig memory stored = executor.groupConfig(address(token), ACTION_ID, GROUP_ID);
        require(bytes(stored.description).length == 1024, "max description stored");
        require(keccak256(bytes(executor.descriptionByRound(address(token), 3, ACTION_ID, GROUP_ID)))
            == keccak256(bytes(config.description)), "description history uses the activation phase");
    }

    function _repeat(bytes1 char, uint256 count) private pure returns (string memory result) {
        bytes memory out = new bytes(count);
        for (uint256 i; i < count; ++i) {
            out[i] = char;
        }
        result = string(out);
    }
}
