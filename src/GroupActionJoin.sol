// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupActionStorage} from "./GroupActionStorage.sol";
import {ActionRoundAxis} from "./ActionRoundAxis.sol";
import {GroupActionManager} from "./GroupActionManager.sol";
import {ParticipationIndexes} from "./ParticipationIndexes.sol";
import {IGroupActionExecutorErrors} from "./interfaces/IGroupActionExecutor.sol";
import {IGroupActionJoinEvents, IGroupActionJoinErrors, JoinInfo, ProviderQuotaInfo} from "./interfaces/IGroupActionJoin.sol";
import {IMemberNFT} from "@core/interfaces/IMemberNFT.sol";
import {IPhase} from "@core/interfaces/IPhase.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IActionExecutorErrors} from "./interfaces/IActionExecutor.sol";
import {AddressSet} from "@libs/AddressSet.sol";
import {RoundHistoryUint256} from "@libs/RoundHistoryUint256.sol";
import {RoundHistoryUint256Set} from "@libs/RoundHistoryUint256Set.sol";
import {Uint256Set} from "@libs/Uint256Set.sol";
import {RoundHistoryString} from "@libs/RoundHistoryString.sol";
import {IGroupMemberRelation} from "./interfaces/IGroupMemberRelation.sol";
import {IGroupManager, IGroupManagerErrors} from "./interfaces/IGroupManager.sol";

library GroupActionJoin {
    using AddressSet for AddressSet.Storage;
    using ParticipationIndexes for ParticipationIndexes.Storage;
    using RoundHistoryUint256 for RoundHistoryUint256.History;
    using RoundHistoryUint256Set for RoundHistoryUint256Set.Storage;
    using RoundHistoryString for RoundHistoryString.History;
    using SafeERC20 for IERC20;
    using Uint256Set for Uint256Set.Storage;

    struct QuotaRemoval {
        uint256 refundAmount;
        address tokenAddress;
        uint256 actionId;
        bool membershipEnds;
    }

    modifier onlyMemberOwner(
        GroupActionStorage.Protocol memory protocol,
        uint256 memberId
    ) {
        if (IMemberNFT(protocol.memberNFTAddress).ownerOf(memberId) != msg.sender) {
            revert IActionExecutorErrors.NotMemberOwner(memberId);
        }
        _;
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function join(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 amount,
        uint256 providerId,
        string[] calldata verificationValues
    ) external onlyMemberOwner(protocol, memberId) {
        _join(self, protocol, tokenAddress, actionId, groupId, memberId, amount, providerId, verificationValues);
    }

    function _join(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 amount,
        uint256 providerId,
        string[] calldata verificationValues
    ) private {
        if (amount == 0) {
            revert IGroupActionJoinErrors.ZeroParticipationAmount();
        }
        if (groupId == 0) {
            revert IGroupActionJoinErrors.ZeroGroupId();
        }
        uint256 createdPhase = self.createdRoundByActionId[tokenAddress][actionId];
        if (createdPhase == 0) {
            revert IActionExecutorErrors.ActionNotCreated(tokenAddress, actionId);
        }
        uint256 currentPhase = IPhase(protocol.phaseAddress).currentPhase();
        if (currentPhase <= createdPhase) {
            revert IGroupActionJoinErrors.JoinNotOpen(tokenAddress, actionId, currentPhase, createdPhase);
        }
        GroupActionManager.groupOwnerOrRevert(protocol, groupId);

        uint256 joinedGroupId = self.groupIdHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();
        if (joinedGroupId != 0 && joinedGroupId != groupId) {
            revert IGroupActionJoinErrors.AlreadyInOtherGroup(memberId, joinedGroupId, groupId);
        }

        _checkJoinConstraints(self, protocol, tokenAddress, actionId, groupId, memberId, amount, providerId);

        uint256 round = ActionRoundAxis.currentJoinRound(protocol.phaseAddress);

        if (memberId == groupId && providerId != 0) {
            revert IGroupActionJoinErrors.GroupOwnerExternalQuotaRejected(groupId, providerId);
        }
        if (joinedGroupId == 0) {
            _registerMembership(self, tokenAddress, round, actionId, groupId, memberId);
        }
        _applyVerificationInfos(self, tokenAddress, round, actionId, memberId, verificationValues, joinedGroupId == 0);
        _increaseAmount(self, tokenAddress, round, actionId, groupId, memberId, amount, providerId);

        // The shared relation is written only after the complete join transition succeeds.
        if (
            memberId != groupId
                && !IGroupMemberRelation(protocol.groupMemberRelationAddress).hasRelation(groupId, memberId)
        ) {
            IGroupMemberRelation(protocol.groupMemberRelationAddress).setParent(
                tokenAddress, actionId, groupId, memberId, providerId == 0 ? groupId : providerId
            );
        }

        if (providerId == 0) {
            _pullJoinToken(self, tokenAddress, actionId, amount);
        }

        // Load-bearing: the event reports the funding source, even after the permanent first hop is set.
        emit IGroupActionJoinEvents.GroupActionJoined({
            tokenAddress: tokenAddress,
            actionId: actionId,
            memberId: memberId,
            round: round,
            groupId: groupId,
            providerId: providerId,
            amount: amount,
            verificationValues: verificationValues
        });
    }

    function _pullJoinToken(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 actionId,
        uint256 amount
    ) internal {
        IERC20 joinToken = IERC20(self.joinTokenAddressByActionId[tokenAddress][actionId]);
        if (address(joinToken) == tokenAddress) {
            joinToken.safeTransferFrom(msg.sender, address(this), amount);
            return;
        }
        _pullToken(joinToken, amount);
    }

    function _pullToken(IERC20 token, uint256 amount) private {
        uint256 balanceBefore = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), amount);
        uint256 received = token.balanceOf(address(this)) - balanceBefore;
        if (received != amount) {
            revert IGroupActionJoinErrors.InexactJoinTokenTransfer(amount, received);
        }
    }

    function _pushJoinToken(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 actionId,
        uint256 amount
    ) private {
        IERC20 joinToken = IERC20(self.joinTokenAddressByActionId[tokenAddress][actionId]);
        if (address(joinToken) == tokenAddress) {
            joinToken.safeTransfer(msg.sender, amount);
            return;
        }
        _pushToken(joinToken, amount);
    }

    function _pushToken(IERC20 token, uint256 amount) private {
        uint256 balanceBefore = token.balanceOf(msg.sender);
        token.safeTransfer(msg.sender, amount);
        uint256 received = token.balanceOf(msg.sender) - balanceBefore;
        if (received != amount) {
            revert IGroupActionJoinErrors.InexactJoinTokenTransfer(amount, received);
        }
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function withdraw(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 memberId,
        uint256 amount
    ) external onlyMemberOwner(protocol, memberId) {
        if (amount == 0) {
            revert IGroupActionJoinErrors.ZeroParticipationAmount();
        }

        uint256 round = ActionRoundAxis.currentJoinRound(protocol.phaseAddress);
        uint256 ownAmount = self.ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();
        if (amount > ownAmount) {
            revert IGroupActionJoinErrors.WithdrawAmountExceeded(amount, ownAmount);
        }
        uint256 groupId = self.groupIdHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();

        if (
            _withdrawOwnAmount(self, tokenAddress, round, actionId, groupId, memberId, ownAmount, amount)
        ) {
            _emitGroupActionExited(tokenAddress, round, actionId, groupId, memberId);
        }
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function withdrawProviderQuotas(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata memberIds,
        uint256[] calldata amounts
    ) external onlyMemberOwner(protocol, providerId) {
        if (groupId == 0) {
            revert IGroupActionJoinErrors.ZeroGroupId();
        }
        GroupActionManager.groupOwnerOrRevert(protocol, groupId);
        if (memberIds.length != amounts.length) {
            revert IGroupActionJoinErrors.QuotaArrayLengthMismatch(memberIds.length, amounts.length);
        }
        if (memberIds.length == 0) return;
        uint256 totalRefundAmount = 0;
        // forge-lint: disable-next-item(require-revert-in-loop)
        for (uint256 i = 0; i < memberIds.length; ++i) {
            totalRefundAmount += _withdrawProviderQuota(
                self, quotaTokenAddress, groupId, providerId, memberIds[i], amounts[i]
            );
        }
        _pushToken(IERC20(quotaTokenAddress), totalRefundAmount);
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _withdrawProviderQuota(
        GroupActionStorage.Layout storage self,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256 memberId,
        uint256 amount
    ) private returns (uint256 refundAmount) {
        if (amount == 0) revert IGroupActionJoinErrors.ZeroQuotaAmount(memberId);
        GroupActionStorage.ProviderQuotaState storage quota =
            self.providerQuotas[quotaTokenAddress][groupId][providerId][memberId];
        uint256 available = quota.quotaAmount - _usedAmount(self, quota, memberId);
        if (amount > available) {
            revert IGroupActionJoinErrors.InsufficientProviderQuota(providerId, memberId, amount, available);
        }
        uint256 quotaAmountAfter = quota.quotaAmount - amount;
        if (quotaAmountAfter == 0) {
            _deleteQuotaRecord(self, quotaTokenAddress, groupId, providerId, memberId);
        } else {
            quota.quotaAmount = quotaAmountAfter;
        }
        emit IGroupActionJoinEvents.ProviderQuotaRemoved({
            quotaTokenAddress: quotaTokenAddress,
            groupId: groupId,
            memberId: memberId,
            providerId: providerId,
            amount: amount,
            quotaAmount: quotaAmountAfter
        });
        return amount;
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function exit(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 memberId
    ) external onlyMemberOwner(protocol, memberId) {
        uint256 round = ActionRoundAxis.currentJoinRound(protocol.phaseAddress);
        uint256 groupId = self.groupIdHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();
        uint256 ownAmount = self.ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();
        if (ownAmount == 0 && self.providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue() == 0) {
            revert IGroupActionJoinErrors.NotJoined(tokenAddress, actionId, memberId);
        }

        bool membershipCleared = false;
        if (ownAmount != 0) {
            membershipCleared = _withdrawOwnAmount(
                self,
                tokenAddress,
                round,
                actionId,
                groupId,
                memberId,
                ownAmount,
                ownAmount
            );
        }
        if (!membershipCleared) {
            _restoreProviderQuota(self, tokenAddress, round, actionId, groupId, memberId);
            _clearMembership(self, tokenAddress, round, actionId, groupId, memberId);
        }
        _emitGroupActionExited(tokenAddress, round, actionId, groupId, memberId);
    }

    function _restoreProviderQuota(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId
    ) private {
        uint256 providerId = self.providerIdHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();
        address joinTokenAddress = self.joinTokenAddressByActionId[tokenAddress][actionId];
        uint256 usedAmount = _clearProviderAmount(self, tokenAddress, round, actionId, groupId, memberId);

        GroupActionStorage.ProviderQuotaState storage quota =
            self.providerQuotas[joinTokenAddress][groupId][providerId][memberId];
        quota.boundTokenAddress = address(0);
        quota.boundActionId = 0;
        emit IGroupActionJoinEvents.ProviderQuotaRestored({
            quotaTokenAddress: joinTokenAddress,
            groupId: groupId,
            memberId: memberId,
            providerId: providerId,
            amount: usedAmount
        });
    }

    function joinInfo(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (JoinInfo memory info) {
        info.ownAmount = self.ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].value(round);
        info.providerAmount = self.providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].value(round);
        if (info.ownAmount + info.providerAmount == 0) {
            return info;
        }
        info.joinedRound = self.joinedRoundHistoryByMemberId[tokenAddress][actionId][memberId].value(round);
        info.groupId = self.groupIdHistoryByMemberId[tokenAddress][actionId][memberId].value(round);
        info.providerId = self.providerIdHistoryByMemberId[tokenAddress][actionId][memberId].value(round);
    }

    function joinedAmountByGroupId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (uint256) {
        return self.joinedAmountHistoryByGroupId[tokenAddress][actionId][groupId].value(round);
    }

    function joinedAmountByMemberId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256) {
        return GroupActionStorage.memberAmountAt(self, tokenAddress, round, actionId, memberId);
    }

    function joinedAmountByActionId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (uint256) {
        return self.joinedAmountHistoryByActionId[tokenAddress][actionId].value(round);
    }

    function groupIdsByRound(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return self.groupIdsByRound[tokenAddress][actionId].valuesByRound(round, offset, limit, reverse);
    }

    function joinedActionIdsByGroupId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 groupId,
        uint256 round,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        return self.joinedActionIdsByGroupId[tokenAddress][groupId].valuesByRound(round, offset, limit, reverse);
    }

    function memberIdsByGroupId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory memberIds, uint256 totalCount) {
        return self.memberIdsByGroupId[tokenAddress][actionId][groupId].valuesByRound(round, offset, limit, reverse);
    }

    function joinedActionIdsByMemberId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        return ParticipationIndexes.joinedActionIdsByMemberId(
            self.participationIndexes, tokenAddress, memberId, offset, limit, reverse
        );
    }

    function memberIdsByActionId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory memberIds, uint256 totalCount) {
        return ParticipationIndexes.memberIdsByActionId(
            self.participationIndexes, tokenAddress, round, actionId, offset, limit, reverse
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control, require-revert-in-loop)
    function addProviderQuotas(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata memberIds,
        uint256[] calldata amounts
    ) external onlyMemberOwner(protocol, providerId) {
        if (groupId == 0) {
            revert IGroupActionJoinErrors.ZeroGroupId();
        }
        GroupActionManager.groupOwnerOrRevert(protocol, groupId);
        if (quotaTokenAddress == address(0)) {
            revert IGroupActionJoinErrors.ZeroQuotaTokenAddress();
        }
        if (!GroupActionManager.hasReadableTotalSupply(quotaTokenAddress)) {
            revert IGroupActionJoinErrors.InvalidQuotaTokenAddress(quotaTokenAddress);
        }
        if (memberIds.length != amounts.length) {
            revert IGroupActionJoinErrors.QuotaArrayLengthMismatch(memberIds.length, amounts.length);
        }
        if (memberIds.length == 0) {
            return;
        }

        uint256 totalAmount = 0;
        for (uint256 i = 0; i < memberIds.length; i++) {
            uint256 memberId = memberIds[i];
            if (memberId == providerId) {
                revert IGroupActionJoinErrors.QuotaMemberIsProvider(providerId);
            }
            if (memberId == groupId) {
                revert IGroupActionJoinErrors.QuotaMemberIsGroupOwner(groupId);
            }
            if (amounts[i] == 0) {
                revert IGroupActionJoinErrors.ZeroQuotaAmount(memberId);
            }
            IMemberNFT(protocol.memberNFTAddress).ownerOf(memberId);

            // Load-bearing: before a recipient can establish its first hop, a non-owner Provider
            // must already have a permanent hop in this group. This orders every edge's endpoints.
            IGroupMemberRelation relation = IGroupMemberRelation(protocol.groupMemberRelationAddress);
            if (
                providerId != groupId && !relation.hasRelation(groupId, memberId)
                    && !relation.hasRelation(groupId, providerId)
            ) {
                revert IGroupActionJoinErrors.ProviderNotInGroup(groupId, providerId, memberId);
            }

            _addProviderQuota(self, quotaTokenAddress, groupId, providerId, memberId, amounts[i]);
            totalAmount += amounts[i];
        }
        _pullToken(IERC20(quotaTokenAddress), totalAmount);
    }

    function _addProviderQuota(
        GroupActionStorage.Layout storage self,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256 memberId,
        uint256 amount
    ) private {
        GroupActionStorage.ProviderQuotaState storage quota =
            self.providerQuotas[quotaTokenAddress][groupId][providerId][memberId];
        if (quota.quotaAmount == 0) {
            _indexQuota(self.quotaIndexByMemberId[memberId], quotaTokenAddress, groupId, providerId);
            _indexQuota(self.quotaIndexByProviderId[providerId], quotaTokenAddress, groupId, memberId);
        }
        quota.quotaAmount += amount;
        emit IGroupActionJoinEvents.ProviderQuotaAdded({
            quotaTokenAddress: quotaTokenAddress,
            groupId: groupId,
            memberId: memberId,
            providerId: providerId,
            amount: amount,
            quotaAmount: quota.quotaAmount
        });
    }

    function _indexQuota(
        GroupActionStorage.QuotaIndexState storage index,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 counterpartyId
    ) private {
        Uint256Set.Storage storage counterpartyIds =
            index.counterpartyIdsByQuotaTokenAddressByGroupId[quotaTokenAddress][groupId];
        counterpartyIds.add(counterpartyId);
        if (counterpartyIds.count() == 1) {
            Uint256Set.Storage storage groupIds = index.groupIdsByQuotaTokenAddress[quotaTokenAddress];
            groupIds.add(groupId);
            if (groupIds.count() == 1) {
                index.quotaTokenAddresses.add(quotaTokenAddress);
            }
        }
    }

    function _deleteQuotaRecord(
        GroupActionStorage.Layout storage self,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256 memberId
    ) private {
        delete self.providerQuotas[quotaTokenAddress][groupId][providerId][memberId];
        _unindexQuota(self.quotaIndexByMemberId[memberId], quotaTokenAddress, groupId, providerId);
        _unindexQuota(self.quotaIndexByProviderId[providerId], quotaTokenAddress, groupId, memberId);
    }

    function _unindexQuota(
        GroupActionStorage.QuotaIndexState storage index,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 counterpartyId
    ) private {
        Uint256Set.Storage storage counterpartyIds =
            index.counterpartyIdsByQuotaTokenAddressByGroupId[quotaTokenAddress][groupId];
        counterpartyIds.remove(counterpartyId);
        if (counterpartyIds.count() == 0) {
            Uint256Set.Storage storage groupIds = index.groupIdsByQuotaTokenAddress[quotaTokenAddress];
            groupIds.remove(groupId);
            if (groupIds.count() == 0) {
                index.quotaTokenAddresses.remove(quotaTokenAddress);
            }
        }
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function removeProviderQuotas(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata memberIds
    ) external onlyMemberOwner(protocol, providerId) {
        if (groupId == 0) {
            revert IGroupActionJoinErrors.ZeroGroupId();
        }
        GroupActionManager.groupOwnerOrRevert(protocol, groupId);
        if (memberIds.length == 0) {
            return;
        }

        // Before the first join round every quota is unused, so no round history is written.
        uint256 round = ActionRoundAxis.joinRound(protocol.phaseAddress);
        QuotaRemoval[] memory removals = new QuotaRemoval[](memberIds.length);
        uint256 totalRefundAmount = 0;
        for (uint256 i = 0; i < memberIds.length; ++i) {
            removals[i] = _removeProviderQuota(self, quotaTokenAddress, round, groupId, providerId, memberIds[i]);
            totalRefundAmount += removals[i].refundAmount;
        }
        // Publish all membership changes before transferring the batch refund.
        for (uint256 i = 0; i < memberIds.length; ++i) {
            QuotaRemoval memory removal = removals[i];
            if (removal.membershipEnds) {
                _clearMembership(self, removal.tokenAddress, round, removal.actionId, groupId, memberIds[i]);
            }
        }
        _pushToken(IERC20(quotaTokenAddress), totalRefundAmount);
        for (uint256 i = 0; i < memberIds.length; ++i) {
            QuotaRemoval memory removal = removals[i];
            if (removal.membershipEnds) {
                _emitGroupActionExited(removal.tokenAddress, round, removal.actionId, groupId, memberIds[i]);
            }
        }
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _removeProviderQuota(
        GroupActionStorage.Layout storage self,
        address quotaTokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256 memberId
    ) private returns (QuotaRemoval memory removal) {
        GroupActionStorage.ProviderQuotaState storage quota =
            self.providerQuotas[quotaTokenAddress][groupId][providerId][memberId];
        removal.refundAmount = quota.quotaAmount;
        if (removal.refundAmount == 0) {
            revert IGroupActionJoinErrors.QuotaNotGranted(groupId, providerId, memberId);
        }
        if (quota.boundTokenAddress != address(0)) {
            address tokenAddress = quota.boundTokenAddress;
            uint256 actionId = quota.boundActionId;
            uint256 usedAmount = _clearProviderAmount(self, tokenAddress, round, actionId, groupId, memberId);
            removal.tokenAddress = tokenAddress;
            removal.actionId = actionId;
            removal.membershipEnds = self.ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue() == 0;
            emit IGroupActionJoinEvents.GroupActionWithdrawn({
                tokenAddress: tokenAddress,
                actionId: actionId,
                memberId: memberId,
                round: round,
                groupId: groupId,
                providerId: providerId,
                amount: usedAmount
            });
        }
        _deleteQuotaRecord(self, quotaTokenAddress, groupId, providerId, memberId);
        emit IGroupActionJoinEvents.ProviderQuotaRemoved({
            quotaTokenAddress: quotaTokenAddress,
            groupId: groupId,
            memberId: memberId,
            providerId: providerId,
            amount: removal.refundAmount,
            quotaAmount: 0
        });
    }

    function _usedAmount(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.ProviderQuotaState storage quota,
        uint256 memberId
    ) private view returns (uint256) {
        if (quota.boundTokenAddress == address(0)) {
            return 0;
        }
        return self.providerAmountHistoryByMemberId[quota.boundTokenAddress][quota.boundActionId][memberId]
            .latestValue();
    }

    function providerQuota(
        GroupActionStorage.Layout storage self,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256 memberId
    ) public view returns (ProviderQuotaInfo memory quota) {
        GroupActionStorage.ProviderQuotaState storage quotaState =
            self.providerQuotas[quotaTokenAddress][groupId][providerId][memberId];
        uint256 usedAmount = _usedAmount(self, quotaState, memberId);
        quota = ProviderQuotaInfo({
            memberId: memberId,
            groupId: groupId,
            providerId: providerId,
            quotaTokenAddress: quotaTokenAddress,
            quotaAmount: quotaState.quotaAmount,
            usedAmount: usedAmount,
            unusedAmount: quotaState.quotaAmount - usedAmount,
            boundTokenAddress: quotaState.boundTokenAddress,
            boundActionId: quotaState.boundActionId
        });
    }

    function quotaTokenAddressesByMemberId(
        GroupActionStorage.Layout storage self,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (address[] memory quotaTokenAddresses, uint256 totalCount) {
        return self.quotaIndexByMemberId[memberId].quotaTokenAddresses.values(offset, limit, reverse);
    }

    function quotaGroupIdsByMemberId(
        GroupActionStorage.Layout storage self,
        uint256 memberId,
        address quotaTokenAddress,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return self.quotaIndexByMemberId[memberId].groupIdsByQuotaTokenAddress[quotaTokenAddress].values(offset, limit, reverse);
    }

    function providerQuotasByMemberId(
        GroupActionStorage.Layout storage self,
        uint256 memberId,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (ProviderQuotaInfo[] memory quotas, uint256 totalCount) {
        uint256[] memory providerIds;
        (providerIds, totalCount) =
            self.quotaIndexByMemberId[memberId].counterpartyIdsByQuotaTokenAddressByGroupId[quotaTokenAddress][groupId]
                .values(offset, limit, reverse);
        quotas = new ProviderQuotaInfo[](providerIds.length);
        for (uint256 i = 0; i < providerIds.length; ++i) {
            quotas[i] = providerQuota(self, quotaTokenAddress, groupId, providerIds[i], memberId);
        }
    }

    function quotaTokenAddressesByProviderId(
        GroupActionStorage.Layout storage self,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (address[] memory quotaTokenAddresses, uint256 totalCount) {
        return self.quotaIndexByProviderId[providerId].quotaTokenAddresses.values(offset, limit, reverse);
    }

    function quotaGroupIdsByProviderId(
        GroupActionStorage.Layout storage self,
        uint256 providerId,
        address quotaTokenAddress,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return self.quotaIndexByProviderId[providerId].groupIdsByQuotaTokenAddress[quotaTokenAddress].values(offset, limit, reverse);
    }

    function providerQuotasByProviderId(
        GroupActionStorage.Layout storage self,
        uint256 providerId,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (ProviderQuotaInfo[] memory quotas, uint256 totalCount) {
        uint256[] memory memberIds;
        (memberIds, totalCount) =
            self.quotaIndexByProviderId[providerId].counterpartyIdsByQuotaTokenAddressByGroupId[quotaTokenAddress][groupId]
                .values(offset, limit, reverse);
        quotas = new ProviderQuotaInfo[](memberIds.length);
        for (uint256 i = 0; i < memberIds.length; ++i) {
            quotas[i] = providerQuota(self, quotaTokenAddress, groupId, providerId, memberIds[i]);
        }
    }

    function groupIdsWithAttributionByProviderId(
        GroupActionStorage.Layout storage,
        GroupActionStorage.Protocol memory protocol,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return IGroupMemberRelation(protocol.groupMemberRelationAddress).groupIdsWithChildrenByParentId(
            providerId, offset, limit, reverse
        );
    }

    function memberIdsWithAttributionByProviderIdByGroupId(
        GroupActionStorage.Layout storage,
        GroupActionStorage.Protocol memory protocol,
        uint256 providerId,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (
            uint256[] memory memberIds,
            uint256[] memory phases,
            uint256 totalCount
        )
    {
        return IGroupMemberRelation(protocol.groupMemberRelationAddress).memberIdsByParentId(
            groupId, providerId, offset, limit, reverse
        );
    }

    function joinedGroupIds(
        GroupActionStorage.Layout storage self,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return self.joinedGroupIds.values(offset, limit, reverse);
    }

    function joinedGroupIdsByMemberId(
        GroupActionStorage.Layout storage self,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return self.joinedGroupIdsByMemberId[memberId].values(offset, limit, reverse);
    }

    function joinedTokenAddressesByGroupIdByMemberId(
        GroupActionStorage.Layout storage self,
        uint256 groupId,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (address[] memory tokenAddresses, uint256 totalCount) {
        return self.joinedTokenAddressesByGroupIdByMemberId[groupId][memberId].values(offset, limit, reverse);
    }

    function joinedMemberIds(
        GroupActionStorage.Layout storage self,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory memberIds, uint256 totalCount) {
        return self.joinedMemberIds.values(offset, limit, reverse);
    }

    function joinedMemberIdsByGroupId(
        GroupActionStorage.Layout storage self,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory memberIds, uint256 totalCount) {
        return self.joinedMemberIdsByGroupId[groupId].values(offset, limit, reverse);
    }

    function _clearProviderAmount(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId
    ) private returns (uint256 amount) {
        amount = self.providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();
        self.providerIdHistoryByMemberId[tokenAddress][actionId][memberId].record(round, 0);
        self.providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].record(round, 0);
        self.joinedAmountHistoryByGroupId[tokenAddress][actionId][groupId].decrease(round, amount);
        self.joinedAmountHistoryByActionId[tokenAddress][actionId].decrease(round, amount);
    }

    function _checkJoinConstraints(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 amount,
        uint256 providerId
    ) internal view {
        if (!IGroupManager(protocol.groupManagerAddress).isGroupActive(tokenAddress, actionId, groupId)) {
            revert IGroupManagerErrors.GroupNotActive(groupId);
        }

        uint256 sourceAmountAfter = providerId == 0
            ? self.ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue() + amount
            : self.providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue()
                + amount;
        uint256 minimum = self.minJoinAmountByActionId[tokenAddress][actionId];
        if (sourceAmountAfter < minimum) {
            revert IGroupActionJoinErrors.BelowMinJoinAmount(sourceAmountAfter, minimum);
        }

        uint256 newTotal = self.ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue()
            + self.providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue() + amount;

        uint256 actionMaxJoinAmount = GroupActionManager._maxJoinAmount(self, protocol, tokenAddress, actionId);
        if (newTotal > actionMaxJoinAmount) {
            revert IGroupActionJoinErrors.ActionMaxJoinAmountExceeded(memberId, newTotal, actionMaxJoinAmount);
        }
    }

    function _registerMembership(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId
    ) internal {
        self.joinedRoundHistoryByMemberId[tokenAddress][actionId][memberId].record(round, round);
        self.groupIdHistoryByMemberId[tokenAddress][actionId][memberId].record(round, groupId);
        self.participationIndexes.add(tokenAddress, round, actionId, memberId);
        self.memberIdsByGroupId[tokenAddress][actionId][groupId].add(round, memberId);
        if (self.groupIdsByRound[tokenAddress][actionId].add(round, groupId)) {
            self.joinedActionIdsByGroupId[tokenAddress][groupId].add(round, actionId);
        }

        uint256 membershipCount = ++self.membershipCountByGroupIdByMemberId[groupId][memberId];
        if (membershipCount == 1) {
            self.joinedMemberIdsByGroupId[groupId].add(memberId);
            self.joinedGroupIdsByMemberId[memberId].add(groupId);
            self.joinedMemberIds.add(memberId);
            self.joinedGroupIds.add(groupId);
        }
        uint256 tokenCount = ++self.membershipCountByTokenAddress[groupId][memberId][tokenAddress];
        if (tokenCount == 1) {
            self.joinedTokenAddressesByGroupIdByMemberId[groupId][memberId].add(tokenAddress);
        }
    }

    function _applyVerificationInfos(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId,
        string[] calldata verificationValues,
        bool isFirstJoin
    ) internal {
        string[] storage keys = self.verificationKeysByActionId[tokenAddress][actionId];
        if (!isFirstJoin && verificationValues.length == 0) {
            return;
        }
        if (verificationValues.length > GroupActionStorage.MAX_VERIFICATION_ENTRIES) {
            revert IGroupActionJoinErrors.TooManyVerificationValues(
                verificationValues.length, GroupActionStorage.MAX_VERIFICATION_ENTRIES
            );
        }
        if (verificationValues.length != keys.length) {
            revert IGroupActionExecutorErrors.VerificationInfoLengthMismatch(keys.length, verificationValues.length);
        }
        for (uint256 i = 0; i < verificationValues.length; i++) {
            uint256 valueLength = bytes(verificationValues[i]).length;
            if (valueLength > GroupActionStorage.MAX_VERIFICATION_TEXT_BYTES) {
                // forge-lint: disable-next-item(require-revert-in-loop)
                revert IGroupActionJoinErrors.VerificationValueTooLong(
                    i, valueLength, GroupActionStorage.MAX_VERIFICATION_TEXT_BYTES
                );
            }
            self.verificationValueHistory[tokenAddress][actionId][memberId][i].record(round, verificationValues[i]);
        }
    }

    function _increaseAmount(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 amount,
        uint256 providerId
    ) internal {
        if (providerId == 0) {
            self.ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].increase(round, amount);
        } else {
            uint256 usedAmount = self.providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();
            _checkProviderSource(self, tokenAddress, actionId, groupId, memberId, providerId, amount, usedAmount);
            if (usedAmount == 0) {
                _bindProviderQuota(self, tokenAddress, round, actionId, groupId, memberId, providerId);
            }
            self.providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].increase(round, amount);
        }

        self.joinedAmountHistoryByGroupId[tokenAddress][actionId][groupId].increase(round, amount);
        self.joinedAmountHistoryByActionId[tokenAddress][actionId].increase(round, amount);
    }

    function _checkProviderSource(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 providerId,
        uint256 amount,
        uint256 usedAmount
    ) private view {
        uint256 existingProviderId = self.providerIdHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();
        if (existingProviderId != 0 && existingProviderId != providerId) {
            revert IGroupActionJoinErrors.ProviderSourceConflict(memberId, existingProviderId, providerId);
        }
        address joinTokenAddress = self.joinTokenAddressByActionId[tokenAddress][actionId];
        GroupActionStorage.ProviderQuotaState storage quota =
            self.providerQuotas[joinTokenAddress][groupId][providerId][memberId];
        if (
            quota.boundTokenAddress != address(0)
                && (quota.boundTokenAddress != tokenAddress || quota.boundActionId != actionId)
        ) {
            revert IGroupActionJoinErrors.ProviderQuotaInUse(providerId, quota.boundTokenAddress, quota.boundActionId);
        }
        uint256 available = quota.quotaAmount - usedAmount;
        if (amount > available) {
            revert IGroupActionJoinErrors.InsufficientProviderQuota(providerId, memberId, amount, available);
        }
    }

    function _bindProviderQuota(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 providerId
    ) private {
        address joinTokenAddress = self.joinTokenAddressByActionId[tokenAddress][actionId];
        GroupActionStorage.ProviderQuotaState storage quota =
            self.providerQuotas[joinTokenAddress][groupId][providerId][memberId];
        quota.boundTokenAddress = tokenAddress;
        quota.boundActionId = actionId;
        self.providerIdHistoryByMemberId[tokenAddress][actionId][memberId].record(round, providerId);
    }

    function _withdrawOwnAmount(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 ownAmount,
        uint256 amount
    ) internal returns (bool membershipCleared) {
        uint256 ownAmountAfter = ownAmount - amount;
        if (ownAmountAfter != 0) {
            uint256 minimum = self.minJoinAmountByActionId[tokenAddress][actionId];
            if (ownAmountAfter < minimum) {
                revert IGroupActionJoinErrors.WithdrawBelowMinJoinAmount(ownAmountAfter, minimum);
            }
        }
        self.ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].record(round, ownAmountAfter);
        self.joinedAmountHistoryByGroupId[tokenAddress][actionId][groupId].decrease(round, amount);
        self.joinedAmountHistoryByActionId[tokenAddress][actionId].decrease(round, amount);

        // Load-bearing: refund-token views may run during _pushJoinToken, so a fully zero own branch
        // must publish cleared action and group relations before the external transfer.
        if (
            ownAmountAfter == 0
                && self.providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue() == 0
        ) {
            _clearMembership(self, tokenAddress, round, actionId, groupId, memberId);
            membershipCleared = true;
        }
        _pushJoinToken(self, tokenAddress, actionId, amount);

        emit IGroupActionJoinEvents.GroupActionWithdrawn({
            tokenAddress: tokenAddress,
            actionId: actionId,
            memberId: memberId,
            round: round,
            groupId: groupId,
            providerId: 0,
            amount: amount
        });
    }

    function _clearMembership(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId
    ) internal {
        self.joinedRoundHistoryByMemberId[tokenAddress][actionId][memberId].record(round, 0);
        self.groupIdHistoryByMemberId[tokenAddress][actionId][memberId].record(round, 0);
        self.participationIndexes.remove(tokenAddress, round, actionId, memberId);
        self.memberIdsByGroupId[tokenAddress][actionId][groupId].remove(round, memberId);
        if (self.memberIdsByGroupId[tokenAddress][actionId][groupId].count() == 0) {
            self.groupIdsByRound[tokenAddress][actionId].remove(round, groupId);
            self.joinedActionIdsByGroupId[tokenAddress][groupId].remove(round, actionId);
        }

        uint256 membershipCount = --self.membershipCountByGroupIdByMemberId[groupId][memberId];
        if (membershipCount == 0) {
            self.joinedMemberIdsByGroupId[groupId].remove(memberId);
            self.joinedGroupIdsByMemberId[memberId].remove(groupId);
            if (self.joinedMemberIdsByGroupId[groupId].count() == 0) {
                self.joinedGroupIds.remove(groupId);
            }
            if (self.joinedGroupIdsByMemberId[memberId].count() == 0) {
                self.joinedMemberIds.remove(memberId);
            }
        }
        uint256 tokenCount = --self.membershipCountByTokenAddress[groupId][memberId][tokenAddress];
        if (tokenCount == 0) {
            self.joinedTokenAddressesByGroupIdByMemberId[groupId][memberId].remove(tokenAddress);
        }
    }

    function _emitGroupActionExited(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId
    ) private {
        emit IGroupActionJoinEvents.GroupActionExited({
            tokenAddress: tokenAddress,
            actionId: actionId,
            memberId: memberId,
            round: round,
            groupId: groupId
        });
    }
}
