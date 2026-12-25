// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

interface IActionParticipationIndexes {
    function currentActionIdsByMemberId(
        address tokenAddress,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount);

    function memberIdsByActionId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory memberIds, uint256 totalCount);
}
