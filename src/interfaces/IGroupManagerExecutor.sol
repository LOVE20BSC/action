// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

interface IGroupManagerExecutorErrors {
    error NotGroupManager(address caller);
}

interface IGroupManagerExecutor is IGroupManagerExecutorErrors {
    function GROUP_MANAGER_ADDRESS() external view returns (address);

    function onGroupActivated(
        address tokenAddress,
        uint256 phase,
        uint256 actionId,
        uint256 groupId,
        uint256 stakeAmount
    ) external;

    function onGroupDeactivated(
        address tokenAddress,
        uint256 phase,
        uint256 actionId,
        uint256 groupId,
        uint256 stakeAmount
    ) external;
}
