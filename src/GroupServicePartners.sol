// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupServiceStorage} from "./GroupServiceStorage.sol";
import {IGroupPartnersEvents, IGroupPartnersErrors} from "./interfaces/IGroupPartners.sol";
import {IGroupActionExecutor} from "./interfaces/IGroupActionExecutor.sol";
import {IMemberNFT} from "@core/interfaces/IMemberNFT.sol";
import {OrderedHistoryIndex} from "@libs/OrderedHistoryIndex.sol";
import {RoundHistoryStringArray} from "@libs/RoundHistoryStringArray.sol";
import {RoundHistoryUint256Array} from "@libs/RoundHistoryUint256Array.sol";
import {RoundHistoryUint256Set} from "@libs/RoundHistoryUint256Set.sol";

library GroupServicePartners {
    using OrderedHistoryIndex for OrderedHistoryIndex.Index;
    using RoundHistoryStringArray for RoundHistoryStringArray.History;
    using RoundHistoryUint256Array for RoundHistoryUint256Array.History;
    using RoundHistoryUint256Set for RoundHistoryUint256Set.Storage;

    struct PartnerTable {
        uint256[] partnerIds;
        uint256[] ratios;
        string[] remarks;
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function setPartners(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256[] calldata partnerIds,
        uint256[] calldata ratios,
        string[] calldata remarks
    ) external {
        _setPartners(
            self,
            protocol,
            tokenAddress,
            round,
            actionId,
            groupId,
            PartnerTable({partnerIds: partnerIds, ratios: ratios, remarks: remarks})
        );
    }

    function partners(
        GroupServiceStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (uint256[] memory partnerIds, uint256[] memory ratios, string[] memory remarks) {
        partnerIds = self.partnerIdsHistory[tokenAddress][actionId][groupId].values(round);
        ratios = self.ratiosHistory[tokenAddress][actionId][groupId].values(round);
        remarks = self.remarksHistory[tokenAddress][actionId][groupId].values(round);
    }

    function actionIdsWithPartners(
        GroupServiceStorage.Layout storage self,
        address tokenAddress,
        uint256 groupId,
        uint256 round,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) internal view returns (uint256[] memory actionIds, uint256 totalCount) {
        return self.actionIdsWithPartners[tokenAddress][groupId].valuesByRound(round, offset, limit, reverse);
    }

    function groupIdsByPartnerId(
        GroupServiceStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 partnerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) internal view returns (uint256[] memory groupIds, uint256 totalCount) {
        return self.partnerGroupIdsByPartnerId[tokenAddress][partnerId]
            .valuesByRound(round, offset, limit, reverse);
    }

    function actionIdsByGroupIdByPartnerId(
        GroupServiceStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 partnerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) internal view returns (uint256[] memory actionIds, uint256 totalCount) {
        return self.partnerActionIdsByGroupIdByPartnerId[tokenAddress][partnerId][groupId]
            .valuesByRound(round, offset, limit, reverse);
    }

    function partnerRatios(
        GroupServiceStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) internal view returns (uint256[] memory ratios) {
        return self.ratiosHistory[tokenAddress][actionId][groupId].values(round);
    }

    function partnerRatio(
        GroupServiceStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 partnerId
    ) internal view returns (uint256) {
        RoundHistoryUint256Array.History storage history = self.partnerIdsHistory[tokenAddress][actionId][groupId];
        if (!history.index.contains(round)) {
            (bool found, uint256 recordedRound) = history.index.nearest(round);
            if (!found) return 0;
            round = recordedRound;
        }

        uint256[] storage partnerIds = history.valueByRound[round];
        uint256 count = partnerIds.length;
        for (uint256 i = 0; i < count; ++i) {
            if (partnerIds[i] == partnerId) {
                // Load-bearing: setPartners checkpoints partner IDs and ratios together in the same order.
                return self.ratiosHistory[tokenAddress][actionId][groupId].valueByRound[round][i];
            }
        }
        return 0;
    }

    function _setPartners(
        GroupServiceStorage.Layout storage self,
        GroupServiceStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        PartnerTable memory table
    ) private {
        _checkPartners(protocol, table, groupId);

        // Load-bearing: settlement only reads configs for actions this executor created, so any other
        // key is silently ignored and the owner keeps the whole slice.
        if (IGroupActionExecutor(protocol.groupActionExecutorAddress).joinTokenAddress(tokenAddress, actionId) == address(0)) {
            revert IGroupPartnersErrors.UnknownSourceAction(tokenAddress, actionId);
        }

        uint256[] memory prevPartnerIds = self.partnerIdsHistory[tokenAddress][actionId][groupId].values(round);
        _updatePartnerIndexes(self, tokenAddress, round, actionId, groupId, prevPartnerIds, table.partnerIds);

        uint256[] memory prevRatios = self.ratiosHistory[tokenAddress][actionId][groupId].values(round);
        string[] memory prevRemarks = self.remarksHistory[tokenAddress][actionId][groupId].values(round);

        self.partnerIdsHistory[tokenAddress][actionId][groupId].record(round, table.partnerIds);
        self.ratiosHistory[tokenAddress][actionId][groupId].record(round, table.ratios);
        self.remarksHistory[tokenAddress][actionId][groupId].record(round, table.remarks);

        if (table.partnerIds.length != 0) {
            RoundHistoryUint256Set.Storage storage actionSet = self.actionIdsWithPartners[tokenAddress][groupId];
            uint256 actual = actionSet.count();
            if (!actionSet.contains(actionId) && actual >= GroupServiceStorage.MAX_PARTNER_ACTIONS_PER_TOKEN_GROUP) {
                revert IGroupPartnersErrors.PartnerActionsLimitExceeded(
                    tokenAddress, groupId, actual, GroupServiceStorage.MAX_PARTNER_ACTIONS_PER_TOKEN_GROUP
                );
            }
            actionSet.add(round, actionId);
        } else {
            self.actionIdsWithPartners[tokenAddress][groupId].remove(round, actionId);
        }

        emit IGroupPartnersEvents.PartnersChanged({
            sourceTokenAddress: tokenAddress,
            sourceActionId: actionId,
            round: round,
            groupId: groupId,
            partnerIds: table.partnerIds,
            ratios: table.ratios,
            remarks: table.remarks,
            prevPartnerIds: prevPartnerIds,
            prevRatios: prevRatios,
            prevRemarks: prevRemarks
        });
    }

    function _updatePartnerIndexes(
        GroupServiceStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256[] memory previousIds,
        uint256[] memory currentIds
    ) private {
        if (previousIds.length == 0 && currentIds.length == 0) return;

        for (uint256 i = 0; i < previousIds.length; ++i) {
            uint256 partnerId = previousIds[i];
            if (!_containsPartner(currentIds, partnerId)) {
                RoundHistoryUint256Set.Storage storage actionIds =
                    self.partnerActionIdsByGroupIdByPartnerId[tokenAddress][partnerId][groupId];
                actionIds.remove(round, actionId);
                if (actionIds.count() == 0) {
                    self.partnerGroupIdsByPartnerId[tokenAddress][partnerId].remove(round, groupId);
                }
            }
        }
        for (uint256 i = 0; i < currentIds.length; ++i) {
            uint256 partnerId = currentIds[i];
            if (!_containsPartner(previousIds, partnerId)) {
                RoundHistoryUint256Set.Storage storage actionIds =
                    self.partnerActionIdsByGroupIdByPartnerId[tokenAddress][partnerId][groupId];
                if (actionIds.count() == 0) {
                    self.partnerGroupIdsByPartnerId[tokenAddress][partnerId].add(round, groupId);
                }
                actionIds.add(round, actionId);
            }
        }
    }

    function _containsPartner(
        uint256[] memory partnerIds,
        uint256 partnerId
    ) private pure returns (bool) {
        for (uint256 i = 0; i < partnerIds.length; ++i) {
            if (partnerIds[i] == partnerId) return true;
        }
        return false;
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _checkPartners(
        GroupServiceStorage.Protocol memory protocol,
        PartnerTable memory table,
        uint256 groupId
    ) private view {
        uint256 length = table.partnerIds.length;
        if (length != table.ratios.length || length != table.remarks.length) {
            revert IGroupPartnersErrors.PartnerArrayLengthMismatch(
                length, table.ratios.length, table.remarks.length
            );
        }
        if (length > GroupServiceStorage.MAX_PARTNERS_PER_ACTION) {
            revert IGroupPartnersErrors.TooManyPartners(length, GroupServiceStorage.MAX_PARTNERS_PER_ACTION);
        }

        uint256 totalRatios = 0;
        for (uint256 i = 0; i < length; i++) {
            uint256 partnerId = table.partnerIds[i];
            if (partnerId == groupId) {
                revert IGroupPartnersErrors.PartnerIsGroupId(groupId, partnerId);
            }
            if (table.ratios[i] == 0) {
                revert IGroupPartnersErrors.ZeroPartnerRatio(partnerId);
            }
            uint256 remarkLength = bytes(table.remarks[i]).length;
            if (remarkLength > GroupServiceStorage.MAX_REMARK_BYTES) {
                revert IGroupPartnersErrors.RemarkTooLong(i, remarkLength, GroupServiceStorage.MAX_REMARK_BYTES);
            }
            for (uint256 j = 0; j < i; j++) {
                if (table.partnerIds[j] == partnerId) {
                    revert IGroupPartnersErrors.DuplicateMemberId(partnerId);
                }
            }
            IMemberNFT(protocol.memberNFTAddress).ownerOf(partnerId);
            uint256 ratio = table.ratios[i];
            if (ratio > GroupServiceStorage.PRECISION) {
                revert IGroupPartnersErrors.DistributionOverflow(ratio, GroupServiceStorage.PRECISION);
            }
            if (totalRatios > GroupServiceStorage.PRECISION - ratio) {
                revert IGroupPartnersErrors.DistributionOverflow(totalRatios + ratio, GroupServiceStorage.PRECISION);
            }
            totalRatios += ratio;
        }
    }
}
