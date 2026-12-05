// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupServiceStorage} from "./GroupServiceStorage.sol";
import {GroupActionRoundAxis} from "./GroupActionRoundAxis.sol";
import {GroupServiceRecipients} from "./GroupServiceRecipients.sol";
import {ProposalReward} from "./ProposalReward.sol";
import {RewardRoundWindow} from "./RewardRoundWindow.sol";
import {IGroupActionExecutor} from "./interfaces/IGroupActionExecutor.sol";
import {
    MemberRewardSummary,
    IGroupServiceExecutorEvents,
    IGroupServiceExecutorErrors
} from "./interfaces/IGroupServiceExecutor.sol";
import {MemberRewardStatus} from "./interfaces/IMemberRewardExecutor.sol";
import {IActionExecutorErrors, IActionExecutorEvents} from "./interfaces/IActionExecutor.sol";
import {ILOVE20Token} from "@core/interfaces/ILOVE20Token.sol";
import {IStake} from "@core/interfaces/IStake.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

library GroupServiceMemberRewards {
    using SafeERC20 for IERC20;

    struct MemberRewardDetails {
        MemberRewardSummary verifier;
        MemberRewardSummary groupOwner;
        MemberRewardSummary recipient;
        MemberRewardSummary provider;
        uint256 ownerBudgetAmount;
        uint256 ownerBudgetAmountBeforeCap;
    }

    struct MemberRewardBatch {
        address tokenAddress;
        uint256 memberId;
        uint256[] rounds;
        uint256[] actionIds;
    }

    struct ServiceRewardContext {
        address sourceTokenAddress;
        uint256 sourceRoundActionRewardTotal;
        uint256 serviceRewardAmount;
        uint256 publicVerifierRatio;
        uint256[] providerIncentiveRatios;
        uint256 govRatioMultiplier;
        bool isMinted;
        uint256 cachedGroupId;
        GroupRewardAllocation cachedGroupAllocation;
    }

    struct GroupRewardAllocation {
        uint256 groupSourceActionRewardTotal;
        uint256 distributableServiceReward;
        uint256 serviceRewardToBurn;
        uint256 nonProviderBudget;
        uint256[] providerBudgetByLayer;
        // Layer IDs whose service budgets are positive after rounding.
        uint256[] providerLayersWithBudget;
    }

    struct OwnerClaim {
        GroupRewardAllocation allocation;
        uint256 mintAmount;
        uint256 burnAmount;
    }

    struct ClaimResult {
        uint256 mintAmount;
        bool previouslyMinted;
        bool hasEligibleSource;
    }

    function recipientRewardForSource(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 mintRound
    ) external view returns (uint256 rewardAmount, bool isMinted) {
        rewardAmount = _mintedRecipientRewards(self, key, sourceActionId, groupId)[key.memberId];
        // forge-lint: disable-next-line(boolean-cst)
        if (rewardAmount != 0) return (rewardAmount, true);
        if (key.memberId == groupId || !_isSettleableRound(self, key, mintRound)) return (0, isMinted);

        ServiceRewardContext memory service;
        _loadServiceRewardContext(self, protocol, key, service);
        GroupRewardAllocation memory allocation =
            _groupRewardAllocation(self, protocol, _groupKey(key, groupId), service);
        rewardAmount = _recipientRewardAmount(self, protocol, service, allocation, key, sourceActionId, groupId);
    }

    function providerRewardForSource(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 mintRound
    ) external view returns (uint256 rewardAmount, bool isMinted) {
        rewardAmount = _mintedProviderRewards(self, key, sourceActionId, groupId)[key.memberId];
        // forge-lint: disable-next-line(boolean-cst)
        if (rewardAmount != 0) return (rewardAmount, true);
        if (key.memberId == groupId || !_isSettleableRound(self, key, mintRound)) return (0, isMinted);

        ServiceRewardContext memory service;
        _loadServiceRewardContext(self, protocol, key, service);
        GroupRewardAllocation memory allocation =
            _groupRewardAllocation(self, protocol, _groupKey(key, groupId), service);
        rewardAmount = _providerRewardAmount(protocol, service, allocation, key, sourceActionId, groupId);
    }

    function recipientReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 mintRound
    ) external view returns (MemberRewardSummary memory summary) {
        if (key.round > mintRound) return summary;
        ServiceRewardContext memory service;
        _loadServiceRewardContext(self, protocol, key, service);
        return _recipientSummary(self, protocol, key, service);
    }

    function providerReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 mintRound
    ) external view returns (MemberRewardSummary memory summary) {
        if (key.round > mintRound) return summary;
        ServiceRewardContext memory service;
        _loadServiceRewardContext(self, protocol, key, service);
        return _providerSummary(self, protocol, key, service);
    }

    function groupOwnerReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key
    ) external view returns (uint256 pendingAmount, uint256 mintedAmount, MemberRewardStatus status) {
        mintedAmount = _ownerPaid(self, key);
        if (mintedAmount != 0) return (0, mintedAmount, MemberRewardStatus.Settled);

        ServiceRewardContext memory service;
        _loadServiceRewardContext(self, protocol, key, service);
        GroupRewardAllocation memory allocation = _groupRewardAllocation(self, protocol, key, service);
        (pendingAmount, status) = _pendingOwnerSummary(self, protocol, key, service, allocation);
    }

    function groupOwnerRewardBudget(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key
    ) external view returns (uint256 ownerBudgetAmount, uint256 ownerBudgetAmountBeforeCap) {
        ServiceRewardContext memory service;
        _loadServiceRewardContext(self, protocol, key, service);
        GroupRewardAllocation memory allocation = _groupRewardAllocation(self, protocol, key, service);
        ownerBudgetAmount = allocation.distributableServiceReward;
        ownerBudgetAmountBeforeCap = ownerBudgetAmount + allocation.serviceRewardToBurn;
    }

    function verifierReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key
    ) external view returns (uint256 pendingAmount, uint256 mintedAmount, MemberRewardStatus status) {
        mintedAmount = _verifierPaid(self, key);
        if (mintedAmount != 0) return (0, mintedAmount, MemberRewardStatus.Settled);

        ServiceRewardContext memory service;
        _loadServiceRewardContext(self, protocol, key, service);
        pendingAmount = _verifierRewardAmount(service, _verifierSourceReward(protocol, key, service));
        status = _status(pendingAmount != 0, false);
    }

    function memberRewardDetail(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key
    ) external view returns (MemberRewardDetails memory details) {
        ServiceRewardContext memory service;
        _loadServiceRewardContext(self, protocol, key, service);
        GroupRewardAllocation memory allocation = _groupRewardAllocation(self, protocol, key, service);
        details.ownerBudgetAmount = allocation.distributableServiceReward;
        details.ownerBudgetAmountBeforeCap = allocation.distributableServiceReward + allocation.serviceRewardToBurn;
        details.groupOwner.mintedAmount = _ownerPaid(self, key);
        if (details.groupOwner.mintedAmount == 0) {
            (details.groupOwner.pendingAmount, details.groupOwner.status) =
                _pendingOwnerSummary(self, protocol, key, service, allocation);
        } else {
            details.groupOwner.status = MemberRewardStatus.Settled;
        }

        details.verifier.mintedAmount = _verifierPaid(self, key);
        if (details.verifier.mintedAmount == 0) {
            details.verifier.pendingAmount =
                _verifierRewardAmount(service, _verifierSourceReward(protocol, key, service));
        }
        details.verifier.status = _status(details.verifier.pendingAmount != 0, details.verifier.mintedAmount != 0);

        details.recipient = _recipientSummary(self, protocol, key, service);
        details.provider = _providerSummary(self, protocol, key, service);
    }

    function mintRecipientRewardForSource(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 mintRound
    ) external returns (uint256 mintAmount) {
        _checkCreatedRound(self, key);
        RewardRoundWindow.checkMintRound(key.round, mintRound);
        ServiceRewardContext memory service;
        return _mintRequiredRecipientReward(self, protocol, key, sourceActionId, groupId, service);
    }

    function mintProviderRewardForSource(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 mintRound
    ) external returns (uint256 mintAmount) {
        _checkCreatedRound(self, key);
        RewardRoundWindow.checkMintRound(key.round, mintRound);
        ServiceRewardContext memory service;
        return _mintRequiredProviderReward(self, protocol, key, sourceActionId, groupId, service);
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function mintRecipientRewards(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256[] calldata sourceActionIds,
        uint256[] calldata groupIds,
        uint256 mintRound
    ) external returns (uint256[] memory mintAmounts) {
        mintAmounts = new uint256[](sourceActionIds.length);
        if (sourceActionIds.length == 0) return mintAmounts;
        _checkCreatedRound(self, key);
        RewardRoundWindow.checkMintRound(key.round, mintRound);
        ServiceRewardContext memory service;
        for (uint256 i = 0; i < sourceActionIds.length; ++i) {
            mintAmounts[i] = _mintRequiredRecipientReward(
                self, protocol, key, sourceActionIds[i], groupIds[i], service
            );
        }
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function mintProviderRewards(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256[] calldata sourceActionIds,
        uint256[] calldata groupIds,
        uint256 mintRound
    ) external returns (uint256[] memory mintAmounts) {
        mintAmounts = new uint256[](sourceActionIds.length);
        if (sourceActionIds.length == 0) return mintAmounts;
        _checkCreatedRound(self, key);
        RewardRoundWindow.checkMintRound(key.round, mintRound);
        ServiceRewardContext memory service;
        for (uint256 i = 0; i < sourceActionIds.length; ++i) {
            mintAmounts[i] = _mintRequiredProviderReward(
                self, protocol, key, sourceActionIds[i], groupIds[i], service
            );
        }
    }

    function mintRecipientReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        address phaseAddress
    ) external returns (uint256 mintAmount) {
        _checkMintWindow(self, key, phaseAddress);
        ServiceRewardContext memory service;
        _loadServiceRewardContext(self, protocol, key, service);
        _checkServiceRewardAmount(service, key);
        ClaimResult memory result = _mintRemainingRecipientRewards(self, protocol, key, service);
        if (result.mintAmount == 0) _revertEmptyClaim(key, result);
        return result.mintAmount;
    }

    function mintProviderReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        address phaseAddress
    ) external returns (uint256 mintAmount) {
        _checkMintWindow(self, key, phaseAddress);
        ServiceRewardContext memory service;
        _loadServiceRewardContext(self, protocol, key, service);
        _checkServiceRewardAmount(service, key);
        ClaimResult memory result = _mintRemainingProviderRewards(self, protocol, key, service);
        if (result.mintAmount == 0) {
            if (!result.previouslyMinted && !result.hasEligibleSource) {
                result.hasEligibleSource = _hasConfiguredProviderAttribution(protocol, key, service);
            }
            _revertEmptyClaim(key, result);
        }
        return result.mintAmount;
    }

    function mintGroupOwnerReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        address phaseAddress
    ) external returns (uint256 mintAmount) {
        _checkMintWindow(self, key, phaseAddress);
        ServiceRewardContext memory service;
        _loadServiceRewardContext(self, protocol, key, service);
        _checkServiceRewardAmount(service, key);

        OwnerClaim memory owner = _mintOwnerReward(self, protocol, key, service);
        _checkSourceReward(owner.allocation.groupSourceActionRewardTotal, key);
        if (owner.mintAmount == 0 && owner.burnAmount == 0) _revertEmptyOwnerReward(self, key, owner.allocation);

        _burnOwnerReward(self, key, owner.burnAmount);
        _transferReward(key.tokenAddress, owner.mintAmount);
        _emitServiceRewardsDistributed(
            key, service.sourceTokenAddress, 0, owner.allocation.distributableServiceReward, owner.mintAmount
        );
        return owner.mintAmount;
    }

    function mintVerifierReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        address phaseAddress
    ) external returns (uint256 mintAmount) {
        _checkMintWindow(self, key, phaseAddress);
        ServiceRewardContext memory service;
        _loadServiceRewardContext(self, protocol, key, service);
        _checkServiceRewardAmount(service, key);

        uint256 verifierSourceReward;
        (mintAmount, verifierSourceReward) = _mintVerifierReward(self, protocol, key, service);
        _checkSourceReward(verifierSourceReward, key);
        if (mintAmount == 0) {
            _checkVerifierRewardNotMinted(self, key);
            revert IActionExecutorErrors.MemberRewardRoundedToZero(key.tokenAddress, key.round, key.memberId);
        }

        _transferReward(key.tokenAddress, mintAmount);
        _emitServiceRewardsDistributed(key, service.sourceTokenAddress, mintAmount, 0, 0);
    }

    function mintMemberReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        address phaseAddress
    ) external returns (uint256 mintAmount, uint256 burnAmount) {
        return _mintMemberReward(self, protocol, key, phaseAddress);
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function mintMemberRewards(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        MemberRewardBatch memory batch,
        address phaseAddress
    ) external returns (uint256[] memory mintAmounts) {
        uint256 length = batch.actionIds.length;
        mintAmounts = new uint256[](length);
        for (uint256 i = 0; i < length; ++i) {
            GroupServiceStorage.MemberRewardKey memory key = GroupServiceStorage.MemberRewardKey(
                batch.tokenAddress, batch.rounds[i], batch.actionIds[i], batch.memberId
            );
            (mintAmounts[i],) = _mintMemberReward(self, protocol, key, phaseAddress);
        }
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _checkMintWindow(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.MemberRewardKey memory key,
        address phaseAddress
    ) private view {
        _checkCreatedRound(self, key);
        RewardRoundWindow.checkMintRound(key.round, GroupActionRoundAxis.mintRound(phaseAddress));
    }

    function _emitServiceRewardsDistributed(
        GroupServiceStorage.MemberRewardKey memory key,
        address sourceTokenAddress,
        uint256 verifierRewardAmount,
        uint256 distributableServiceReward,
        uint256 ownerMintAmount
    ) private {
        emit IGroupServiceExecutorEvents.ServiceRewardsDistributed({
            serviceTokenAddress: key.tokenAddress,
            serviceActionId: key.actionId,
            round: key.round,
            actionTokenAddress: sourceTokenAddress,
            memberId: key.memberId,
            verifierReward: verifierRewardAmount,
            ownerReward: distributableServiceReward,
            ownerRemaining: ownerMintAmount
        });
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _mintMemberReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        address phaseAddress
    ) private returns (uint256 mintAmount, uint256 burnAmount) {
        _checkMintWindow(self, key, phaseAddress);
        ServiceRewardContext memory service;
        _loadServiceRewardContext(self, protocol, key, service);
        _checkServiceRewardAmount(service, key);

        OwnerClaim memory owner = _mintOwnerReward(self, protocol, key, service);
        (uint256 verifierMintAmount, uint256 verifierSourceReward) = _mintVerifierReward(self, protocol, key, service);
        _burnOwnerReward(self, key, owner.burnAmount);
        _transferReward(key.tokenAddress, owner.mintAmount + verifierMintAmount);

        ClaimResult memory recipient = _mintRemainingRecipientRewards(self, protocol, key, service);
        ClaimResult memory provider = _mintRemainingProviderRewards(self, protocol, key, service);
        mintAmount = owner.mintAmount + verifierMintAmount + recipient.mintAmount + provider.mintAmount;
        burnAmount = owner.burnAmount;
        if (mintAmount + burnAmount == 0) {
            _revertEmptyMemberReward(
                self, protocol, key, service, owner.allocation, verifierSourceReward, recipient, provider
            );
        }
        emit IActionExecutorEvents.MemberRewardMinted({
            tokenAddress: key.tokenAddress,
            actionId: key.actionId,
            memberId: key.memberId,
            round: key.round,
            mintAmount: mintAmount,
            burnAmount: burnAmount
        });
        if (owner.mintAmount + verifierMintAmount + burnAmount != 0) {
            uint256 distributableServiceReward =
                owner.mintAmount != 0 || burnAmount != 0 ? owner.allocation.distributableServiceReward : 0;
            _emitServiceRewardsDistributed(
                key, service.sourceTokenAddress, verifierMintAmount, distributableServiceReward, owner.mintAmount
            );
        }
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _mintOwnerReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service
    ) private returns (OwnerClaim memory claim) {
        claim.allocation = _groupRewardAllocationForMint(self, protocol, key, service);
        if (claim.allocation.groupSourceActionRewardTotal == 0 || _ownerPaid(self, key) != 0) return claim;

        claim.mintAmount = _ownerRewardAfterDistribution(self, protocol, key, service, claim.allocation);
        claim.burnAmount = _pendingOwnerBurn(self, key, claim.allocation.serviceRewardToBurn);
        if (claim.mintAmount != 0 || claim.burnAmount != 0) {
            _rememberSourceReward(
                self, service.sourceTokenAddress, key.round, key.memberId, claim.allocation.groupSourceActionRewardTotal
            );
            self.ownerRemainingByMemberId[key.tokenAddress][key.actionId][key.round][key.memberId] = claim.mintAmount;
        }
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _mintVerifierReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service
    ) private returns (uint256 amount, uint256 sourceReward) {
        sourceReward = _verifierSourceReward(protocol, key, service);
        if (sourceReward == 0 || _verifierPaid(self, key) != 0) return (0, sourceReward);

        _mintServiceRewardIfNeeded(protocol, key, service);
        amount = _verifierRewardAmount(service, sourceReward);
        if (amount != 0) {
            self.verifierRewardByMemberId[key.tokenAddress][key.actionId][key.round][key.memberId] = amount;
        }
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _revertEmptyMemberReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service,
        GroupRewardAllocation memory allocation,
        uint256 verifierSourceReward,
        ClaimResult memory recipient,
        ClaimResult memory provider
    ) private view {
        if (recipient.previouslyMinted || provider.previouslyMinted) {
            _revertAlreadyMinted(key);
        }
        if (allocation.groupSourceActionRewardTotal == 0 && verifierSourceReward == 0) {
            if (
                recipient.hasEligibleSource || provider.hasEligibleSource
                    || _hasConfiguredProviderAttribution(protocol, key, service)
            ) {
                revert IActionExecutorErrors.MemberRewardRoundedToZero(key.tokenAddress, key.round, key.memberId);
            }
            revert IActionExecutorErrors.ZeroRewardWeight(key.tokenAddress, key.actionId, key.memberId);
        }
        _checkVerifierRewardNotMinted(self, key);
        _revertEmptyOwnerReward(self, key, allocation);
    }

    function _pendingOwnerSummary(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service,
        GroupRewardAllocation memory allocation
    ) private view returns (uint256 pendingAmount, MemberRewardStatus status) {
        pendingAmount = _ownerRewardAfterDistribution(self, protocol, key, service, allocation);
        bool hasPending = pendingAmount != 0 || _pendingOwnerBurn(self, key, allocation.serviceRewardToBurn) != 0;
        status = _status(hasPending, allocation.serviceRewardToBurn != 0);
    }

    function _ownerRewardAfterDistribution(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service,
        GroupRewardAllocation memory allocation
    ) private view returns (uint256 ownerAmount) {
        if (allocation.distributableServiceReward == 0) return 0;

        ownerAmount = allocation.nonProviderBudget;
        ownerAmount += _groupOwnerProviderReward(protocol, key, service, allocation);

        (uint256[] memory sourceActionIds,) = GroupServiceRecipients.actionIdsWithRecipients(
            self, service.sourceTokenAddress, key.memberId, key.round, 0, type(uint256).max, false
        );
        for (uint256 i = 0; i < sourceActionIds.length; ++i) {
            ownerAmount -= _recipientRewardsForAction(self, protocol, key, service, allocation, sourceActionIds[i]);
        }
    }

    function _groupOwnerProviderReward(
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service,
        GroupRewardAllocation memory allocation
    ) private view returns (uint256) {
        uint256[] memory layers = allocation.providerLayersWithBudget;
        if (layers.length == 0) return 0;
        IGroupActionExecutor source = IGroupActionExecutor(protocol.groupActionExecutorAddress);
        if (layers.length == 1) {
            uint256 reward = source.totalProviderGeneratedActionRewardByGroupIdByLayer(
                service.sourceTokenAddress, key.round, key.memberId, key.memberId, layers[0]
            );
            return Math.mulDiv(
                allocation.providerBudgetByLayer[layers[0]], reward, allocation.groupSourceActionRewardTotal
            );
        }
        uint256[] memory rewards = source.totalProviderGeneratedActionRewardsByGroupIdByLayers(
            service.sourceTokenAddress, key.round, key.memberId, key.memberId, layers
        );
        return _providerRewardFromSource(allocation, layers, rewards);
    }

    function _recipientRewardsForAction(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service,
        GroupRewardAllocation memory allocation,
        uint256 sourceActionId
    ) private view returns (uint256 distributed) {
        uint256 sourceReward = IGroupActionExecutor(protocol.groupActionExecutorAddress)
            .generatedActionRewardByGroupId(service.sourceTokenAddress, key.round, sourceActionId, key.memberId);
        uint256 partnershipBudget = _actionPartnershipBudget(
            protocol, service, allocation, key.round, sourceActionId, key.memberId, sourceReward
        );
        if (partnershipBudget == 0) return 0;

        uint256[] memory ratios = GroupServiceRecipients.recipientRatios(
            self, service.sourceTokenAddress, key.round, sourceActionId, key.memberId
        );
        for (uint256 i = 0; i < ratios.length; ++i) {
            distributed += _recipientRewardAmountFromBudget(partnershipBudget, ratios[i]);
        }
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _revertEmptyOwnerReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.MemberRewardKey memory key,
        GroupRewardAllocation memory allocation
    ) private view {
        if (
            _ownerPaid(self, key) != 0
                || (allocation.serviceRewardToBurn != 0
                    && _pendingOwnerBurn(self, key, allocation.serviceRewardToBurn) == 0)
        ) {
            _revertAlreadyMinted(key);
        }
        if (allocation.distributableServiceReward != 0) {
            revert IGroupServiceExecutorErrors.ZeroOwnerRewardRemaining(key.memberId);
        }
        revert IActionExecutorErrors.MemberRewardRoundedToZero(key.tokenAddress, key.round, key.memberId);
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _checkVerifierRewardNotMinted(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.MemberRewardKey memory key
    ) private view {
        if (_verifierPaid(self, key) != 0) _revertAlreadyMinted(key);
    }

    function _pendingOwnerBurn(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 serviceRewardToBurn
    ) private view returns (uint256) {
        if (serviceRewardToBurn == 0) return 0;
        return self.ownerBurnByGroupId[key.tokenAddress][key.actionId][key.round][key.memberId] == 0
            ? serviceRewardToBurn
            : 0;
    }

    function _transferReward(
        address tokenAddress,
        uint256 amount
    ) private {
        if (amount != 0) IERC20(tokenAddress).safeTransfer(msg.sender, amount);
    }

    function _burnOwnerReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 amount
    ) private {
        if (amount == 0) return;
        self.ownerBurnByGroupId[key.tokenAddress][key.actionId][key.round][key.memberId] = amount;
        ILOVE20Token(key.tokenAddress).burn(amount);
        emit IGroupServiceExecutorEvents.ServiceOwnerRewardBurned({
            serviceTokenAddress: key.tokenAddress,
            serviceActionId: key.actionId,
            round: key.round,
            groupId: key.memberId,
            amount: amount
        });
    }

    function _ownerPaid(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.MemberRewardKey memory key
    ) private view returns (uint256) {
        return self.ownerRemainingByMemberId[key.tokenAddress][key.actionId][key.round][key.memberId];
    }

    function _verifierPaid(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.MemberRewardKey memory key
    ) private view returns (uint256) {
        return self.verifierRewardByMemberId[key.tokenAddress][key.actionId][key.round][key.memberId];
    }

    function _recipientGroupIds(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.MemberRewardKey memory key,
        address sourceTokenAddress
    ) private view returns (uint256[] memory groupIds) {
        (groupIds,) = GroupServiceRecipients.groupIdsByRecipientId(
            self, sourceTokenAddress, key.round, key.memberId, 0, type(uint256).max, false
        );
    }

    function _providerGroupIds(
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        address sourceTokenAddress
    ) private view returns (uint256[] memory groupIds) {
        (groupIds,) = IGroupActionExecutor(protocol.groupActionExecutorAddress)
            .groupIdsWithProviderRewardByProviderId(
                sourceTokenAddress, key.round, key.memberId, 0, type(uint256).max, false
            );
    }

    function _recipientSourceActionIds(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.MemberRewardKey memory key,
        address sourceTokenAddress,
        uint256 groupId
    ) private view returns (uint256[] memory actionIds) {
        (actionIds,) = GroupServiceRecipients.actionIdsByGroupIdByRecipientId(
            self, sourceTokenAddress, key.round, groupId, key.memberId, 0, type(uint256).max, false
        );
    }

    function _providerSourceActionIds(
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        address sourceTokenAddress,
        uint256 groupId
    ) private view returns (uint256[] memory actionIds) {
        (actionIds,) = IGroupActionExecutor(protocol.groupActionExecutorAddress)
            .actionIdsWithProviderRewardByGroupIdByProviderId(
                sourceTokenAddress, key.round, groupId, key.memberId, 0, type(uint256).max, false
            );
    }

    function _recipientSummary(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service
    ) private view returns (MemberRewardSummary memory summary) {
        if (service.sourceTokenAddress == address(0)) return summary;
        uint256[] memory groupIds = _recipientGroupIds(self, key, service.sourceTokenAddress);
        for (uint256 i = 0; i < groupIds.length; ++i) {
            _addRecipientGroupSummary(self, protocol, key, groupIds[i], service, summary);
        }
        summary.status = _status(summary.pendingAmount != 0, summary.mintedAmount != 0);
    }

    function _addRecipientGroupSummary(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 groupId,
        ServiceRewardContext memory service,
        MemberRewardSummary memory summary
    ) private view {
        GroupRewardAllocation memory allocation =
            _groupRewardAllocation(self, protocol, _groupKey(key, groupId), service);
        uint256[] memory sourceActionIds = _recipientSourceActionIds(self, key, service.sourceTokenAddress, groupId);
        for (uint256 i = 0; i < sourceActionIds.length; ++i) {
            uint256 sourceActionId = sourceActionIds[i];
            uint256 mintedAmount = _mintedRecipientRewards(self, key, sourceActionId, groupId)[key.memberId];
            if (mintedAmount != 0) {
                summary.mintedAmount += mintedAmount;
            } else {
                summary.pendingAmount +=
                    _recipientRewardAmount(self, protocol, service, allocation, key, sourceActionId, groupId);
            }
        }
    }

    function _providerSummary(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service
    ) private view returns (MemberRewardSummary memory summary) {
        if (!_hasNonzeroValue(service.providerIncentiveRatios)) return summary;
        uint256[] memory groupIds = _providerGroupIds(protocol, key, service.sourceTokenAddress);
        for (uint256 i = 0; i < groupIds.length; ++i) {
            _addProviderGroupSummary(self, protocol, key, groupIds[i], service, summary);
        }
        summary.status = _status(summary.pendingAmount != 0, summary.mintedAmount != 0);
    }

    function _addProviderGroupSummary(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 groupId,
        ServiceRewardContext memory service,
        MemberRewardSummary memory summary
    ) private view {
        GroupRewardAllocation memory allocation =
            _groupRewardAllocation(self, protocol, _groupKey(key, groupId), service);
        uint256[] memory sourceActionIds = _providerSourceActionIds(protocol, key, service.sourceTokenAddress, groupId);
        for (uint256 i = 0; i < sourceActionIds.length; ++i) {
            uint256 sourceActionId = sourceActionIds[i];
            uint256 mintedAmount = _mintedProviderRewards(self, key, sourceActionId, groupId)[key.memberId];
            if (mintedAmount != 0) {
                summary.mintedAmount += mintedAmount;
            } else {
                summary.pendingAmount +=
                    _providerRewardAmount(protocol, service, allocation, key, sourceActionId, groupId);
            }
        }
    }

    function _mintRemainingRecipientRewards(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service
    ) private returns (ClaimResult memory result) {
        uint256[] memory groupIds = _recipientGroupIds(self, key, service.sourceTokenAddress);
        for (uint256 i = 0; i < groupIds.length; ++i) {
            _mintRecipientRewardsInGroup(self, protocol, key, groupIds[i], service, result);
        }
    }

    function _mintRecipientRewardsInGroup(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 groupId,
        ServiceRewardContext memory service,
        ClaimResult memory result
    ) private {
        uint256[] memory sourceActionIds = _recipientSourceActionIds(self, key, service.sourceTokenAddress, groupId);
        GroupRewardAllocation memory allocation;
        for (uint256 i = 0; i < sourceActionIds.length; ++i) {
            uint256 sourceActionId = sourceActionIds[i];
            if (_mintedRecipientRewards(self, key, sourceActionId, groupId)[key.memberId] != 0) {
                result.previouslyMinted = true;
                continue;
            }

            uint256 sourceReward = _recipientSourceReward(protocol, service.sourceTokenAddress, key, sourceActionId, groupId);
            if (sourceReward == 0) continue;
            result.hasEligibleSource = true;
            if (allocation.groupSourceActionRewardTotal == 0) {
                allocation = _groupRewardAllocationForMint(self, protocol, _groupKey(key, groupId), service);
            }

            uint256 amount = _recipientRewardFromSource(
                self, protocol, service, allocation, key, sourceActionId, groupId, sourceReward
            );
            if (amount != 0) {
                _payRecipientReward(
                    self,
                    service.sourceTokenAddress,
                    key,
                    sourceActionId,
                    groupId,
                    allocation.groupSourceActionRewardTotal,
                    amount
                );
                result.mintAmount += amount;
            }
        }
    }

    function _mintRemainingProviderRewards(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service
    ) private returns (ClaimResult memory result) {
        uint256[] memory configuredProviderLayers = _nonzeroLayers(service.providerIncentiveRatios);
        if (configuredProviderLayers.length == 0) return result;
        uint256[] memory groupIds = _providerGroupIds(protocol, key, service.sourceTokenAddress);
        for (uint256 i = 0; i < groupIds.length; ++i) {
            _mintProviderRewardsInGroup(self, protocol, key, groupIds[i], service, configuredProviderLayers, result);
        }
    }

    function _mintProviderRewardsInGroup(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 groupId,
        ServiceRewardContext memory service,
        uint256[] memory layers,
        ClaimResult memory result
    ) private {
        uint256[] memory sourceActionIds = _providerSourceActionIds(protocol, key, service.sourceTokenAddress, groupId);
        GroupRewardAllocation memory allocation;
        for (uint256 i = 0; i < sourceActionIds.length; ++i) {
            uint256 sourceActionId = sourceActionIds[i];
            if (_mintedProviderRewards(self, key, sourceActionId, groupId)[key.memberId] != 0) {
                result.previouslyMinted = true;
                continue;
            }

            if (service.isMinted && allocation.groupSourceActionRewardTotal == 0) {
                if (
                    IGroupActionExecutor(protocol.groupActionExecutorAddress)
                        .generatedActionReward(service.sourceTokenAddress, key.round, sourceActionId) == 0
                ) continue;
                allocation = _groupRewardAllocationForMint(self, protocol, _groupKey(key, groupId), service);
                if (allocation.groupSourceActionRewardTotal == 0) return;
                layers = allocation.providerLayersWithBudget;
                if (layers.length == 0) return;
            }
            uint256[] memory rewards = _providerSourceRewards(
                protocol, service.sourceTokenAddress, key.round, sourceActionId, groupId, key.memberId, layers
            );
            if (!_hasNonzeroValue(rewards)) continue;
            result.hasEligibleSource = true;
            if (allocation.groupSourceActionRewardTotal == 0) {
                allocation = _groupRewardAllocationForMint(self, protocol, _groupKey(key, groupId), service);
            }
            uint256 amount = _providerRewardFromSource(allocation, layers, rewards);
            // Once the minted budget is known, subsequent actions only need layers with a positive budget.
            if (allocation.groupSourceActionRewardTotal != 0) layers = allocation.providerLayersWithBudget;
            if (amount != 0) {
                _payProviderReward(
                    self,
                    service.sourceTokenAddress,
                    key,
                    sourceActionId,
                    groupId,
                    allocation.groupSourceActionRewardTotal,
                    amount
                );
                result.mintAmount += amount;
            }
        }
    }

    function _hasConfiguredProviderAttribution(
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service
    ) private view returns (bool) {
        // Only an empty claim needs to distinguish an unfunded attribution from zero weight.
        if (!service.isMinted) return false;
        uint256[] memory layers = _nonzeroLayers(service.providerIncentiveRatios);
        if (layers.length == 0) return false;

        uint256[] memory groupIds = _providerGroupIds(protocol, key, service.sourceTokenAddress);
        IGroupActionExecutor source = IGroupActionExecutor(protocol.groupActionExecutorAddress);
        for (uint256 i = 0; i < groupIds.length; ++i) {
            uint256[] memory rewards = source.totalProviderGeneratedActionRewardsByGroupIdByLayers(
                service.sourceTokenAddress, key.round, groupIds[i], key.memberId, layers
            );
            if (_hasNonzeroValue(rewards)) return true;
        }
        return false;
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _mintRequiredRecipientReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 sourceActionId,
        uint256 groupId,
        ServiceRewardContext memory service
    ) private returns (uint256 amount) {
        if (_mintedRecipientRewards(self, key, sourceActionId, groupId)[key.memberId] != 0) {
            revert IGroupServiceExecutorErrors.RecipientRewardAlreadyMinted(
                key.tokenAddress,
                key.actionId,
                key.round,
                sourceActionId,
                groupId,
                key.memberId
            );
        }

        _loadServiceRewardContext(self, protocol, key, service);
        _checkServiceRewardAmount(service, key);

        GroupServiceStorage.MemberRewardKey memory groupKey = _groupKey(key, groupId);
        GroupRewardAllocation memory allocation = _groupRewardAllocationForMint(self, protocol, groupKey, service);
        _checkSourceReward(allocation.groupSourceActionRewardTotal, groupKey);
        amount = _recipientRewardAmount(self, protocol, service, allocation, key, sourceActionId, groupId);
        if (amount == 0) {
            revert IGroupServiceExecutorErrors.ZeroRecipientReward(sourceActionId, groupId, key.memberId);
        }
        _payRecipientReward(
            self,
            service.sourceTokenAddress,
            key,
            sourceActionId,
            groupId,
            allocation.groupSourceActionRewardTotal,
            amount
        );
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _mintRequiredProviderReward(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 sourceActionId,
        uint256 groupId,
        ServiceRewardContext memory service
    ) private returns (uint256 amount) {
        if (_mintedProviderRewards(self, key, sourceActionId, groupId)[key.memberId] != 0) {
            revert IGroupServiceExecutorErrors.ProviderRewardAlreadyMinted(
                key.tokenAddress,
                key.actionId,
                key.round,
                sourceActionId,
                groupId,
                key.memberId
            );
        }

        _loadServiceRewardContext(self, protocol, key, service);
        _checkServiceRewardAmount(service, key);

        GroupServiceStorage.MemberRewardKey memory groupKey = _groupKey(key, groupId);
        GroupRewardAllocation memory allocation = _groupRewardAllocationForMint(self, protocol, groupKey, service);
        _checkSourceReward(allocation.groupSourceActionRewardTotal, groupKey);
        amount = _providerRewardAmount(protocol, service, allocation, key, sourceActionId, groupId);
        if (amount == 0) {
            revert IGroupServiceExecutorErrors.ZeroProviderReward(sourceActionId, groupId, key.memberId);
        }
        _payProviderReward(
            self,
            service.sourceTokenAddress,
            key,
            sourceActionId,
            groupId,
            allocation.groupSourceActionRewardTotal,
            amount
        );
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _revertEmptyClaim(
        GroupServiceStorage.MemberRewardKey memory key,
        ClaimResult memory result
    ) private pure {
        if (result.previouslyMinted) _revertAlreadyMinted(key);
        if (!result.hasEligibleSource) {
            revert IActionExecutorErrors.ZeroRewardWeight(key.tokenAddress, key.actionId, key.memberId);
        }
        revert IActionExecutorErrors.MemberRewardRoundedToZero(key.tokenAddress, key.round, key.memberId);
    }

    function _payRecipientReward(
        GroupServiceStorage.Layout storage self,
        address sourceTokenAddress,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 groupSourceActionRewardTotal,
        uint256 amount
    ) private {
        _mintedRecipientRewards(self, key, sourceActionId, groupId)[key.memberId] = amount;
        _rememberSourceReward(self, sourceTokenAddress, key.round, groupId, groupSourceActionRewardTotal);
        _transferReward(key.tokenAddress, amount);
        emit IGroupServiceExecutorEvents.RecipientPaid({
            serviceTokenAddress: key.tokenAddress,
            serviceActionId: key.actionId,
            round: key.round,
            groupId: groupId,
            sourceTokenAddress: sourceTokenAddress,
            sourceActionId: sourceActionId,
            recipientId: key.memberId,
            amount: amount
        });
    }

    function _payProviderReward(
        GroupServiceStorage.Layout storage self,
        address sourceTokenAddress,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 groupSourceActionRewardTotal,
        uint256 amount
    ) private {
        _mintedProviderRewards(self, key, sourceActionId, groupId)[key.memberId] = amount;
        _rememberSourceReward(self, sourceTokenAddress, key.round, groupId, groupSourceActionRewardTotal);
        _transferReward(key.tokenAddress, amount);
        emit IGroupServiceExecutorEvents.ProviderPaid({
            serviceTokenAddress: key.tokenAddress,
            serviceActionId: key.actionId,
            round: key.round,
            groupId: groupId,
            sourceTokenAddress: sourceTokenAddress,
            sourceActionId: sourceActionId,
            providerId: key.memberId,
            amount: amount
        });
    }

    function _mintedRecipientRewards(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 sourceActionId,
        uint256 groupId
    ) private view returns (mapping(uint256 => uint256) storage) {
        return self.mintedRecipientRewardByMemberId[key.tokenAddress][key.actionId][key.round][groupId][sourceActionId];
    }

    function _mintedProviderRewards(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 sourceActionId,
        uint256 groupId
    ) private view returns (mapping(uint256 => uint256) storage) {
        return self.mintedProviderRewardByMemberId[key.tokenAddress][key.actionId][key.round][groupId][sourceActionId];
    }

    function _groupKey(
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 groupId
    ) private pure returns (GroupServiceStorage.MemberRewardKey memory) {
        return GroupServiceStorage.MemberRewardKey(key.tokenAddress, key.round, key.actionId, groupId);
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _checkCreatedRound(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.MemberRewardKey memory key
    ) private view {
        uint256 createdRound = self.createdRoundByActionId[key.tokenAddress][key.actionId];
        RewardRoundWindow.checkCreatedRound(key.tokenAddress, key.round, key.actionId, createdRound);
    }

    function _isSettleableRound(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 mintRound
    ) private view returns (bool) {
        uint256 createdRound = self.createdRoundByActionId[key.tokenAddress][key.actionId];
        if (!RewardRoundWindow.isActionCreatedAtRound(key.round, createdRound)) return false;
        return RewardRoundWindow.isMintWindowOpen(key.round, mintRound);
    }

    function _recipientRewardAmount(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        ServiceRewardContext memory service,
        GroupRewardAllocation memory allocation,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 sourceActionId,
        uint256 groupId
    ) private view returns (uint256) {
        if (allocation.distributableServiceReward == 0) return 0;
        uint256 sourceReward = _recipientSourceReward(protocol, service.sourceTokenAddress, key, sourceActionId, groupId);
        return _recipientRewardFromSource(
            self, protocol, service, allocation, key, sourceActionId, groupId, sourceReward
        );
    }

    function _providerRewardAmount(
        GroupServiceStorage.Protocol memory protocol,
        ServiceRewardContext memory service,
        GroupRewardAllocation memory allocation,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 sourceActionId,
        uint256 groupId
    ) private view returns (uint256) {
        if (key.memberId == 0 || key.memberId == groupId) return 0;
        uint256[] memory layers = allocation.providerLayersWithBudget;
        if (layers.length == 0) return 0;
        uint256[] memory rewards = _providerSourceRewards(
            protocol, service.sourceTokenAddress, key.round, sourceActionId, groupId, key.memberId, layers
        );
        return _providerRewardFromSource(allocation, layers, rewards);
    }

    function _providerRewardFromSource(
        GroupRewardAllocation memory allocation,
        uint256[] memory layers,
        uint256[] memory rewards
    ) private pure returns (uint256) {
        uint256 groupSourceActionRewardTotal = allocation.groupSourceActionRewardTotal;
        if (groupSourceActionRewardTotal == 0) return 0;
        uint256 amount = 0;
        for (uint256 i = 0; i < rewards.length; ++i) {
            amount +=
                Math.mulDiv(allocation.providerBudgetByLayer[layers[i]], rewards[i], groupSourceActionRewardTotal);
        }
        return amount;
    }

    function _hasNonzeroValue(uint256[] memory values) private pure returns (bool) {
        for (uint256 i = 0; i < values.length; ++i) {
            if (values[i] != 0) return true;
        }
        return false;
    }

    function _recipientSourceReward(
        GroupServiceStorage.Protocol memory protocol,
        address sourceTokenAddress,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 sourceActionId,
        uint256 groupId
    ) private view returns (uint256) {
        if (key.memberId == 0 || key.memberId == groupId) return 0;
        return IGroupActionExecutor(protocol.groupActionExecutorAddress)
            .generatedActionRewardByGroupId(sourceTokenAddress, key.round, sourceActionId, groupId);
    }

    function _providerSourceRewards(
        GroupServiceStorage.Protocol memory protocol,
        address sourceTokenAddress,
        uint256 round,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 providerId,
        uint256[] memory layers
    ) private view returns (uint256[] memory rewards) {
        if (providerId == 0 || layers.length == 0) return rewards;
        IGroupActionExecutor source = IGroupActionExecutor(protocol.groupActionExecutorAddress);
        if (layers.length == 1) {
            rewards = new uint256[](1);
            rewards[0] = source.providerGeneratedActionRewardByGroupIdByLayer(
                sourceTokenAddress, round, sourceActionId, groupId, providerId, layers[0]
            );
            return rewards;
        }
        return source.providerGeneratedActionRewardsByGroupIdByLayers(
            sourceTokenAddress, round, sourceActionId, groupId, providerId, layers
        );
    }

    function _recipientRewardFromSource(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        ServiceRewardContext memory service,
        GroupRewardAllocation memory allocation,
        GroupServiceStorage.MemberRewardKey memory key,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 sourceReward
    ) private view returns (uint256) {
        uint256 partnershipBudget = _actionPartnershipBudget(
            protocol, service, allocation, key.round, sourceActionId, groupId, sourceReward
        );
        if (partnershipBudget == 0) return 0;
        uint256 ratio = GroupServiceRecipients.recipientRatio(
            self, service.sourceTokenAddress, key.round, sourceActionId, groupId, key.memberId
        );
        return _recipientRewardAmountFromBudget(partnershipBudget, ratio);
    }

    function _status(
        bool hasPending,
        bool hasSettled
    ) private pure returns (MemberRewardStatus) {
        if (hasPending) return MemberRewardStatus.Pending;
        return hasSettled ? MemberRewardStatus.Settled : MemberRewardStatus.Unavailable;
    }

    function _sourceGroupReward(
        GroupServiceStorage.Layout storage self,
        address groupActionExecutorAddress,
        GroupServiceStorage.MemberRewardKey memory key,
        address sourceTokenAddress
    ) private view returns (uint256 amount) {
        amount = self.totalSourceRewardByGroupId[sourceTokenAddress][key.round][key.memberId];
        if (amount != 0) return amount;
        return IGroupActionExecutor(groupActionExecutorAddress)
            .totalGeneratedActionRewardByGroupId(sourceTokenAddress, key.round, key.memberId);
    }

    function _rememberSourceReward(
        GroupServiceStorage.Layout storage self,
        address sourceTokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 amount
    ) private {
        // Load-bearing: source totals are final only after the source verification window closes.
        if (self.totalSourceRewardByGroupId[sourceTokenAddress][round][groupId] == 0) {
            self.totalSourceRewardByGroupId[sourceTokenAddress][round][groupId] = amount;
        }
    }

    function _groupRewardAllocation(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service
    ) private view returns (GroupRewardAllocation memory allocation) {
        if (service.serviceRewardAmount == 0) return allocation;
        allocation.groupSourceActionRewardTotal =
            _sourceGroupReward(self, protocol.groupActionExecutorAddress, key, service.sourceTokenAddress);
        _calculateGroupRewardAllocation(protocol.stakeAddress, key, service, allocation);
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _groupRewardAllocationForMint(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service
    ) private returns (GroupRewardAllocation memory allocation) {
        // Load-bearing: each ServiceRewardContext is scoped to one service token, proposal, and round.
        if (service.cachedGroupId == key.memberId && service.cachedGroupAllocation.groupSourceActionRewardTotal != 0) {
            return service.cachedGroupAllocation;
        }

        allocation.groupSourceActionRewardTotal =
            _sourceGroupReward(self, protocol.groupActionExecutorAddress, key, service.sourceTokenAddress);
        if (allocation.groupSourceActionRewardTotal == 0) return allocation;

        _mintServiceRewardIfNeeded(protocol, key, service);
        _calculateGroupRewardAllocation(protocol.stakeAddress, key, service, allocation);
        service.cachedGroupId = key.memberId;
        service.cachedGroupAllocation = allocation;
    }

    function _verifierSourceReward(
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service
    ) private view returns (uint256) {
        if (service.serviceRewardAmount == 0) return 0;
        return IGroupActionExecutor(protocol.groupActionExecutorAddress)
            .totalGeneratedActionRewardByVerifierId(service.sourceTokenAddress, key.round, key.memberId);
    }

    function _loadServiceRewardContext(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service
    ) private view {
        if (service.sourceTokenAddress != address(0)) return;
        service.sourceTokenAddress =
            GroupServiceStorage.sourceTokenAddressForRound(self, key.tokenAddress, key.round, key.actionId);
        if (service.sourceTokenAddress == address(0)) return;

        service.providerIncentiveRatios = self.providerIncentiveRatiosByActionId[key.tokenAddress][key.actionId];
        service.sourceRoundActionRewardTotal = IGroupActionExecutor(protocol.groupActionExecutorAddress)
            .totalGeneratedActionReward(service.sourceTokenAddress, key.round);
        if (service.sourceRoundActionRewardTotal == 0) return;

        (service.serviceRewardAmount, service.isMinted) =
            ProposalReward.settlement(protocol.mintAddress, key.tokenAddress, key.round, key.actionId);
        service.publicVerifierRatio = self.publicVerifierRatioByActionId[key.tokenAddress][key.actionId];
        service.govRatioMultiplier = self.govRatioMultiplierByActionId[key.tokenAddress][key.actionId];
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _mintServiceRewardIfNeeded(
        GroupServiceStorage.Protocol memory protocol,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service
    ) private {
        if (service.isMinted) return;
        service.serviceRewardAmount = ProposalReward.mint(
            protocol.mintAddress, key.tokenAddress, key.round, key.actionId
        );
        service.isMinted = true;
        _checkServiceRewardAmount(service, key);
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _checkServiceRewardAmount(
        ServiceRewardContext memory service,
        GroupServiceStorage.MemberRewardKey memory key
    ) private pure {
        if (service.serviceRewardAmount == 0) {
            revert IActionExecutorErrors.MemberRewardPoolEmpty(key.tokenAddress, key.round);
        }
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _checkSourceReward(
        uint256 sourceReward,
        GroupServiceStorage.MemberRewardKey memory key
    ) private pure {
        if (sourceReward == 0) {
            revert IActionExecutorErrors.ZeroRewardWeight(key.tokenAddress, key.actionId, key.memberId);
        }
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _revertAlreadyMinted(GroupServiceStorage.MemberRewardKey memory key) private pure {
        revert IActionExecutorErrors.RewardAlreadyMinted(key.tokenAddress, key.actionId, key.memberId, key.round);
    }

    function _verifierRewardAmount(
        ServiceRewardContext memory service,
        uint256 sourceReward
    ) private pure returns (uint256) {
        if (sourceReward == 0) return 0;
        return Math.mulDiv(
            service.serviceRewardAmount,
            service.publicVerifierRatio * sourceReward,
            service.sourceRoundActionRewardTotal * GroupServiceStorage.PRECISION
        );
    }

    function _calculateGroupRewardAllocation(
        address stakeAddress,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service,
        GroupRewardAllocation memory allocation
    ) private view {
        if (allocation.groupSourceActionRewardTotal == 0) return;
        uint256 groupRatioWeight =
            (GroupServiceStorage.PRECISION - service.publicVerifierRatio) * allocation.groupSourceActionRewardTotal;
        uint256 serviceRewardBeforeCap = Math.mulDiv(
            service.serviceRewardAmount,
            groupRatioWeight,
            service.sourceRoundActionRewardTotal * GroupServiceStorage.PRECISION
        );

        allocation.distributableServiceReward = serviceRewardBeforeCap;
        allocation.serviceRewardToBurn = 0;
        if (service.govRatioMultiplier != 0) {
            uint256 cap = _groupServiceRewardCapRatio(stakeAddress, key, service);
            if (cap < Math.ceilDiv(groupRatioWeight, service.sourceRoundActionRewardTotal)) {
                allocation.distributableServiceReward =
                    Math.mulDiv(service.serviceRewardAmount, cap, GroupServiceStorage.PRECISION);
                allocation.serviceRewardToBurn = serviceRewardBeforeCap - allocation.distributableServiceReward;
            }
        }

        allocation.nonProviderBudget = allocation.distributableServiceReward;
        allocation.providerBudgetByLayer = new uint256[](service.providerIncentiveRatios.length);
        for (uint256 layer = 0; layer < allocation.providerBudgetByLayer.length; ++layer) {
            uint256 layerBudget = Math.mulDiv(
                allocation.distributableServiceReward,
                service.providerIncentiveRatios[layer],
                GroupServiceStorage.PRECISION
            );
            allocation.providerBudgetByLayer[layer] = layerBudget;
            allocation.nonProviderBudget -= layerBudget;
        }
        allocation.providerLayersWithBudget = _nonzeroLayers(allocation.providerBudgetByLayer);
    }

    function _nonzeroLayers(uint256[] memory values) private pure returns (uint256[] memory layers) {
        uint256 count = 0;
        for (uint256 layer = 0; layer < values.length; ++layer) {
            if (values[layer] != 0) ++count;
        }
        layers = new uint256[](count);
        uint256 index = 0;
        for (uint256 layer = 0; layer < values.length; ++layer) {
            if (values[layer] != 0) layers[index++] = layer;
        }
    }

    function _groupServiceRewardCapRatio(
        address stakeAddress,
        GroupServiceStorage.MemberRewardKey memory key,
        ServiceRewardContext memory service
    ) private view returns (uint256) {
        uint256 verifyPhase = key.round + 2;
        uint256 totalGovPower = IStake(stakeAddress).totalGovPower(service.sourceTokenAddress, verifyPhase);
        if (totalGovPower == 0) return 0;
        uint256 govRatio = Math.mulDiv(
            IStake(stakeAddress).govPower(service.sourceTokenAddress, verifyPhase, key.memberId),
            GroupServiceStorage.PRECISION,
            totalGovPower
        );
        return Math.mulDiv(govRatio, service.govRatioMultiplier, GroupServiceStorage.PRECISION);
    }

    function _recipientRewardAmountFromBudget(
        uint256 partnershipBudget,
        uint256 ratio
    ) private pure returns (uint256) {
        return Math.mulDiv(partnershipBudget, ratio, GroupServiceStorage.PRECISION);
    }

    function _actionPartnershipBudget(
        GroupServiceStorage.Protocol memory protocol,
        ServiceRewardContext memory service,
        GroupRewardAllocation memory allocation,
        uint256 round,
        uint256 sourceActionId,
        uint256 groupId,
        uint256 sourceReward
    ) private view returns (uint256 partnershipBudget) {
        if (sourceReward == 0 || allocation.distributableServiceReward == 0) return 0;
        partnershipBudget =
            Math.mulDiv(allocation.nonProviderBudget, sourceReward, allocation.groupSourceActionRewardTotal);
        uint256[] memory layers = allocation.providerLayersWithBudget;
        if (layers.length == 0) return partnershipBudget;
        uint256[] memory rewards = _providerSourceRewards(
            protocol, service.sourceTokenAddress, round, sourceActionId, groupId, groupId, layers
        );
        partnershipBudget += _providerRewardFromSource(allocation, layers, rewards);
    }
}
