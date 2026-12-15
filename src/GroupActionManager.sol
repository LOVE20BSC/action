// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {MAX_PROVIDER_LAYERS} from "./ProviderIncentives.sol";
import {GroupActionStorage} from "./GroupActionStorage.sol";
import {ActionRoundAxis} from "./ActionRoundAxis.sol";
import {MemberOwner} from "./MemberOwner.sol";
import {
    GroupActionCreationParams,
    IGroupActionExecutorErrors,
    IGroupActionExecutorEvents
} from "./interfaces/IGroupActionExecutor.sol";
import {IGroupActionManagerErrors} from "./interfaces/IGroupActionManager.sol";
import {IGroupManagerErrors} from "./interfaces/IGroupManager.sol";
import {IPhase} from "@core/interfaces/IPhase.sol";
import {IVote} from "@core/interfaces/IVote.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IActionExecutorErrors} from "./interfaces/IActionExecutor.sol";
import {IGroupManagerExecutorErrors} from "./interfaces/IGroupManagerExecutor.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

library GroupActionManager {
    using GroupActionStorage for GroupActionStorage.Layout;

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
        if (data.minJoinAmount == 0) {
            revert IGroupActionExecutorErrors.ZeroMinJoinAmount();
        }
        if (data.maxJoinAmountRatio > GroupActionStorage.PRECISION) {
            revert IGroupActionExecutorErrors.InvalidMaxJoinAmountRatio(data.maxJoinAmountRatio);
        }
        if (data.verifierPunishmentRatio == 0 || data.verifierPunishmentRatio >= GroupActionStorage.PRECISION) {
            revert IGroupActionExecutorErrors.InvalidVerifierPunishmentRatio(data.verifierPunishmentRatio);
        }

        _checkVerificationInfo(data.verificationKeys, data.verificationDescriptions);
        self.verificationKeysByActionId[tokenAddress][actionId] = data.verificationKeys;
        self.verificationDescriptionsByActionId[tokenAddress][actionId] = data.verificationDescriptions;

        self.joinTokenAddressByActionId[tokenAddress][actionId] = data.joinTokenAddress;
        // Fixed at action creation. GroupManager records the amount paid by each group for its refund.
        self.requiredGroupActivationStakeAmountByActionId[tokenAddress][actionId] = data.activationStakeAmount;
        self.minJoinAmountByActionId[tokenAddress][actionId] = data.minJoinAmount;
        self.maxJoinAmountRatioByActionId[tokenAddress][actionId] = data.maxJoinAmountRatio;
        self.requiredVerifierStakeByActionId[tokenAddress][actionId] = data.verifierStakeAmount;
        self.verifierPunishmentRatioByActionId[tokenAddress][actionId] = data.verifierPunishmentRatio;
        self.providerTraceDepthByActionId[tokenAddress][actionId] = data.providerTraceDepth;

        self.createdRoundByActionId[tokenAddress][actionId] = IPhase(protocol.phaseAddress).currentPhase();

        _emitGroupActionCreated(self, tokenAddress, actionId);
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

    function _emitGroupActionCreated(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 actionId
    ) private {
        emit IGroupActionExecutorEvents.GroupActionCreated({
            tokenAddress: tokenAddress,
            actionId: actionId,
            joinTokenAddress: self.joinTokenAddressByActionId[tokenAddress][actionId],
            activationStakeAmount: self.requiredGroupActivationStakeAmountByActionId[tokenAddress][actionId],
            minJoinAmount: self.minJoinAmountByActionId[tokenAddress][actionId],
            maxJoinAmountRatio: self.maxJoinAmountRatioByActionId[tokenAddress][actionId],
            verifierStakeAmount: self.requiredVerifierStakeByActionId[tokenAddress][actionId],
            verifierPunishmentRatio: self.verifierPunishmentRatioByActionId[tokenAddress][actionId],
            providerTraceDepth: self.providerTraceDepthByActionId[tokenAddress][actionId],
            verificationKeys: self.verificationKeysByActionId[tokenAddress][actionId],
            verificationDescriptions: self.verificationDescriptionsByActionId[tokenAddress][actionId]
        });
    }

}
