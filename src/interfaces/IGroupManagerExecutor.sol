// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

interface IGroupManagerExecutorErrors {
    error NotGroupManager(address caller);
    error GroupNotCreated(
        address tokenAddress,
        uint256 actionId
    );
}

interface IGroupManagerExecutor is IGroupManagerExecutorErrors {
    function requiredGroupActivationStakeAmount(
        address tokenAddress,
        uint256 actionId
    ) external view returns (uint256);

    function isGroupActionCreated(address tokenAddress, uint256 actionId) external view returns (bool);

    function onGroupActivated(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 stakeAmount
    ) external;

    function onGroupDeactivated(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 stakeAmount
    ) external;
}
