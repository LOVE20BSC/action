// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {ExecutorMode, ISubmitErrors} from "@core/interfaces/ISubmit.sol";

/// @dev Stands in for the Vote contract when the only thing an Executor reads is its Stake address.
contract MockStakeLocator {
    address public STAKE_ADDRESS;
    mapping(address tokenAddress => mapping(uint256 proposalId => address executor)) private _proposalExecutors;

    constructor(address stakeAddress) {
        STAKE_ADDRESS = stakeAddress;
    }

    function setProposalExecutor(address tokenAddress, uint256 proposalId, address executor) external {
        _proposalExecutors[tokenAddress][proposalId] = executor;
    }

    function proposalExecutor(address tokenAddress, uint256 proposalId)
        external
        view
        returns (address executor, ExecutorMode executorMode)
    {
        executor = _proposalExecutors[tokenAddress][proposalId];
        if (executor == address(0)) revert ISubmitErrors.ProposalNotFound(tokenAddress, proposalId);
        executorMode = ExecutorMode.Callback;
    }
}
