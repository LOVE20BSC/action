// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupActionStorage} from "./GroupActionStorage.sol";
import {ActionRoundAxis} from "./ActionRoundAxis.sol";
import {GroupActionManager} from "./GroupActionManager.sol";
import {ParticipationIndexes} from "./ParticipationIndexes.sol";
import {IGroupActionExecutorErrors} from "./interfaces/IGroupActionExecutor.sol";
import {IGroupActionJoinEvents, IGroupActionJoinErrors, JoinInfo} from "./interfaces/IGroupActionJoin.sol";
import {IGroupActionManagerErrors} from "./interfaces/IGroupActionManager.sol";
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

library GroupActionJoin {
    using AddressSet for AddressSet.Storage;
    using ParticipationIndexes for ParticipationIndexes.Storage;
    using RoundHistoryUint256 for RoundHistoryUint256.History;
    using RoundHistoryUint256Set for RoundHistoryUint256Set.Storage;
    using RoundHistoryString for RoundHistoryString.History;
    using SafeERC20 for IERC20;
    using Uint256Set for Uint256Set.Storage;

    modifier onlyMemberOwner(
        GroupActionStorage.Layout storage self,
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
    ) external onlyMemberOwner(self, protocol, memberId) {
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
        uint256 createdRound = self.createdRoundByActionId[tokenAddress][actionId];
        if (createdRound == 0) {
            revert IActionExecutorErrors.ActionNotCreated(tokenAddress, actionId);
        }
        uint256 currentPhase = IPhase(protocol.phaseAddress).currentPhase();
        if (currentPhase <= createdRound) {
            revert IGroupActionJoinErrors.JoinNotOpen(tokenAddress, actionId, currentPhase, createdRound);
        }
        GroupActionManager.groupOwnerOrRevert(protocol, groupId);

        uint256 joinedGroupId = self.groupHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();
        if (joinedGroupId != 0 && joinedGroupId != groupId) {
            revert IGroupActionJoinErrors.AlreadyInOtherGroup(memberId, joinedGroupId, groupId);
        }

        _checkGroupConstraints(self, protocol, tokenAddress, actionId, groupId, memberId, amount, joinedGroupId == 0);

        uint256 round = ActionRoundAxis.currentJoinRound(protocol.phaseAddress);

        if (memberId == groupId && providerId != 0) {
            revert IGroupActionJoinErrors.GroupOwnerExternalQuotaRejected(groupId, providerId);
        }
        if (joinedGroupId == 0) {
            _registerMembership(self, tokenAddress, round, actionId, groupId, memberId);
        }
        _applyVerificationInfos(self, tokenAddress, round, actionId, memberId, verificationValues, joinedGroupId == 0);
        _increaseAmount(self, tokenAddress, round, actionId, groupId, memberId, amount, providerId);

        // Load-bearing: the raw first hop is permanent across actions and tokens, and is zero until the first join.
        GroupActionStorage.ProviderAttribution storage attribution = self.providerAttribution[groupId][memberId];
        if (attribution.providerId == 0) {
            attribution.providerId = providerId == 0 ? groupId : providerId;
            attribution.joinedRound = round;
            // Load-bearing: mirrors a write-once record, so the reverse index only ever grows — no exit,
            // withdrawal or re-join removes an entry, and its order stays insertion order.
            _indexAttribution(self, groupId, memberId);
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
        uint256 balanceBefore = joinToken.balanceOf(address(this));
        joinToken.safeTransferFrom(msg.sender, address(this), amount);
        uint256 received = joinToken.balanceOf(address(this)) - balanceBefore;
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
        uint256 balanceBefore = joinToken.balanceOf(msg.sender);
        joinToken.safeTransfer(msg.sender, amount);
        uint256 received = joinToken.balanceOf(msg.sender) - balanceBefore;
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
    ) external onlyMemberOwner(self, protocol, memberId) {
        if (amount == 0) {
            revert IGroupActionJoinErrors.ZeroParticipationAmount();
        }

        uint256 round = ActionRoundAxis.currentJoinRound(protocol.phaseAddress);
        uint256 ownAmount = self.ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();
        if (amount > ownAmount) {
            revert IGroupActionJoinErrors.WithdrawAmountExceeded(amount, ownAmount);
        }
        uint256 groupId = self.groupHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();

        if (
            _withdrawOwnAmount(self, tokenAddress, round, actionId, groupId, memberId, ownAmount, amount)
        ) {
            _emitGroupActionExited(tokenAddress, round, actionId, groupId, memberId);
        }
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function withdrawProviderQuota(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 providerId,
        uint256 amount
    ) external onlyMemberOwner(self, protocol, providerId) {
        if (amount == 0) {
            revert IGroupActionJoinErrors.ZeroQuotaAmount(memberId);
        }
        if (groupId == 0) {
            revert IGroupActionJoinErrors.ZeroGroupId();
        }
        GroupActionManager.groupOwnerOrRevert(protocol, groupId);
        _withdrawProviderQuota(self, tokenAddress, actionId, groupId, memberId, providerId, amount);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function exit(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 memberId
    ) external onlyMemberOwner(self, protocol, memberId) {
        uint256 round = ActionRoundAxis.currentJoinRound(protocol.phaseAddress);
        uint256 groupId = self.groupHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();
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
            _restoreProviders(self, tokenAddress, round, actionId, groupId, memberId);
            _clearMembership(self, tokenAddress, round, actionId, groupId, memberId);
        }
        _emitGroupActionExited(tokenAddress, round, actionId, groupId, memberId);
    }

    function _restoreProviders(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId
    ) private {
        uint256 providerCount = self.providerIdsByMemberId[tokenAddress][actionId][memberId].count();
        if (providerCount == 0) {
            return;
        }

        (uint256[] memory providerIds, ) =
            self.providerIdsByMemberId[tokenAddress][actionId][memberId].values(0, providerCount, false);
        for (uint256 i = 0; i < providerIds.length; i++) {
            uint256 invested =
                self.providerAmountByMemberIdByProviderId[tokenAddress][actionId][memberId][providerIds[i]].latestValue();
            if (invested == 0) {
                continue;
            }
            _decreaseProviderAmount(self, tokenAddress, round, actionId, groupId, memberId, providerIds[i], invested);

            emit IGroupActionJoinEvents.ProviderQuotaRestored({
                tokenAddress: tokenAddress,
                actionId: actionId,
                groupId: groupId,
                providerId: providerIds[i],
                memberId: memberId,
                amount: invested
            });
        }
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
        info.groupId = self.groupHistoryByMemberId[tokenAddress][actionId][memberId].value(round);
    }

    function joinedAmountByGroupId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (uint256) {
        return self.joinedAmountByGroupId[tokenAddress][actionId][groupId].value(round);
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
        return self.joinedAmountByActionId[tokenAddress][actionId].value(round);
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
    function addProviderQuota(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata memberIds,
        uint256[] calldata amounts
    ) external onlyMemberOwner(self, protocol, providerId) {
        _addProviderQuota(self, protocol, tokenAddress, actionId, groupId, providerId, memberIds, amounts);
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _addProviderQuota(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata memberIds,
        uint256[] calldata amounts
    ) private {
        if (groupId == 0) {
            revert IGroupActionJoinErrors.ZeroGroupId();
        }
        GroupActionManager.groupOwnerOrRevert(protocol, groupId);
        if (!self.groupState[tokenAddress][actionId][groupId].active) {
            revert IGroupActionManagerErrors.GroupNotActive(groupId);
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
            if (
                providerId != groupId && self.providerAttribution[groupId][memberId].providerId == 0
                    && self.providerAttribution[groupId][providerId].providerId == 0
            ) {
                revert IGroupActionJoinErrors.ProviderNotInGroup(groupId, providerId, actionId);
            }

            uint256 quotaTotal = self.quotaAmountByGroupIdByProviderIdByMemberId[tokenAddress][actionId][groupId][providerId][memberId] + amounts[i];
            self.quotaAmountByGroupIdByProviderIdByMemberId[tokenAddress][actionId][groupId][providerId][memberId] = quotaTotal;
            _addQuotaIndex(self, tokenAddress, actionId, groupId, providerId, memberId);
            totalAmount += amounts[i];

            emit IGroupActionJoinEvents.ProviderQuotaAdded({
                tokenAddress: tokenAddress,
                actionId: actionId,
                groupId: groupId,
                providerId: providerId,
                memberId: memberId,
                amount: amounts[i],
                quotaTotal: quotaTotal
            });
        }

        _pullJoinToken(self, tokenAddress, actionId, totalAmount);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function removeProviderQuota(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata memberIds
    ) external onlyMemberOwner(self, protocol, providerId) {
        if (groupId == 0) {
            revert IGroupActionJoinErrors.ZeroGroupId();
        }
        GroupActionManager.groupOwnerOrRevert(protocol, groupId);
        if (memberIds.length == 0) {
            return;
        }

        uint256 round = ActionRoundAxis.currentJoinRound(protocol.phaseAddress);
        _removeProviderQuota(self, tokenAddress, round, actionId, groupId, providerId, memberIds);
    }

    function _removeProviderQuota(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata memberIds
    ) private {
        uint256[] memory exitedMemberIds = new uint256[](memberIds.length);
        uint256 exitedCount = 0;
        uint256 totalRefund = 0;
        for (uint256 i = 0; i < memberIds.length; i++) {
            uint256 memberId = memberIds[i];
            (uint256 refundable, bool membershipEnds) =
                _revokeQuota(self, tokenAddress, round, actionId, groupId, providerId, memberId);
            totalRefund += refundable;
            if (membershipEnds) {
                exitedMemberIds[exitedCount] = memberId;
                exitedCount++;
            }
        }

        for (uint256 i = 0; i < exitedCount; i++) {
            _clearMembership(self, tokenAddress, round, actionId, groupId, exitedMemberIds[i]);
        }

        _pushJoinToken(self, tokenAddress, actionId, totalRefund);

        for (uint256 i = 0; i < exitedCount; i++) {
            _emitGroupActionExited(tokenAddress, round, actionId, groupId, exitedMemberIds[i]);
        }
    }

    function _revokeQuota(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 memberId
    ) private returns (uint256 refundable, bool membershipEnds) {
        uint256 used;
        (refundable, used) = _removeQuota(self, tokenAddress, round, actionId, groupId, providerId, memberId);

        if (used != 0) {
            emit IGroupActionJoinEvents.GroupActionWithdrawn({
                tokenAddress: tokenAddress,
                actionId: actionId,
                memberId: memberId,
                round: round,
                groupId: groupId,
                providerId: providerId,
                amount: used
            });
        }

        emit IGroupActionJoinEvents.ProviderQuotaRemoved({
            tokenAddress: tokenAddress,
            actionId: actionId,
            groupId: groupId,
            providerId: providerId,
            memberId: memberId,
            amount: refundable,
            quotaTotal: 0
        });

        if (
            used != 0 && self.ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue() == 0
                && self.providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue() == 0
        ) {
            membershipEnds = true;
        }
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _removeQuota(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 memberId
    ) private returns (uint256 refundable, uint256 used) {
        refundable = self.quotaAmountByGroupIdByProviderIdByMemberId[tokenAddress][actionId][groupId][providerId][memberId];
        if (refundable == 0) {
            revert IGroupActionJoinErrors.QuotaNotGranted(groupId, providerId, memberId);
        }
        used = _quotaUsedAt(self, tokenAddress, actionId, groupId, providerId, memberId);
        if (used != 0) {
            _decreaseProviderAmount(self, tokenAddress, round, actionId, groupId, memberId, providerId, used);
        }
        self.quotaAmountByGroupIdByProviderIdByMemberId[tokenAddress][actionId][groupId][providerId][memberId] = 0;
        _removeQuotaIndex(self, tokenAddress, actionId, groupId, providerId, memberId);
    }

    function providerQuotas(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (
            uint256[] memory memberIds,
            uint256[] memory quotaAmounts,
            uint256[] memory usedAmounts,
            uint256 totalCount
        )
    {
        Uint256Set.Storage storage quotaSet = self.quotaMemberIdsByGroupIdByProviderId[tokenAddress][actionId][groupId][providerId];
        (memberIds, totalCount) = quotaSet.values(offset, limit, reverse);
        quotaAmounts = new uint256[](memberIds.length);
        usedAmounts = new uint256[](memberIds.length);
        for (uint256 i = 0; i < memberIds.length; i++) {
            quotaAmounts[i] = self.quotaAmountByGroupIdByProviderIdByMemberId[tokenAddress][actionId][groupId][providerId][memberIds[i]];
            usedAmounts[i] = _quotaUsedAt(self, tokenAddress, actionId, groupId, providerId, memberIds[i]);
        }
    }

    function groupIdsWithQuotaByProviderId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return self.quotaGroupIdsByProviderId[tokenAddress][providerId].values(offset, limit, reverse);
    }

    function actionIdsWithQuotaByProviderIdByGroupId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 providerId,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        return self.quotaActionIdsByProviderIdByGroupId[tokenAddress][providerId][groupId]
            .values(offset, limit, reverse);
    }

    function groupIdsWithAttributionByProviderId(
        GroupActionStorage.Layout storage self,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return self.attributedGroupIdsByProviderId[providerId].values(offset, limit, reverse);
    }

    function memberIdsWithAttributionByProviderIdByGroupId(
        GroupActionStorage.Layout storage self,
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
            uint256[] memory joinedRounds,
            uint256 totalCount
        )
    {
        (memberIds, totalCount) =
            self.attributedMemberIdsByProviderIdByGroupId[providerId][groupId].values(offset, limit, reverse);
        joinedRounds = new uint256[](memberIds.length);
        for (uint256 i = 0; i < memberIds.length; i++) {
            joinedRounds[i] = self.providerAttribution[groupId][memberIds[i]].joinedRound;
        }
    }

    // Invested amounts are tracked without a group, while grants are per group: a member who
    // left a group (their investment restored) and now uses the same provider elsewhere must
    // not report that usage against the old group's grant.
    function _quotaUsedAt(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 memberId
    ) private view returns (uint256) {
        if (self.groupHistoryByMemberId[tokenAddress][actionId][memberId].latestValue() != groupId) {
            return 0;
        }
        return self.providerAmountByMemberIdByProviderId[tokenAddress][actionId][memberId][providerId].latestValue();
    }

    function providerAmountsByMemberId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (
            uint256[] memory providerIds,
            uint256[] memory amounts,
            uint256 totalCount
        )
    {
        (providerIds, totalCount) =
            _providerIds(self, tokenAddress, round, actionId, memberId, offset, limit, reverse);
        amounts = new uint256[](providerIds.length);
        for (uint256 i = 0; i < providerIds.length; i++) {
            amounts[i] = _providerAmountAt(self, tokenAddress, round, actionId, memberId, providerIds[i]);
        }
    }

    function _providerIds(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) internal view returns (uint256[] memory providerIds, uint256 total) {
        RoundHistoryUint256Set.Storage storage providerSet = self.providerIdsByMemberId[tokenAddress][actionId][memberId];
        return providerSet.valuesByRound(round, offset, limit, reverse);
    }

    function _providerAmountAt(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId,
        uint256 providerId
    ) internal view returns (uint256) {
        return self.providerAmountByMemberIdByProviderId[tokenAddress][actionId][memberId][providerId].value(round);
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

    function _decreaseProviderAmount(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 providerId,
        uint256 amount
    ) internal {
        uint256 invested = self.providerAmountByMemberIdByProviderId[tokenAddress][actionId][memberId][providerId].latestValue();
        uint256 remaining = invested - amount;
        self.providerAmountByMemberIdByProviderId[tokenAddress][actionId][memberId][providerId].record(round, remaining);
        if (remaining == 0) {
            self.providerIdsByMemberId[tokenAddress][actionId][memberId].remove(round, providerId);
        }
        self.providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].decrease(round, amount);
        self.joinedAmountByGroupId[tokenAddress][actionId][groupId].decrease(round, amount);
        self.joinedAmountByActionId[tokenAddress][actionId].decrease(round, amount);
    }

    function _checkGroupConstraints(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 amount,
        bool isFirstJoin
    ) internal view {
        GroupActionStorage.GroupState storage group = self.groupState[tokenAddress][actionId][groupId];
        if (!group.active) {
            revert IGroupActionManagerErrors.GroupNotActive(groupId);
        }

        uint256 newTotal = self.ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue()
            + self.providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue() + amount;

        if (group.config.maxJoinAmount != 0 && newTotal > group.config.maxJoinAmount) {
            revert IGroupActionJoinErrors.GroupMaxJoinAmountExceeded(memberId, newTotal, group.config.maxJoinAmount);
        }

        if (isFirstJoin) {
            uint256 memberCount = self.memberIdsByGroupId[tokenAddress][actionId][groupId].count();
            if (group.config.maxAccounts != 0 && memberCount >= group.config.maxAccounts) {
                revert IGroupActionJoinErrors.GroupAccountsFull(groupId, memberCount, group.config.maxAccounts);
            }
            if (amount < group.config.minJoinAmount) {
                revert IGroupActionJoinErrors.BelowMinJoinAmount(amount, group.config.minJoinAmount);
            }
        }

        if (group.config.maxCapacity != 0) {
            uint256 groupTotal = self.joinedAmountByGroupId[tokenAddress][actionId][groupId].latestValue();
            uint256 newGroupTotal = groupTotal + amount;
            if (newGroupTotal > group.config.maxCapacity) {
                revert IGroupActionJoinErrors.GroupCapacityExceeded(groupId, newGroupTotal, group.config.maxCapacity);
            }
        }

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
        self.groupHistoryByMemberId[tokenAddress][actionId][memberId].record(round, groupId);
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
            uint256 invested = self.providerAmountByMemberIdByProviderId[tokenAddress][actionId][memberId][providerId].latestValue();
            uint256 available = self.quotaAmountByGroupIdByProviderIdByMemberId[tokenAddress][actionId][groupId][providerId][memberId] - invested;
            if (amount > available) {
                revert IGroupActionJoinErrors.InsufficientProviderQuota(providerId, amount, available);
            }

            if (invested == 0) {
                self.providerIdsByMemberId[tokenAddress][actionId][memberId].add(round, providerId);
            }
            self.providerAmountByMemberIdByProviderId[tokenAddress][actionId][memberId][providerId].increase(round, amount);
            self.providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].increase(round, amount);
        }

        self.joinedAmountByGroupId[tokenAddress][actionId][groupId].increase(round, amount);
        self.joinedAmountByActionId[tokenAddress][actionId].increase(round, amount);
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
        self.ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].record(round, ownAmountAfter);
        self.joinedAmountByGroupId[tokenAddress][actionId][groupId].decrease(round, amount);
        self.joinedAmountByActionId[tokenAddress][actionId].decrease(round, amount);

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
        self.groupHistoryByMemberId[tokenAddress][actionId][memberId].record(round, 0);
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

    function _withdrawProviderQuota(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 providerId,
        uint256 amount
    ) private {
        uint256 quota = self.quotaAmountByGroupIdByProviderIdByMemberId[tokenAddress][actionId][groupId][providerId][memberId];
        uint256 available = quota - _quotaUsedAt(self, tokenAddress, actionId, groupId, providerId, memberId);
        if (amount > available) {
            revert IGroupActionJoinErrors.InsufficientProviderQuota(providerId, amount, available);
        }
        uint256 quotaAfter = quota - amount;
        self.quotaAmountByGroupIdByProviderIdByMemberId[tokenAddress][actionId][groupId][providerId][memberId] = quotaAfter;
        if (quotaAfter == 0) {
            _removeQuotaIndex(self, tokenAddress, actionId, groupId, providerId, memberId);
        }

        _pushJoinToken(self, tokenAddress, actionId, amount);

        emit IGroupActionJoinEvents.ProviderQuotaRemoved({
            tokenAddress: tokenAddress,
            actionId: actionId,
            groupId: groupId,
            providerId: providerId,
            memberId: memberId,
            amount: amount,
            quotaTotal: quotaAfter
        });
    }

    function _removeQuotaIndex(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 memberId
    ) private {
        Uint256Set.Storage storage quotaMembers =
            self.quotaMemberIdsByGroupIdByProviderId[tokenAddress][actionId][groupId][providerId];
        quotaMembers.remove(memberId);
        if (quotaMembers.count() != 0) return;

        Uint256Set.Storage storage quotaActions =
            self.quotaActionIdsByProviderIdByGroupId[tokenAddress][providerId][groupId];
        quotaActions.remove(actionId);
        if (quotaActions.count() == 0) {
            self.quotaGroupIdsByProviderId[tokenAddress][providerId].remove(groupId);
        }
    }

    function _addQuotaIndex(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 memberId
    ) private {
        Uint256Set.Storage storage quotaMembers =
            self.quotaMemberIdsByGroupIdByProviderId[tokenAddress][actionId][groupId][providerId];
        if (!quotaMembers.add(memberId) || quotaMembers.count() != 1) return;

        Uint256Set.Storage storage quotaActions = self.quotaActionIdsByProviderIdByGroupId[tokenAddress][providerId][groupId];
        if (quotaActions.add(actionId) && quotaActions.count() == 1) {
            self.quotaGroupIdsByProviderId[tokenAddress][providerId].add(groupId);
        }
    }

    function _indexAttribution(
        GroupActionStorage.Layout storage self,
        uint256 groupId,
        uint256 memberId
    ) private {
        uint256 providerId = self.providerAttribution[groupId][memberId].providerId;
        if (self.attributedMemberIdsByProviderIdByGroupId[providerId][groupId].add(memberId)) {
            self.attributedGroupIdsByProviderId[providerId].add(groupId);
        }
    }
}
