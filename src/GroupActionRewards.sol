// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupActionStorage} from "./GroupActionStorage.sol";
import {GroupActionRoundAxis} from "./GroupActionRoundAxis.sol";
import {ProposalReward} from "./ProposalReward.sol";
import {RewardRoundWindow} from "./RewardRoundWindow.sol";
import {IGroupActionExecutorEvents} from "./interfaces/IGroupActionExecutor.sol";
import {IActionExecutorErrors, IActionExecutorEvents} from "./interfaces/IActionExecutor.sol";
import {MemberRewardStatus} from "./interfaces/IMemberRewardExecutor.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Pagination} from "@libs/Pagination.sol";

library GroupActionRewards {
    using GroupActionStorage for GroupActionStorage.Layout;
    using SafeERC20 for IERC20;

    struct ProviderRewardScope {
        address tokenAddress;
        uint256 round;
        uint256 groupId;
        uint256 providerId;
    }

    struct MemberRewardKey {
        address tokenAddress;
        uint256 round;
        uint256 actionId;
        uint256 memberId;
    }

    function providerScoreAtLayer(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 score, uint256 groupFinalScore) {
        if (self.generatedActionReward[tokenAddress][actionId][round] == 0) return (0, 0);
        groupFinalScore = self.finalScoreByGroupId[tokenAddress][actionId][round][groupId];
        score = _providerScore(self, ProviderRewardScope(tokenAddress, round, groupId, providerId), actionId, layer);
    }

    function providerGeneratedActionRewardsByGroupId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId
    ) external view returns (uint256 traceDepth, uint256[] memory rewardsByLayer) {
        traceDepth = self.providerTraceDepthByActionId[tokenAddress][actionId];
        uint256 depth = self.providerScoresByGroupId[tokenAddress][actionId][round][groupId].depth;
        ProviderRewardScope memory scope = ProviderRewardScope(tokenAddress, round, groupId, providerId);
        rewardsByLayer = new uint256[](depth);
        _addProviderRewards(self, scope, actionId, _allLayers(depth), rewardsByLayer);
    }

    function providerGeneratedActionRewardByGroupIdByLayer(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 layer
    ) internal view returns (uint256 attributedRewardAmount) {
        return _providerRewardAtLayer(self, ProviderRewardScope(tokenAddress, round, groupId, providerId), actionId, layer);
    }

    function providerGeneratedActionRewardsByGroupIdByLayers(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata layers
    ) internal view returns (uint256[] memory rewardAmounts) {
        rewardAmounts = new uint256[](layers.length);
        ProviderRewardScope memory scope = ProviderRewardScope(tokenAddress, round, groupId, providerId);
        _addProviderRewards(self, scope, actionId, layers, rewardAmounts);
    }

    function providerIdsWithPositiveScoreByActionIdByGroupId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory providerIds, uint256 totalCount) {
        return Pagination.paginate(
            self.providerIdsByGroupIdByActionId[tokenAddress][round][actionId][groupId], offset, limit, reverse
        );
    }

    function groupIdsWithProviderRewardByProviderId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return Pagination.paginate(
            self.providerGroupIdsByProviderId[tokenAddress][round][providerId], offset, limit, reverse
        );
    }

    function actionIdsWithProviderRewardByGroupIdByProviderId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        return Pagination.paginate(
            self.providerActionIdsByGroupIdByProviderId[tokenAddress][round][providerId][groupId], offset, limit, reverse
        );
    }

    function totalGeneratedActionRewardByGroupId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 groupId
    ) external view returns (uint256 rewardAmount) {
        uint256[] storage actionIds = self.verifiedActionIdsByGroupId[tokenAddress][round][groupId];
        GroupActionStorage.GroupActionRewardStats storage stats = self.groupActionRewardStats[tokenAddress][round][groupId];
        rewardAmount = stats.rewardAmount;
        for (uint256 i = stats.processedActionCount; i < actionIds.length; ++i) {
            rewardAmount += self.generatedActionRewardByGroupId(tokenAddress, round, actionIds[i], groupId);
        }
    }

    function totalProviderGeneratedActionRewardsByGroupId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId
    ) external view returns (uint256[] memory rewardsByLayer) {
        uint256 depth = self.groupActionRewardStats[tokenAddress][round][groupId].depth;
        return _totalProviderRewards(self, ProviderRewardScope(tokenAddress, round, groupId, providerId), _allLayers(depth));
    }

    function totalProviderGeneratedActionRewardsByGroupIdByLayers(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata layers
    ) external view returns (uint256[] memory rewardAmounts) {
        return _totalProviderRewards(self, ProviderRewardScope(tokenAddress, round, groupId, providerId), layers);
    }

    function totalGeneratedActionRewardByProviderIdByLayer(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 attributedRewardAmount) {
        ProviderRewardScope memory scope = ProviderRewardScope(tokenAddress, round, providerId, providerId);
        attributedRewardAmount = _totalProviderRewardAtLayer(self, scope, layer);
        uint256[] storage externalGroupIds = self.providerGroupIdsByProviderId[tokenAddress][round][providerId];
        for (uint256 i = 0; i < externalGroupIds.length; ++i) {
            scope.groupId = externalGroupIds[i];
            attributedRewardAmount += _totalProviderRewardAtLayer(self, scope, layer);
        }
    }

    function totalProviderGeneratedActionRewardByGroupIdByLayer(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 attributedRewardAmount) {
        return _totalProviderRewardAtLayer(self, ProviderRewardScope(tokenAddress, round, groupId, providerId), layer);
    }

    function _totalProviderRewards(
        GroupActionStorage.Layout storage self,
        ProviderRewardScope memory scope,
        uint256[] memory layers
    ) private view returns (uint256[] memory rewardAmounts) {
        rewardAmounts = new uint256[](layers.length);
        if (layers.length == 0) return rewardAmounts;
        GroupActionStorage.ProviderActionRewardStats storage stats =
            self.groupActionRewardStats[scope.tokenAddress][scope.round][scope.groupId].byProviderId[scope.providerId];
        (uint256[] storage actionIds, uint256 start) = _providerRewardActions(self, scope, stats.processedActionCount);
        if (start != 0) {
            for (uint256 i = 0; i < layers.length; ++i) {
                rewardAmounts[i] = _preparedReward(stats, scope, layers[i]);
            }
        }
        for (uint256 i = start; i < actionIds.length; ++i) {
            _addProviderRewards(self, scope, actionIds[i], layers, rewardAmounts);
        }
    }

    function _preparedReward(
        GroupActionStorage.ProviderActionRewardStats storage stats,
        ProviderRewardScope memory scope,
        uint256 layer
    ) private view returns (uint256) {
        uint256 amount = stats.amountByLayer[layer];
        return scope.groupId == scope.providerId ? stats.ownerBaseline - amount : amount;
    }

    function prepareGeneratedGroupActionRewardStats(
        GroupActionStorage.Layout storage self,
        address phaseAddress,
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256 maxActions
    ) external returns (uint256 processedActionCount, uint256 totalActionCount) {
        // Load-bearing: a processed action's recorded reward must be final before it leaves the unprocessed suffix.
        RewardRoundWindow.checkMintRound(round, GroupActionRoundAxis.mintRound(phaseAddress));
        return _prepareRewardStats(self, ProviderRewardScope(tokenAddress, round, groupId, providerId), maxActions);
    }

    function _prepareRewardStats(
        GroupActionStorage.Layout storage self,
        ProviderRewardScope memory scope,
        uint256 maxActions
    ) private returns (uint256 processedActionCount, uint256 totalActionCount) {
        uint256[] storage actionIds = self.verifiedActionIdsByGroupId[scope.tokenAddress][scope.round][scope.groupId];
        totalActionCount = actionIds.length;
        GroupActionStorage.GroupActionRewardStats storage groupStats =
            self.groupActionRewardStats[scope.tokenAddress][scope.round][scope.groupId];
        GroupActionStorage.ProviderActionRewardStats storage providerStats = groupStats.byProviderId[scope.providerId];
        uint256 start = providerStats.processedActionCount;
        processedActionCount = start + Math.min(maxActions, totalActionCount - start);
        if (processedActionCount == start) return (start, totalActionCount);

        uint256 groupReward = 0;
        uint256 ownerBaseline = 0;
        uint256[] memory amounts = new uint256[](groupStats.depth);
        for (uint256 i = start; i < processedActionCount; ++i) {
            uint256 reward = _prepareAction(self, scope, actionIds[i], amounts);
            if (i >= groupStats.processedActionCount) groupReward += reward;
            if (scope.groupId == scope.providerId) ownerBaseline += reward;
        }
        // Load-bearing: the group cursor is the furthest Provider cursor in the same action list.
        if (processedActionCount > groupStats.processedActionCount) {
            groupStats.processedActionCount = processedActionCount;
            groupStats.rewardAmount += groupReward;
        }
        providerStats.processedActionCount = processedActionCount;
        if (ownerBaseline != 0) providerStats.ownerBaseline += ownerBaseline;
        for (uint256 layer = 0; layer < amounts.length; ++layer) {
            if (amounts[layer] != 0) providerStats.amountByLayer[layer] += amounts[layer];
        }
        emit IGroupActionExecutorEvents.GroupActionRewardStatsPrepared({
            tokenAddress: scope.tokenAddress,
            groupId: scope.groupId,
            round: scope.round,
            providerId: scope.providerId,
            processedActionCount: processedActionCount,
            totalActionCount: totalActionCount
        });
    }

    function _prepareAction(
        GroupActionStorage.Layout storage self,
        ProviderRewardScope memory scope,
        uint256 actionId,
        uint256[] memory amounts
    ) private view returns (uint256 groupReward) {
        uint256 reward = self.generatedActionReward[scope.tokenAddress][actionId][scope.round];
        if (reward == 0) return 0;
        uint256 total = self.totalActionFinalScore[scope.tokenAddress][actionId][scope.round];
        uint256 groupScore = self.finalScoreByGroupId[scope.tokenAddress][actionId][scope.round][scope.groupId];
        groupReward = Math.mulDiv(reward, groupScore, total);
        GroupActionStorage.ProviderScores storage scores =
            self.providerScoresByGroupId[scope.tokenAddress][actionId][scope.round][scope.groupId];
        uint256 depth = scores.depth;
        for (uint256 layer = 0; layer < depth; ++layer) {
            if (scope.providerId == scope.groupId) {
                // Subtract after rounding each action. Implicit layers need no entry.
                uint256 ownerScore = groupScore - scores.externalScoreByLayer[layer];
                amounts[layer] += groupReward - Math.mulDiv(reward, ownerScore, total);
            } else {
                amounts[layer] += Math.mulDiv(reward, scores.scoreByProviderIdAtLayer[layer][scope.providerId], total);
            }
        }
    }

    function _providerRewardActions(
        GroupActionStorage.Layout storage self,
        ProviderRewardScope memory scope,
        uint256 processedActionCount
    ) private view returns (uint256[] storage actionIds, uint256 start) {
        actionIds = self.verifiedActionIdsByGroupId[scope.tokenAddress][scope.round][scope.groupId];
        start = processedActionCount;
        // The external Provider index can be smaller than the uncached part of the group list.
        if (scope.providerId != scope.groupId && start != actionIds.length) {
            uint256[] storage providerActionIds =
                self.providerActionIdsByGroupIdByProviderId[scope.tokenAddress][scope.round][scope.providerId][scope.groupId];
            if (providerActionIds.length < actionIds.length - start) return (providerActionIds, 0);
        }
    }

    function _totalProviderRewardAtLayer(
        GroupActionStorage.Layout storage self,
        ProviderRewardScope memory scope,
        uint256 layer
    ) private view returns (uint256 attributedRewardAmount) {
        GroupActionStorage.ProviderActionRewardStats storage stats =
            self.groupActionRewardStats[scope.tokenAddress][scope.round][scope.groupId].byProviderId[scope.providerId];
        (uint256[] storage actionIds, uint256 start) = _providerRewardActions(self, scope, stats.processedActionCount);
        if (start != 0) attributedRewardAmount = _preparedReward(stats, scope, layer);
        for (uint256 i = start; i < actionIds.length; ++i) {
            attributedRewardAmount += _providerRewardAtLayer(self, scope, actionIds[i], layer);
        }
    }

    function _addProviderRewards(
        GroupActionStorage.Layout storage self,
        ProviderRewardScope memory scope,
        uint256 actionId,
        uint256[] memory layers,
        uint256[] memory rewardAmounts
    ) private view {
        uint256 actionReward = self.generatedActionReward[scope.tokenAddress][actionId][scope.round];
        if (actionReward == 0) return;
        uint256 totalScore = self.totalActionFinalScore[scope.tokenAddress][actionId][scope.round];
        for (uint256 i = 0; i < layers.length; ++i) {
            uint256 score = _providerScore(self, scope, actionId, layers[i]);
            if (score != 0) rewardAmounts[i] += Math.mulDiv(actionReward, score, totalScore);
        }
    }

    function _providerRewardAtLayer(
        GroupActionStorage.Layout storage self,
        ProviderRewardScope memory scope,
        uint256 actionId,
        uint256 layer
    ) private view returns (uint256) {
        uint256 score = _providerScore(self, scope, actionId, layer);
        return self.generatedActionRewardFromScore(scope.tokenAddress, scope.round, actionId, score);
    }

    function _providerScore(
        GroupActionStorage.Layout storage self,
        ProviderRewardScope memory scope,
        uint256 actionId,
        uint256 layer
    ) private view returns (uint256) {
        GroupActionStorage.ProviderScores storage scores =
            self.providerScoresByGroupId[scope.tokenAddress][actionId][scope.round][scope.groupId];
        if (scope.providerId == scope.groupId) {
            uint256 groupScore = self.finalScoreByGroupId[scope.tokenAddress][actionId][scope.round][scope.groupId];
            return groupScore - scores.externalScoreByLayer[layer];
        }
        return scores.scoreByProviderIdAtLayer[layer][scope.providerId];
    }

    function _allLayers(uint256 depth) private pure returns (uint256[] memory layers) {
        layers = new uint256[](depth);
        for (uint256 layer = 0; layer < layers.length; ++layer) layers[layer] = layer;
    }

    function actionIdsWithGeneratedActionReward(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        return Pagination.paginate(self.actionIdsWithGeneratedActionReward[tokenAddress][round], offset, limit, reverse);
    }

    function memberReward(
        GroupActionStorage.Layout storage self,
        address mintAddress,
        address phaseAddress,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256 pendingAmount, uint256 mintedAmount, MemberRewardStatus status) {
        return _memberReward(self, mintAddress, phaseAddress, MemberRewardKey(tokenAddress, round, actionId, memberId));
    }

    function _memberReward(
        GroupActionStorage.Layout storage self,
        address mintAddress,
        address phaseAddress,
        MemberRewardKey memory key
    ) private view returns (uint256 pendingAmount, uint256 mintedAmount, MemberRewardStatus status) {
        if (self.memberMinted[key.tokenAddress][key.actionId][key.round][key.memberId]) {
            return (0, self.memberMintedReward[key.tokenAddress][key.actionId][key.round][key.memberId], MemberRewardStatus.Settled);
        }
        {
            uint256 createdRound = self.createdRoundByActionId[key.tokenAddress][key.actionId];
            if (!RewardRoundWindow.isActionCreatedAtRound(key.round, createdRound)) {
                return (0, 0, MemberRewardStatus.Unavailable);
            }
            uint256 mintRound = GroupActionRoundAxis.mintRound(phaseAddress);
            if (!RewardRoundWindow.isMintWindowOpen(key.round, mintRound)) return (0, 0, MemberRewardStatus.Unavailable);
        }
        uint256 totalScore = self.totalActionFinalScore[key.tokenAddress][key.actionId][key.round];
        if (totalScore == 0 || !self.roundVerified[key.tokenAddress][key.actionId][key.round]) {
            return (0, 0, MemberRewardStatus.Unavailable);
        }
        (uint256 score, ) = self.finalScore(key.tokenAddress, key.round, key.actionId, key.memberId);
        if (score == 0) return (0, 0, MemberRewardStatus.Unavailable);

        (uint256 proposalReward,) =
            ProposalReward.settlement(mintAddress, key.tokenAddress, key.round, key.actionId);
        pendingAmount = Math.mulDiv(proposalReward, score, totalScore);
        status = pendingAmount == 0 ? MemberRewardStatus.Unavailable : MemberRewardStatus.Pending;
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function mintMemberReward(
        GroupActionStorage.Layout storage self,
        address mintAddress,
        address phaseAddress,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external returns (uint256 mintAmount) {
        return _mintMemberReward(self, mintAddress, phaseAddress, MemberRewardKey(tokenAddress, round, actionId, memberId));
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function mintMemberRewards(
        GroupActionStorage.Layout storage self,
        address mintAddress,
        address phaseAddress,
        address tokenAddress,
        uint256[] calldata rounds,
        uint256[] calldata actionIds,
        uint256 memberId
    ) external returns (uint256[] memory mintAmounts) {
        mintAmounts = new uint256[](actionIds.length);
        MemberRewardKey memory key = MemberRewardKey(tokenAddress, 0, 0, memberId);
        for (uint256 i = 0; i < actionIds.length; ++i) {
            key.round = rounds[i];
            key.actionId = actionIds[i];
            mintAmounts[i] = _mintMemberReward(self, mintAddress, phaseAddress, key);
        }
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _checkMemberMintWindow(
        GroupActionStorage.Layout storage self,
        MemberRewardKey memory key,
        address phaseAddress
    ) private view {
        uint256 createdRound = self.createdRoundByActionId[key.tokenAddress][key.actionId];
        RewardRoundWindow.checkCreatedRound(key.tokenAddress, key.round, key.actionId, createdRound);
        uint256 mintRound = GroupActionRoundAxis.mintRound(phaseAddress);
        RewardRoundWindow.checkMintRound(key.round, mintRound);
        if (self.memberMinted[key.tokenAddress][key.actionId][key.round][key.memberId]) {
            revert IActionExecutorErrors.RewardAlreadyMinted(key.tokenAddress, key.actionId, key.memberId, key.round);
        }
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _mintMemberReward(
        GroupActionStorage.Layout storage self,
        address mintAddress,
        address phaseAddress,
        MemberRewardKey memory key
    ) private returns (uint256 mintAmount) {
        _checkMemberMintWindow(self, key, phaseAddress);
        uint256 totalScore = self.totalActionFinalScore[key.tokenAddress][key.actionId][key.round];
        if (totalScore == 0 || !self.roundVerified[key.tokenAddress][key.actionId][key.round]) {
            revert IActionExecutorErrors.MemberRewardPoolEmpty(key.tokenAddress, key.round);
        }
        (uint256 score, ) = self.finalScore(key.tokenAddress, key.round, key.actionId, key.memberId);
        if (score == 0) revert IActionExecutorErrors.ZeroFinalScore(key.tokenAddress, key.actionId, key.memberId);

        uint256 proposalReward =
            ProposalReward.mintIfNeeded(mintAddress, key.tokenAddress, key.round, key.actionId);
        if (proposalReward == 0) revert IActionExecutorErrors.MemberRewardPoolEmpty(key.tokenAddress, key.round);

        mintAmount = Math.mulDiv(proposalReward, score, totalScore);
        if (mintAmount == 0) revert IActionExecutorErrors.MemberRewardRoundedToZero(key.tokenAddress, key.round, key.memberId);

        self.memberMinted[key.tokenAddress][key.actionId][key.round][key.memberId] = true;
        self.memberMintedReward[key.tokenAddress][key.actionId][key.round][key.memberId] = mintAmount;
        IERC20(key.tokenAddress).safeTransfer(msg.sender, mintAmount);

        emit IActionExecutorEvents.MemberRewardMinted({
            tokenAddress: key.tokenAddress,
            actionId: key.actionId,
            memberId: key.memberId,
            round: key.round,
            mintAmount: mintAmount,
            burnAmount: 0
        });
    }
}
