// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {MAX_PROVIDER_LAYERS} from "../src/ProviderIncentives.sol";
import {GroupActionCreationParams, IGroupActionExecutorErrors} from "../src/interfaces/IGroupActionExecutor.sol";
import {IGroupActionManagerErrors} from "../src/interfaces/IGroupActionManager.sol";
import {IGroupManagerErrors} from "../src/interfaces/IGroupManager.sol";
import {GroupConfig} from "../src/interfaces/IGroupActionManager.sol";
import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";
import {ISubmitErrors} from "@core/interfaces/ISubmit.sol";

contract GroupActionManagerTest is GroupActionExecutorTestBase {
    uint256 internal constant ACTION_2 = 22;
    uint256 internal constant GROUP_8 = 8;
    uint256 internal constant GROUP_99 = 99;

    function testActivateGroupAccountingAndSnapshots() external {
        _openJoinPhase();

        require(groupManager.isGroupActive(address(token), ACTION_ID, GROUP_ID), "active");
        require(groupManager.activationStakeByActionId(address(token), ACTION_ID) == ACTIVATION_STAKE, "staked");
        require(groupManager.totalActivationStake(address(token)) == ACTIVATION_STAKE, "total staked");
        require(groupManager.totalActivationStakeByRound(address(token), 2) == ACTIVATION_STAKE, "round snapshot");
        require(groupManager.activationStakeByGroupId(address(token), GROUP_ID) == ACTIVATION_STAKE, "owner staked");

        memberNFT.setOwner(GROUP_8, GROUP_OWNER);
        _activateGroupWith(GROUP_8, _defaultConfig());
        require(groupManager.totalActivationStake(address(token)) == ACTIVATION_STAKE * 2, "both groups staked");

        (uint256[] memory groupIds, uint256 total) = groupManager.activeGroupIds(address(token), ACTION_ID, 0, 10, false);
        require(total == 2 && groupIds.length == 2, "two active groups");
        (groupIds, total) = groupManager.activeGroupIds(address(token), ACTION_ID, 1, 1, false);
        require(total == 2 && groupIds.length == 1 && groupIds[0] == GROUP_8, "active ids pagination");

        (address[] memory tokenAddresses, uint256 tokenTotal) =
            groupManager.tokenAddressesByGroupId(GROUP_ID, 0, 10, false);
        require(tokenTotal == 1 && tokenAddresses[0] == address(token), "token by group");
        (uint256[] memory actionIds, uint256 actionTotal) =
            groupManager.actionIdsByGroupId(address(token), GROUP_ID, 0, 10, false);
        require(actionTotal == 1 && actionIds[0] == ACTION_ID, "action by group");
        (actionIds, actionTotal) = groupManager.actionIdsWithActiveGroups(address(token), 0, 10, false);
        require(actionTotal == 1 && actionIds[0] == ACTION_ID, "action ids");

        require(
            keccak256(bytes(executor.descriptionByRound(address(token), 3, ACTION_ID, GROUP_ID)))
                == keccak256(bytes("group")),
            "description by round"
        );
        require(
            bytes(executor.descriptionByRound(address(token), 1, ACTION_ID, GROUP_ID)).length == 0,
            "no earlier description"
        );
    }

    function testVerifierStakeStaysOutOfActivationLedgers() external {
        _joinVerifierCandidate();
        require(executor.requiredVerifierStake(address(token), ACTION_ID) == VERIFIER_STAKE, "stake configured");

        _castVerifierVotes();
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE * 5);
        _activateGroup();

        require(groupManager.activationStakeByActionId(address(token), ACTION_ID) == ACTIVATION_STAKE, "action ledger holds the activation stake only");
        require(groupManager.totalActivationStake(address(token)) == ACTIVATION_STAKE, "token total holds the activation stake only");
        require(groupManager.activationStakeByGroupId(address(token), GROUP_ID) == ACTIVATION_STAKE, "group owner stake");
        require(groupManager.activationStakeByGroupId(address(token), VERIFIER_ID) == 0, "verifier stake excluded");
        require(groupManager.hasActiveGroups(address(token), VERIFIER_ID) == false, "verifier stake grants no group");
        require(
            token.balanceOf(address(groupManager)) == ACTIVATION_STAKE, "activation stake held by the manager"
        );
    }

    function testHasActiveGroupsChecksMembershipAsGroup() external {
        _openJoinPhase();

        require(groupManager.hasActiveGroups(address(token), GROUP_ID), "owner counts without personal participation");

        _fundJoinTokenFor(MEMBER1, 1e18);
        _join(MEMBER1_ID, 1e18, 0);
        require(!groupManager.hasActiveGroups(address(token), MEMBER1_ID), "participant is not an active group");

        _atPhase(4);
        _deactivateGroup(GROUP_ID);
        require(!groupManager.hasActiveGroups(address(token), GROUP_ID), "deactivation clears the qualification");
    }

    function testActivateGroupReverts() external {
        _openJoinPhase();

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.NotGroupOwner.selector, GROUP_ID));
        groupManager.activateGroup(address(token), ACTION_ID, GROUP_ID, abi.encode(_defaultConfig()));

        vm.prank(GROUP_OWNER);
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.GroupNotExist.selector, uint256(999)));
        groupManager.activateGroup(address(token), ACTION_ID, 999, abi.encode(_defaultConfig()));

        memberNFT.setOwner(GROUP_8, GROUP_OWNER);
        vm.prank(GROUP_OWNER);
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.GroupAlreadyActivated.selector, GROUP_ID));
        groupManager.activateGroup(address(token), ACTION_ID, GROUP_ID, abi.encode(_defaultConfig()));

        GroupConfig memory zeroOnActive = GroupConfig({
            description: "x",
            maxCapacity: 0,
            minJoinAmount: 0,
            maxJoinAmount: 0,
            maxAccounts: 0
        });
        vm.prank(GROUP_OWNER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionManagerErrors.ZeroMinJoinAmount.selector));
        groupManager.activateGroup(address(token), ACTION_ID, GROUP_8, abi.encode(zeroOnActive));

        GroupConfig memory zeroMin = GroupConfig({
            description: "x",
            maxCapacity: 0,
            minJoinAmount: 0,
            maxJoinAmount: 0,
            maxAccounts: 0
        });
        vm.prank(GROUP_OWNER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionManagerErrors.ZeroMinJoinAmount.selector));
        groupManager.activateGroup(address(token), ACTION_ID, GROUP_8, abi.encode(zeroMin));

        GroupConfig memory inverted = GroupConfig({
            description: "x",
            maxCapacity: 0,
            minJoinAmount: 10e18,
            maxJoinAmount: 5e18,
            maxAccounts: 0
        });
        vm.prank(GROUP_OWNER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionManagerErrors.InvalidMaxJoinAmount.selector, 10e18, 5e18));
        groupManager.activateGroup(address(token), ACTION_ID, GROUP_8, abi.encode(inverted));

        bytes memory longDescription = new bytes(1025);
        for (uint256 i = 0; i < longDescription.length; i++) {
            longDescription[i] = 0x61;
        }
        GroupConfig memory tooLong = GroupConfig({
            description: string(longDescription),
            maxCapacity: 0,
            minJoinAmount: 1e18,
            maxJoinAmount: 0,
            maxAccounts: 0
        });
        vm.prank(GROUP_OWNER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.DescriptionTooLong.selector, 1025, 1024));
        groupManager.activateGroup(address(token), ACTION_ID, GROUP_8, abi.encode(tooLong));
    }

    function testActivationNeedsOnlyTheActionToExist() external {
        _atPhase(1);
        _createActionWith(ACTION_2, _targetDataWith(address(joinToken), ACTIVATION_STAKE, PRECISION, 0, VERIFIER_STAKE));
        memberNFT.setOwner(GROUP_8, GROUP_OWNER);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);

        vm.prank(GROUP_OWNER);
        groupManager.activateGroup(address(token), ACTION_2, GROUP_8, abi.encode(_defaultConfig()));

        (bool active, uint256 activatedRound,, address executorAddress) =
            groupManager.groupActivation(address(token), ACTION_2, GROUP_8);
        require(active && activatedRound == 1, "activated in the creation round");
        require(executorAddress == address(executor), "activation records its executor");
        require(groupManager.activationStakeByGroupId(address(token), GROUP_8) == ACTIVATION_STAKE, "stake taken");
    }

    function testActivationMinGovRatioGate() external {
        _createActionWith(ACTION_2, _targetDataWith(address(joinToken), 0, PRECISION, 1e17, VERIFIER_STAKE));
        _atPhase(3);
        memberNFT.setOwner(GROUP_8, GROUP_OWNER);

        stake.setTotalGovPower(address(token), 0);
        vm.prank(GROUP_OWNER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionManagerErrors.ZeroTotalGovPower.selector, address(token)));
        groupManager.activateGroup(address(token), ACTION_2, GROUP_8, abi.encode(_defaultConfig()));

        stake.setTotalGovPower(address(token), 1000e18);
        stake.setGovPower(address(token), GROUP_8, 50e18);
        vm.prank(GROUP_OWNER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionManagerErrors.InsufficientActivationMinGovRatio.selector, GROUP_8, 1e17, 5e16));
        groupManager.activateGroup(address(token), ACTION_2, GROUP_8, abi.encode(_defaultConfig()));

        stake.setGovPower(address(token), GROUP_8, 100e18);
        vm.prank(GROUP_OWNER);
        groupManager.activateGroup(address(token), ACTION_2, GROUP_8, abi.encode(_defaultConfig()));
        require(groupManager.isGroupActive(address(token), ACTION_2, GROUP_8), "activated at the ratio boundary");
        require(groupManager.activationStakeByActionId(address(token), ACTION_2) == 0, "no activation stake configured");
    }

    function testDeactivateRestoresStakeAndSnapshots() external {
        _openJoinPhase();
        _fundJoinTokenFor(GROUP_OWNER, 1e18);
        _join(GROUP_OWNER_ID, 1e18, 0);
        require(groupManager.hasActiveGroups(address(token), GROUP_OWNER_ID), "active before");

        _atPhase(4);
        uint256 before = token.balanceOf(GROUP_OWNER);
        _deactivateGroup(GROUP_ID);
        require(token.balanceOf(GROUP_OWNER) - before == ACTIVATION_STAKE, "stake returned");
        require(!groupManager.isGroupActive(address(token), ACTION_ID, GROUP_ID), "inactive");
        require(groupManager.activationStakeByActionId(address(token), ACTION_ID) == 0, "staked cleared");
        require(groupManager.totalActivationStake(address(token)) == 0, "total cleared");
        require(groupManager.totalActivationStakeByRound(address(token), 1) == 0, "before activation");
        require(groupManager.totalActivationStakeByRound(address(token), 2) == ACTIVATION_STAKE, "join round keeps activation stake");
        require(groupManager.activationStakeByGroupIdByRound(address(token), 2, GROUP_ID) == ACTIVATION_STAKE, "member history retained");
        require(groupManager.totalActivationStakeByRound(address(token), 3) == 0, "next join round clears stake");
        require(groupManager.activationStakeByGroupId(address(token), GROUP_ID) == 0, "owner cleared");

        (uint256[] memory groupIds, uint256 total) = groupManager.activeGroupIds(address(token), ACTION_ID, 0, 10, false);
        require(total == 0 && groupIds.length == 0, "no active groups");
        (, uint256 tokenTotal) = groupManager.tokenAddressesByGroupId(GROUP_ID, 0, 10, false);
        require(tokenTotal == 0, "token link removed");
        (, uint256 actionTotal) = groupManager.actionIdsByGroupId(address(token), GROUP_ID, 0, 10, false);
        require(actionTotal == 0, "action link removed");
        (, actionTotal) = groupManager.actionIdsWithActiveGroups(address(token), 0, 10, false);
        require(actionTotal == 0, "action ids removed");
        require(!groupManager.hasActiveGroups(address(token), GROUP_OWNER_ID), "active after false");
    }

    function testDeactivateReverts() external {
        _openJoinPhase();

        vm.prank(GROUP_OWNER);
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.DeactivationLockedInActivatedRound.selector, GROUP_ID, 3));
        groupManager.deactivateGroup(address(token), ACTION_ID, GROUP_ID);

        memberNFT.setOwner(GROUP_99, GROUP_OWNER);
        _atPhase(4);
        vm.prank(GROUP_OWNER);
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.GroupNotActive.selector, GROUP_99));
        groupManager.deactivateGroup(address(token), ACTION_ID, GROUP_99);

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.NotGroupOwner.selector, GROUP_ID));
        groupManager.deactivateGroup(address(token), ACTION_ID, GROUP_ID);
    }

    function testUpdateGroupConfigAndReverts() external {
        _openJoinPhase();
        _atPhase(4);

        GroupConfig memory updated = GroupConfig({
            description: "v2",
            maxCapacity: 500e18,
            minJoinAmount: 2e18,
            maxJoinAmount: 20e18,
            maxAccounts: 3
        });
        vm.prank(GROUP_OWNER);
        executor.setGroupConfig(address(token), ACTION_ID, GROUP_ID, updated);

        GroupConfig memory config = executor.groupConfig(address(token), ACTION_ID, GROUP_ID);
        (bool active, uint256 activatedRound, uint256 deactivatedRound,) =
            groupManager.groupActivation(address(token), ACTION_ID, GROUP_ID);
        require(active && activatedRound == 3 && deactivatedRound == 0, "group info flags");
        require(keccak256(bytes(config.description)) == keccak256(bytes("v2")), "description updated");
        require(
            config.maxCapacity == 500e18 && config.minJoinAmount == 2e18 && config.maxJoinAmount == 20e18
                && config.maxAccounts == 3,
            "config updated"
        );
        require(
            keccak256(bytes(executor.descriptionByRound(address(token), 4, ACTION_ID, GROUP_ID)))
                == keccak256(bytes("v2")),
            "description history at update round"
        );
        require(
            keccak256(bytes(executor.descriptionByRound(address(token), 3, ACTION_ID, GROUP_ID)))
                == keccak256(bytes("group")),
            "history keeps activation round"
        );

        memberNFT.setOwner(GROUP_99, GROUP_OWNER);
        GroupConfig memory zeroMin = GroupConfig({
            description: "x",
            maxCapacity: 0,
            minJoinAmount: 0,
            maxJoinAmount: 0,
            maxAccounts: 0
        });
        vm.prank(GROUP_OWNER);
        vm.expectRevert(abi.encodeWithSelector(IGroupActionManagerErrors.ZeroMinJoinAmount.selector));
        executor.setGroupConfig(address(token), ACTION_ID, GROUP_99, zeroMin);

        vm.prank(GROUP_OWNER);
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.GroupNotActive.selector, GROUP_99));
        executor.setGroupConfig(address(token), ACTION_ID, GROUP_99, updated);

        vm.prank(MEMBER1);
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.NotGroupOwner.selector, GROUP_ID));
        executor.setGroupConfig(address(token), ACTION_ID, GROUP_ID, updated);
    }

    function testMaxJoinAmountDerivation() external {
        _openJoinPhase();
        require(executor.maxJoinAmount(address(token), ACTION_ID) == 0, "zero supply caps at zero");

        joinToken.mint(MEMBER1, 400e18);
        require(executor.maxJoinAmount(address(token), ACTION_ID) == 400e18, "full vote rate");

        vote.setVotesNumByProposalId(address(token), 2, ACTION_ID, 250e18);
        require(executor.maxJoinAmount(address(token), ACTION_ID) == 100e18, "quarter vote rate");

        vote.setVotesNum(address(token), 2, 0);
        require(executor.maxJoinAmount(address(token), ACTION_ID) == 0, "zero total votes");

        vote.setVotesNumByProposalId(address(token), 2, ACTION_ID, 0);
        require(executor.maxJoinAmount(address(token), ACTION_ID) == 0, "zero action votes");

        vote.setVotesNum(address(token), 2, 1000e18);
        _createActionWith(ACTION_2, _targetDataWith(address(joinToken), 0, 0, 0, 0));
        require(executor.maxJoinAmount(address(token), ACTION_2) == 0, "zero ratio");
    }

    function testJoinTokenWithoutTotalSupplyIsRejected() external {
        bytes memory wrongToken = _targetDataWith(address(0xdead), 0, 0, 0, 0);
        vm.prank(address(submit));
        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionExecutorErrors.InvalidJoinTokenAddress.selector, address(0xdead))
        );
        executor.onProposalCreated(address(token), ACTION_2, wrongToken);

        // A mistyped token never becomes the stored join token, so the derived cap view stays callable.
        _openJoinPhase();
        require(executor.maxJoinAmount(address(token), ACTION_2) == 0, "uncreated action caps at zero");
    }

    function testVerifierPunishmentRatioConfiguration() external {
        GroupActionCreationParams memory params = _groupCreationParams();
        _createActionWith(ACTION_2, abi.encode(params));
        require(executor.verifierPunishmentRatio(address(token), ACTION_2) == 9e17, "configured punishment ratio");
        require(executor.verifierPunishmentRatio(address(token), ACTION_ID) == 9e17, "other action ratio unchanged");

        params.verifierPunishmentRatio = 0;
        vm.prank(address(submit));
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.InvalidVerifierPunishmentRatio.selector, 0));
        executor.onProposalCreated(address(token), 23, abi.encode(params));

        params.verifierPunishmentRatio = PRECISION;
        vm.prank(address(submit));
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.InvalidVerifierPunishmentRatio.selector, PRECISION));
        executor.onProposalCreated(address(token), 23, abi.encode(params));

        params.verifierPunishmentRatio = PRECISION + 1;
        vm.prank(address(submit));
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.InvalidVerifierPunishmentRatio.selector, PRECISION + 1));
        executor.onProposalCreated(address(token), 24, abi.encode(params));
    }

    function testProviderTraceDepthSupportsZeroThroughTheLayerLimit() external {
        require(executor.providerTraceDepth(address(token), ACTION_ID) == 2, "fixture trace depth");
        require(executor.MAX_PROVIDER_LAYERS() == MAX_PROVIDER_LAYERS, "shared layer limit");
        _createActionWith(ACTION_2, _targetDataWithTraceDepth(MAX_PROVIDER_LAYERS));
        require(executor.providerTraceDepth(address(token), ACTION_2) == MAX_PROVIDER_LAYERS, "layer limit is accepted");
        _createActionWith(ACTION_2 + 1, _targetDataWithTraceDepth(0));
        require(executor.providerTraceDepth(address(token), ACTION_2 + 1) == 0, "zero layers are supported");
        (uint256 depth, uint256[] memory rewards) =
            executor.providerGeneratedActionRewardsByGroupId(address(token), CREATION_PHASE, ACTION_2 + 1, GROUP_ID, GROUP_ID);
        require(depth == 0 && rewards.length == MAX_PROVIDER_LAYERS, "reward array spans the protocol layer range");
        for (uint256 layer; layer < rewards.length; ++layer) {
            require(rewards[layer] == 0, "action without generated reward has zero attribution at every layer");
        }
        vm.prank(address(submit));
        vm.expectRevert(
            abi.encodeWithSelector(
                IGroupActionExecutorErrors.ProviderTraceDepthExceeded.selector, MAX_PROVIDER_LAYERS + 1, MAX_PROVIDER_LAYERS
            )
        );
        executor.onProposalCreated(address(token), ACTION_2 + 2, _targetDataWithTraceDepth(MAX_PROVIDER_LAYERS + 1));
    }

    function testOnProposalCreatedReverts() external {
        bytes memory creationData = _targetData();
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotSubmit.selector, address(this)));
        executor.onProposalCreated(address(token), ACTION_2, creationData);

        GroupActionCreationParams memory params = _groupCreationParams();
        params.joinTokenAddress = address(0);
        vm.prank(address(submit));
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.ZeroJoinTokenAddress.selector));
        executor.onProposalCreated(address(token), ACTION_2, abi.encode(params));

        params = _groupCreationParams();
        params.maxJoinAmountRatio = PRECISION + 1;
        vm.prank(address(submit));
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.InvalidMaxJoinAmountRatio.selector, PRECISION + 1));
        executor.onProposalCreated(address(token), ACTION_2, abi.encode(params));

        params = _groupCreationParams();
        params.activationMinGovRatio = PRECISION + 1;
        vm.prank(address(submit));
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.InvalidActivationMinGovRatio.selector, PRECISION + 1));
        executor.onProposalCreated(address(token), ACTION_2, abi.encode(params));

        string[] memory keys = new string[](1);
        keys[0] = "k";
        string[] memory descriptions = new string[](2);
        descriptions[0] = "a";
        descriptions[1] = "b";
        vm.prank(address(submit));
        vm.expectRevert(abi.encodeWithSelector(IGroupActionExecutorErrors.VerificationInfoLengthMismatch.selector, 1, 2));
        executor.onProposalCreated(address(token), ACTION_2, _targetDataWithSchema(keys, descriptions));

        string[] memory tooManyKeys = new string[](17);
        string[] memory tooManyDescriptions = new string[](17);
        for (uint256 i = 0; i < 17; i++) {
            tooManyKeys[i] = "k";
            tooManyDescriptions[i] = "d";
        }
        vm.prank(address(submit));
        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionManagerErrors.TooManyVerificationEntries.selector, 17, 16)
        );
        executor.onProposalCreated(
            address(token), ACTION_2, _targetDataWithSchema(tooManyKeys, tooManyDescriptions)
        );

        string[] memory longKey = new string[](1);
        longKey[0] = string(new bytes(1025));
        string[] memory oneDescription = new string[](1);
        oneDescription[0] = "d";
        vm.prank(address(submit));
        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionManagerErrors.VerificationKeyTooLong.selector, 0, 1025, 1024)
        );
        executor.onProposalCreated(address(token), ACTION_2, _targetDataWithSchema(longKey, oneDescription));

        string[] memory oneKey = new string[](1);
        oneKey[0] = "k";
        string[] memory longDescription = new string[](1);
        longDescription[0] = string(new bytes(1025));
        vm.prank(address(submit));
        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionManagerErrors.VerificationDescriptionTooLong.selector, 0, 1025, 1024)
        );
        executor.onProposalCreated(address(token), ACTION_2, _targetDataWithSchema(oneKey, longDescription));
    }

    function testOnProposalCreatedRejectsDuplicateBeforeConfigValidation() external {
        address outsider = address(0xBEEF);
        vm.prank(outsider);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotSubmit.selector, outsider));
        executor.onProposalCreated(address(token), ACTION_ID, "");

        vm.prank(address(submit));
        vm.expectRevert(
            abi.encodeWithSelector(IActionExecutorErrors.AlreadyCreated.selector, address(token), ACTION_ID)
        );
        executor.onProposalCreated(address(token), ACTION_ID, "");

        bytes memory replacement = _targetDataWith(address(token), 0, 0, 0, 0);
        vm.prank(address(submit));
        vm.expectRevert(
            abi.encodeWithSelector(IActionExecutorErrors.AlreadyCreated.selector, address(token), ACTION_ID)
        );
        executor.onProposalCreated(address(token), ACTION_ID, replacement);

        require(
            executor.joinTokenAddress(address(token), ACTION_ID) == address(joinToken),
            "original join token retained"
        );
        require(
            executor.requiredGroupActivationStakeAmount(address(token), ACTION_ID) == ACTIVATION_STAKE,
            "original activation stake retained"
        );
        require(
            executor.maxJoinAmountRatio(address(token), ACTION_ID) == PRECISION,
            "original max ratio retained"
        );
        require(
            executor.activationMinGovRatio(address(token), ACTION_ID) == 0,
            "original minimum ratio retained"
        );
    }

    function testOnProposalCreatedAtPhaseZeroGuardsDuplicateWithPersistentConfig() external {
        _atPhase(0);
        vm.prank(address(submit));
        executor.onProposalCreated(address(token), ACTION_2, _targetData());

        require(phase.currentPhase() == 0, "phase zero retained");
        require(
            executor.joinTokenAddress(address(token), ACTION_2) == address(joinToken),
            "phase-zero join token stored"
        );
        require(
            executor.requiredGroupActivationStakeAmount(address(token), ACTION_2) == ACTIVATION_STAKE,
            "phase-zero activation stake stored"
        );
        require(
            executor.maxJoinAmountRatio(address(token), ACTION_2) == PRECISION,
            "phase-zero maximum ratio stored"
        );

        vm.prank(address(submit));
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.AlreadyCreated.selector,
                address(token),
                ACTION_2
            )
        );
        executor.onProposalCreated(address(token), ACTION_2, "");

        bytes memory replacement =
            _targetDataWith(address(token), 0, 0, 0, 0);
        vm.prank(address(submit));
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.AlreadyCreated.selector,
                address(token),
                ACTION_2
            )
        );
        executor.onProposalCreated(address(token), ACTION_2, replacement);

        require(
            executor.joinTokenAddress(address(token), ACTION_2) == address(joinToken),
            "phase-zero join token retained"
        );
        require(
            executor.requiredGroupActivationStakeAmount(address(token), ACTION_2) == ACTIVATION_STAKE,
            "phase-zero activation stake retained"
        );
        require(
            executor.maxJoinAmountRatio(address(token), ACTION_2) == PRECISION,
            "phase-zero maximum ratio retained"
        );
    }

    function testOnProposalCreatedRejectsMalformedConfig() external {
        vm.prank(address(submit));
        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionExecutorErrors.InvalidGroupActionCreationData.selector, 0)
        );
        executor.onProposalCreated(address(token), ACTION_2, "");

        bytes memory truncatedData = _targetData();
        assembly ("memory-safe") {
            mstore(truncatedData, sub(mload(truncatedData), 32))
        }
        vm.prank(address(submit));
        vm.expectRevert(
            abi.encodeWithSelector(IGroupActionExecutorErrors.InvalidGroupActionCreationData.selector, truncatedData.length)
        );
        executor.onProposalCreated(address(token), ACTION_2, truncatedData);

        require(executor.joinTokenAddress(address(token), ACTION_2) == address(0), "config never written");
    }

    function testOnProposalCreatedBubblesPhaseFailure() external {
        bytes memory createCall = abi.encodeCall(executor.onProposalCreated, (address(token), ACTION_2, _targetData()));
        bytes memory readPhaseCall = abi.encodeCall(phase.currentPhase, ());
        bytes memory phaseError = abi.encodeWithSignature("PhaseUnavailable(uint256)", 5);
        vm.mockCallRevert(address(phase), readPhaseCall, phaseError);

        vm.prank(address(submit));
        vm.expectRevert(phaseError);
        executor.onProposalCreated(address(token), ACTION_2, _targetData());

        vm.mockCallRevert(address(phase), readPhaseCall, "");
        vm.prank(address(submit));
        (bool success, bytes memory reason) = address(executor).call(createCall);
        require(!success && reason.length == 0, "empty dependency error preserved");
        require(executor.joinTokenAddress(address(token), ACTION_2) == address(0), "config rolled back");
    }

    function testVerificationKeysMustBeNonemptyAndUnique() external {
        string[] memory keys = new string[](3);
        keys[0] = "proof";
        keys[1] = "account";
        keys[2] = "proof";
        string[] memory descriptions = new string[](3);

        vm.prank(address(submit));
        vm.expectRevert(abi.encodeWithSelector(IGroupActionManagerErrors.DuplicateVerificationKey.selector, 2, 0));
        executor.onProposalCreated(address(token), ACTION_2, _targetDataWithSchema(keys, descriptions));

        keys[2] = "";
        vm.prank(address(submit));
        vm.expectRevert(abi.encodeWithSelector(IGroupActionManagerErrors.VerificationKeyEmpty.selector, 2));
        executor.onProposalCreated(address(token), ACTION_2, _targetDataWithSchema(keys, descriptions));

        keys[2] = "link";
        _createActionWith(ACTION_2, _targetDataWithSchema(keys, descriptions));
        (string[] memory storedKeys,) = executor.verificationSchema(address(token), ACTION_2);
        require(storedKeys.length == 3 && keccak256(bytes(storedKeys[2])) == keccak256(bytes("link")), "valid schema stored");

        vm.prank(address(submit));
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.AlreadyCreated.selector,
                address(token),
                ACTION_2
            )
        );
        executor.onProposalCreated(address(token), ACTION_2, _targetDataWithSchema(keys, descriptions));
    }

    function testActivateGroupRevertsForUncreatedAction() external {
        _atPhase(3);
        memberNFT.setOwner(GROUP_8, GROUP_OWNER);

        // Without a creation callback the activation stake and the gov floor are still zero, so a
        // pre-activation would silently enter the action without ever paying the stake.
        vm.prank(GROUP_OWNER);
        vm.expectRevert(
            abi.encodeWithSelector(ISubmitErrors.ProposalNotFound.selector, address(token), ACTION_2)
        );
        groupManager.activateGroup(address(token), ACTION_2, GROUP_8, abi.encode(_defaultConfig()));

        require(!groupManager.isGroupActive(address(token), ACTION_2, GROUP_8), "no activation recorded");
        require(!groupManager.hasActiveGroups(address(token), GROUP_8), "no qualification granted");
    }

    function testDeactivateRefundsThePaidStake() external {
        _openJoinPhase();
        uint256 balanceBefore = token.balanceOf(GROUP_OWNER);

        _atPhase(4);
        _deactivateGroup(GROUP_ID);

        require(
            token.balanceOf(GROUP_OWNER) == balanceBefore + ACTIVATION_STAKE, "refund equals the paid stake"
        );
        require(groupManager.activationStakeByActionId(address(token), ACTION_ID) == 0, "action stake ledger cleared");
        require(groupManager.totalActivationStake(address(token)) == 0, "token stake ledger cleared");
        require(groupManager.activationStakeByGroupId(address(token), GROUP_ID) == 0, "member stake ledger cleared");
    }

    function testPreActivationCannotEnterWithoutPayingTheStake() external {
        _atPhase(3);
        memberNFT.setOwner(GROUP_8, GROUP_OWNER);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE * 4);

        _activateGroup();
        require(
            groupManager.activationStakeByGroupId(address(token), GROUP_ID) == ACTIVATION_STAKE, "attacker paid on A1"
        );

        vm.prank(GROUP_OWNER);
        vm.expectRevert(
            abi.encodeWithSelector(ISubmitErrors.ProposalNotFound.selector, address(token), ACTION_2)
        );
        groupManager.activateGroup(address(token), ACTION_2, GROUP_ID, abi.encode(_defaultConfig()));

        _createAction(ACTION_2);
        vm.prank(GROUP_OWNER);
        groupManager.activateGroup(address(token), ACTION_2, GROUP_8, abi.encode(_defaultConfig()));
        require(groupManager.activationStakeByActionId(address(token), ACTION_2) == ACTIVATION_STAKE, "honest stake recorded");

        _atPhase(4);
        vm.prank(GROUP_OWNER);
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.GroupNotActive.selector, GROUP_ID));
        groupManager.deactivateGroup(address(token), ACTION_2, GROUP_ID);

        require(groupManager.activationStakeByActionId(address(token), ACTION_2) == ACTIVATION_STAKE, "honest stake intact");
        require(groupManager.totalActivationStake(address(token)) == ACTIVATION_STAKE * 2, "both stakes held");
        require(groupManager.activationStakeByGroupId(address(token), GROUP_ID) == ACTIVATION_STAKE, "A1 stake untouched");
    }

    function testDeactivateThenReactivateKeepsTheStakeLedgerClosed() external {
        _openJoinPhase();
        require(groupManager.activationStakeByActionId(address(token), ACTION_ID) == ACTIVATION_STAKE, "paid on first activation");

        _atPhase(4);
        uint256 balanceBefore = token.balanceOf(GROUP_OWNER);
        _deactivateGroup(GROUP_ID);
        require(
            token.balanceOf(GROUP_OWNER) == balanceBefore + ACTIVATION_STAKE, "refunded on first deactivation"
        );
        require(groupManager.activationStakeByGroupId(address(token), GROUP_ID) == 0, "member ledger closed");

        _atPhase(5);
        _activateGroupWith(GROUP_ID, _defaultConfig());
        require(groupManager.activationStakeByActionId(address(token), ACTION_ID) == ACTIVATION_STAKE, "paid on reactivation");
        require(
            groupManager.activationStakeByGroupId(address(token), GROUP_ID) == ACTIVATION_STAKE, "member ledger reopened"
        );

        _atPhase(6);
        balanceBefore = token.balanceOf(GROUP_OWNER);
        _deactivateGroup(GROUP_ID);
        require(
            token.balanceOf(GROUP_OWNER) == balanceBefore + ACTIVATION_STAKE, "refunded on second deactivation"
        );
        require(groupManager.activationStakeByActionId(address(token), ACTION_ID) == 0, "action ledger closed");
        require(groupManager.totalActivationStake(address(token)) == 0, "token ledger closed");
        require(groupManager.activationStakeByGroupId(address(token), GROUP_ID) == 0, "member ledger closed again");
    }
}

contract GroupActionManagerActivationRoundTest is GroupActionExecutorTestBase {
    function testActivationRecordsTheVoteRoundAndLocksThatRoundOnly() external {
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        _activateGroup();

        (bool active, uint256 activatedRound,,) = groupManager.groupActivation(address(token), ACTION_ID, GROUP_ID);
        require(active, "active");
        require(activatedRound == CREATION_PHASE, "activation round is the vote round");

        vm.expectRevert(
            abi.encodeWithSelector(
                IGroupManagerErrors.DeactivationLockedInActivatedRound.selector,
                GROUP_ID,
                CREATION_PHASE
            )
        );
        _deactivateGroup(GROUP_ID);

        _atPhase(CREATION_PHASE + 1);
        _deactivateGroup(GROUP_ID);
    }

    function testReactivationRecordsTheNewVoteRound() external {
        _atPhase(CREATION_PHASE + 1);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        _activateGroup();

        _atPhase(CREATION_PHASE + 2);
        _deactivateGroup(GROUP_ID);

        _atPhase(CREATION_PHASE + 3);
        _activateGroup();

        (, uint256 activatedRound,,) = groupManager.groupActivation(address(token), ACTION_ID, GROUP_ID);
        require(activatedRound == CREATION_PHASE + 3, "reactivation round is the new vote round");
    }
}

contract GroupActionManagerMaxJoinAmountTest is GroupActionExecutorTestBase {
    function testMaxJoinAmountSkipsActionsWithoutAJoinToken() external {
        uint256 unknownActionId = 999;
        _atPhase(CREATION_PHASE + 1);
        vote.setVotesNumByProposalId(address(token), CREATION_PHASE, unknownActionId, 500e18);

        require(executor.maxJoinAmount(address(token), unknownActionId) == 0, "no join token yields no cap");

        _fundJoinTokenFor(MEMBER1, 100e18);
        uint256 actionMaxJoinAmount = executor.maxJoinAmount(address(token), ACTION_ID);
        require(actionMaxJoinAmount > 0, "this executor's action still reports a cap");
    }
}
