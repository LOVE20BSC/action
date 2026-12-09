// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {MAX_PROVIDER_LAYERS} from "./ProviderIncentives.sol";
import {GroupActionStorage} from "./GroupActionStorage.sol";
import {ActionRoundAxis} from "./ActionRoundAxis.sol";
import {MemberOwner} from "./MemberOwner.sol";
import {RoundHistoryString} from "@libs/RoundHistoryString.sol";
import {
    GroupActionCreationParams,
    IGroupActionExecutorErrors,
    IGroupActionExecutorEvents
} from "./interfaces/IGroupActionExecutor.sol";
import {GroupConfig, IGroupActionManagerEvents, IGroupActionManagerErrors} from "./interfaces/IGroupActionManager.sol";
import {IGroupManagerErrors} from "./interfaces/IGroupManager.sol";
import {IStake} from "@core/interfaces/IStake.sol";
import {IPhase} from "@core/interfaces/IPhase.sol";
import {IVote} from "@core/interfaces/IVote.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IActionExecutorErrors} from "./interfaces/IActionExecutor.sol";
import {IGroupManager} from "./interfaces/IGroupManager.sol";
import {IGroupManagerExecutorErrors} from "./interfaces/IGroupManagerExecutor.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

library GroupActionManager {
    using GroupActionStorage for GroupActionStorage.Layout;
    using RoundHistoryString for RoundHistoryString.History;

    modifier onlyGroupOwner(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        uint256 groupId
    ) {
        if (groupOwnerOrRevert(protocol, groupId) != msg.sender) {
            revert IGroupManagerErrors.NotGroupOwner(groupId);
        }
        _;
    }

    function groupOwnerOrRevert(
        GroupActionStorage.Protocol memory protocol,
        uint256 groupId
    ) internal view returns (address) {
        address owner = MemberOwner.ownerOrZero(protocol.memberNFTAddress, groupId);
        if (owner == address(0)) {
            revert IGroupManagerErrors.GroupNotExist(groupId);
        }
        return owner;
    }

    function checkCreationEncoding(bytes calldata creationData) external pure {
        abi.decode(creationData, (GroupActionCreationParams));
    }

    function onProposalCreated(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        bytes calldata creationData
    ) external {
        GroupActionCreationParams memory data = abi.decode(creationData, (GroupActionCreationParams));
        if (data.providerTraceDepth > MAX_PROVIDER_LAYERS) {
            revert IGroupActionExecutorErrors.ProviderTraceDepthExceeded(data.providerTraceDepth, MAX_PROVIDER_LAYERS);
        }
        if (data.joinTokenAddress == address(0)) {
            revert IGroupActionExecutorErrors.ZeroJoinTokenAddress();
        }
        if (data.joinTokenAddress.code.length == 0) {
            revert IGroupActionExecutorErrors.InvalidJoinTokenAddress(data.joinTokenAddress);
        }
        try IERC20(data.joinTokenAddress).totalSupply() {
        } catch {
            revert IGroupActionExecutorErrors.InvalidJoinTokenAddress(data.joinTokenAddress);
        }
        if (data.maxJoinAmountRatio > GroupActionStorage.PRECISION) {
            revert IGroupActionExecutorErrors.InvalidMaxJoinAmountRatio(data.maxJoinAmountRatio);
        }
        if (data.activationMinGovRatio > GroupActionStorage.PRECISION) {
            revert IGroupActionExecutorErrors.InvalidActivationMinGovRatio(data.activationMinGovRatio);
        }
        if (data.verifierPunishmentRatio == 0 || data.verifierPunishmentRatio >= GroupActionStorage.PRECISION) {
            revert IGroupActionExecutorErrors.InvalidVerifierPunishmentRatio(data.verifierPunishmentRatio);
        }

        _checkVerificationInfo(data.verificationKeys, data.verificationDescriptions);
        self.verificationKeysByActionId[tokenAddress][actionId] = data.verificationKeys;
        self.verificationDescriptionsByActionId[tokenAddress][actionId] = data.verificationDescriptions;

        self.joinTokenAddressByActionId[tokenAddress][actionId] = data.joinTokenAddress;
        // Load-bearing: written only here. Refunds read this value instead of a per-group ledger, so a
        // later write while groups are active would over-refund out of the other groups' stake.
        self.requiredActivationStakeByActionId[tokenAddress][actionId] = data.activationStakeAmount;
        self.maxJoinAmountRatioByActionId[tokenAddress][actionId] = data.maxJoinAmountRatio;
        self.activationMinGovRatioByActionId[tokenAddress][actionId] = data.activationMinGovRatio;
        self.requiredVerifierStakeByActionId[tokenAddress][actionId] = data.verifierStakeAmount;
        self.verifierPunishmentRatioByActionId[tokenAddress][actionId] = data.verifierPunishmentRatio;
        self.providerTraceDepthByActionId[tokenAddress][actionId] = data.providerTraceDepth;

        self.createdRoundByActionId[tokenAddress][actionId] = IPhase(protocol.phaseAddress).currentPhase();

        _emitGroupActionCreated(self, tokenAddress, actionId);
    }

    function onGroupActivated(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 stakeAmount,
        bytes calldata data
    ) external {
        GroupConfig memory config = abi.decode(data, (GroupConfig));
        _checkGroupConfig(config);

        if (self.createdRoundByActionId[tokenAddress][actionId] == 0) {
            revert IGroupManagerExecutorErrors.GroupNotCreated(tokenAddress, actionId);
        }

        _checkActivationMinGovRatio(self, protocol, tokenAddress, actionId, groupId);

        self.groupState[tokenAddress][actionId][groupId].config = config;
        self.descriptionHistoryByGroupId[tokenAddress][actionId][groupId].record(round, config.description);
        emit IGroupActionManagerEvents.GroupActivated({
            tokenAddress: tokenAddress,
            actionId: actionId,
            round: round,
            groupId: groupId,
            stakeAmount: stakeAmount,
            maxCapacity: config.maxCapacity,
            minJoinAmount: config.minJoinAmount,
            maxJoinAmount: config.maxJoinAmount,
            maxAccounts: config.maxAccounts,
            description: config.description
        });
    }

    function setGroupConfig(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        GroupConfig calldata config
    ) external onlyGroupOwner(self, protocol, groupId) {
        _checkGroupConfig(config);

        GroupActionStorage.GroupState storage group = self.groupState[tokenAddress][actionId][groupId];
        if (!IGroupManager(protocol.groupManagerAddress).isGroupActive(tokenAddress, actionId, groupId)) {
            revert IGroupManagerErrors.GroupNotActive(groupId);
        }

        GroupConfig memory previousConfig = group.config;

        uint256 round = IPhase(protocol.phaseAddress).currentPhase();
        group.config = config;
        self.descriptionHistoryByGroupId[tokenAddress][actionId][groupId].record(round, config.description);

        _emitGroupConfigChanged(tokenAddress, round, actionId, groupId, previousConfig, config);
    }

    function groupConfig(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId
    ) external view returns (GroupConfig memory config) {
        return self.groupState[tokenAddress][actionId][groupId].config;
    }

    function descriptionByRound(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (string memory) {
        return self.descriptionHistoryByGroupId[tokenAddress][actionId][groupId].value(round);
    }

    function maxJoinAmount(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId
    ) external view returns (uint256) {
        return _maxJoinAmount(self, protocol, tokenAddress, actionId);
    }

    function _checkVerificationInfo(
        string[] memory keys,
        string[] memory descriptions
    ) private pure {
        if (keys.length != descriptions.length) {
            revert IGroupActionExecutorErrors.VerificationInfoLengthMismatch(keys.length, descriptions.length);
        }
        if (keys.length > GroupActionStorage.MAX_VERIFICATION_ENTRIES) {
            revert IGroupActionManagerErrors.TooManyVerificationEntries(
                keys.length, GroupActionStorage.MAX_VERIFICATION_ENTRIES
            );
        }
        for (uint256 i = 0; i < keys.length; i++) {
            uint256 keyLength = bytes(keys[i]).length;
            if (keyLength == 0) {
                // forge-lint: disable-next-item(require-revert-in-loop)
                revert IGroupActionManagerErrors.VerificationKeyEmpty(i);
            }
            if (keyLength > GroupActionStorage.MAX_VERIFICATION_TEXT_BYTES) {
                // forge-lint: disable-next-item(require-revert-in-loop)
                revert IGroupActionManagerErrors.VerificationKeyTooLong(
                    i, keyLength, GroupActionStorage.MAX_VERIFICATION_TEXT_BYTES
                );
            }
            uint256 descriptionLength = bytes(descriptions[i]).length;
            if (descriptionLength > GroupActionStorage.MAX_VERIFICATION_TEXT_BYTES) {
                // forge-lint: disable-next-item(require-revert-in-loop)
                revert IGroupActionManagerErrors.VerificationDescriptionTooLong(
                    i, descriptionLength, GroupActionStorage.MAX_VERIFICATION_TEXT_BYTES
                );
            }
            for (uint256 j = 0; j < i; j++) {
                if (keccak256(bytes(keys[i])) == keccak256(bytes(keys[j]))) {
                    // forge-lint: disable-next-item(require-revert-in-loop)
                    revert IGroupActionManagerErrors.DuplicateVerificationKey(i, j);
                }
            }
        }
    }

    function _maxJoinAmount(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId
    ) internal view returns (uint256) {
        uint256 round = ActionRoundAxis.joinRound(protocol.phaseAddress);
        if (round == 0) {
            return 0;
        }
        uint256 totalVoteAmount = IVote(protocol.voteAddress).totalVoteAmount(tokenAddress, round);
        if (totalVoteAmount == 0) {
            return 0;
        }
        uint256 actionVoteAmount = IVote(protocol.voteAddress).voteAmountByProposalId(tokenAddress, round, actionId);
        if (actionVoteAmount == 0) {
            return 0;
        }
        address joinTokenAddress = self.joinTokenAddressByActionId[tokenAddress][actionId];
        if (joinTokenAddress == address(0)) {
            return 0;
        }
        uint256 totalMinted = IERC20(joinTokenAddress).totalSupply();
        uint256 baseAmount = Math.mulDiv(
            totalMinted,
            self.maxJoinAmountRatioByActionId[tokenAddress][actionId],
            GroupActionStorage.PRECISION
        );
        return Math.mulDiv(baseAmount, actionVoteAmount, totalVoteAmount);
    }

    function _checkGroupConfig(GroupConfig memory config) internal pure {
        if (config.minJoinAmount == 0) {
            revert IGroupActionManagerErrors.ZeroMinJoinAmount();
        }
        if (config.maxJoinAmount != 0 && config.maxJoinAmount < config.minJoinAmount) {
            revert IGroupActionManagerErrors.InvalidMaxJoinAmount(config.minJoinAmount, config.maxJoinAmount);
        }
        uint256 descriptionLength = bytes(config.description).length;
        if (descriptionLength > GroupActionStorage.MAX_DESCRIPTION_BYTES) {
            revert IGroupActionExecutorErrors.DescriptionTooLong(
                descriptionLength, GroupActionStorage.MAX_DESCRIPTION_BYTES
            );
        }
    }

    function _checkActivationMinGovRatio(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId
    ) internal view {
        uint256 minGovRatio = self.activationMinGovRatioByActionId[tokenAddress][actionId];
        if (minGovRatio == 0) {
            return;
        }

        IStake stake = IStake(protocol.stakeAddress);
        uint256 currentPhase = IPhase(protocol.phaseAddress).currentPhase();
        uint256 totalGovPower = stake.totalGovPower(tokenAddress, currentPhase);
        if (totalGovPower == 0) {
            revert IGroupActionManagerErrors.ZeroTotalGovPower(tokenAddress);
        }

        uint256 ownerGovPower = stake.govPower(tokenAddress, currentPhase, groupId);
        uint256 actualRatio = (ownerGovPower * GroupActionStorage.PRECISION) / totalGovPower;
        if (actualRatio < minGovRatio) {
            revert IGroupActionManagerErrors.InsufficientActivationMinGovRatio(groupId, minGovRatio, actualRatio);
        }
    }

    function _emitGroupActionCreated(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 actionId
    ) private {
        emit IGroupActionExecutorEvents.GroupActionCreated({
            tokenAddress: tokenAddress,
            actionId: actionId,
            joinTokenAddress: self.joinTokenAddressByActionId[tokenAddress][actionId],
            activationStakeAmount: self.requiredActivationStakeByActionId[tokenAddress][actionId],
            maxJoinAmountRatio: self.maxJoinAmountRatioByActionId[tokenAddress][actionId],
            activationMinGovRatio: self.activationMinGovRatioByActionId[tokenAddress][actionId],
            verifierStakeAmount: self.requiredVerifierStakeByActionId[tokenAddress][actionId],
            verifierPunishmentRatio: self.verifierPunishmentRatioByActionId[tokenAddress][actionId],
            providerTraceDepth: self.providerTraceDepthByActionId[tokenAddress][actionId],
            verificationKeys: self.verificationKeysByActionId[tokenAddress][actionId],
            verificationDescriptions: self.verificationDescriptionsByActionId[tokenAddress][actionId]
        });
    }

    function _emitGroupConfigChanged(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        GroupConfig memory previousConfig,
        GroupConfig memory config
    ) private {
        emit IGroupActionManagerEvents.GroupConfigChanged({
            tokenAddress: tokenAddress,
            actionId: actionId,
            round: round,
            groupId: groupId,
            maxCapacity: config.maxCapacity,
            minJoinAmount: config.minJoinAmount,
            maxJoinAmount: config.maxJoinAmount,
            maxAccounts: config.maxAccounts,
            description: config.description,
            prevMaxCapacity: previousConfig.maxCapacity,
            prevMinJoinAmount: previousConfig.minJoinAmount,
            prevMaxJoinAmount: previousConfig.maxJoinAmount,
            prevMaxAccounts: previousConfig.maxAccounts,
            prevDescription: previousConfig.description
        });
    }

}
