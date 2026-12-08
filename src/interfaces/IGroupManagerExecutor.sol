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
    function requiredActivationStake(
        address tokenAddress,
        uint256 actionId
    ) external view returns (uint256);

    function onGroupActivated(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 stakeAmount,
        uint256 round,
        bytes calldata data
    ) external;

    function onGroupDeactivated(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 stakeAmount,
        uint256 round
    ) external;
}
