// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

interface IActionParticipation {
    function exit(
        address tokenAddress,
        uint256 actionId,
        uint256 memberId
    ) external;

    function joinedAmountByActionId(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (uint256 amount);

    function joinedAmountByMemberId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256 amount);

    function joinTokenAddress(
        address tokenAddress,
        uint256 actionId
    ) external view returns (address joinedTokenAddress);
}
