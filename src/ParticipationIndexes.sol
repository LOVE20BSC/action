// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {RoundHistoryUint256Set} from "@libs/RoundHistoryUint256Set.sol";
import {Uint256Set} from "@libs/Uint256Set.sol";

library ParticipationIndexes {
    using RoundHistoryUint256Set for RoundHistoryUint256Set.Storage;
    using Uint256Set for Uint256Set.Storage;

    struct Storage {
        // tokenAddress => memberId => actions with a positive balance
        mapping(address => mapping(uint256 => Uint256Set.Storage)) currentActionIdsByMemberId;
        // tokenAddress => actionId => members with a positive balance, by join round
        mapping(address => mapping(uint256 => RoundHistoryUint256Set.Storage)) memberIdsByActionId;
    }

    function add(
        Storage storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) internal {
        self.currentActionIdsByMemberId[tokenAddress][memberId].add(actionId);
        self.memberIdsByActionId[tokenAddress][actionId].add(round, memberId);
    }

    function remove(
        Storage storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) internal {
        self.currentActionIdsByMemberId[tokenAddress][memberId].remove(actionId);
        self.memberIdsByActionId[tokenAddress][actionId].remove(round, memberId);
    }

    function currentActionIdsByMemberId(
        Storage storage self,
        address tokenAddress,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) internal view returns (uint256[] memory actionIds, uint256 totalCount) {
        return self.currentActionIdsByMemberId[tokenAddress][memberId].values(offset, limit, reverse);
    }

    function memberIdsByActionId(
        Storage storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) internal view returns (uint256[] memory memberIds, uint256 totalCount) {
        return self.memberIdsByActionId[tokenAddress][actionId].valuesByRound(round, offset, limit, reverse);
    }
}
