// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IMint, ProposalRewardStatus} from "@core/interfaces/IMint.sol";
import {IProposalExecutor} from "@core/interfaces/IProposalExecutor.sol";

contract MockProposalExecutor is IProposalExecutor {
    error CreatedCallbackReverted();
    error SubmittedCallbackReverted();
    error VotedCallbackReverted();

    address public immutable MINT_ADDRESS;

    bool public revertCreated;
    bool public revertSubmitted;
    bool public revertVoted;

    uint256 public createdCalls;
    uint256 public submittedCalls;
    uint256 public votedCalls;
    uint256 public mintCalls;

    bytes32 public lastCreationDataHash;
    bytes32 public lastSubmissionDataHash;
    bytes32 public lastVoteDataHash;
    uint256 public lastRound;
    uint256 public lastProposalId;
    uint256 public lastMemberId;
    uint256 public lastVoteAmount;

    constructor(address mintAddress) {
        MINT_ADDRESS = mintAddress;
    }

    function setRevertCreated(bool value) external {
        revertCreated = value;
    }

    function setRevertSubmitted(bool value) external {
        revertSubmitted = value;
    }

    function setRevertVoted(bool value) external {
        revertVoted = value;
    }

    function onProposalCreated(
        address,
        uint256 proposalId,
        bytes calldata creationData
    ) external {
        if (revertCreated) revert CreatedCallbackReverted();
        createdCalls++;
        lastProposalId = proposalId;
        lastCreationDataHash = keccak256(creationData);
    }

    function onProposalSubmitted(
        address,
        uint256 round,
        uint256 proposalId,
        uint256 submitterId,
        bytes calldata submitData
    ) external {
        if (revertSubmitted) revert SubmittedCallbackReverted();
        submittedCalls++;
        lastRound = round;
        lastProposalId = proposalId;
        lastMemberId = submitterId;
        lastSubmissionDataHash = keccak256(submitData);
    }

    function onProposalVoted(
        address,
        uint256 round,
        uint256 proposalId,
        uint256 voterId,
        uint256 voteAmount,
        bytes calldata voteData
    ) external {
        if (revertVoted) revert VotedCallbackReverted();
        votedCalls++;
        lastRound = round;
        lastProposalId = proposalId;
        lastMemberId = voterId;
        lastVoteAmount = voteAmount;
        lastVoteDataHash = keccak256(voteData);
    }

    function mintActionBudget(address tokenAddress, uint256 round, uint256 proposalId)
        external
        returns (uint256 amount)
    {
        ProposalRewardStatus status;
        (amount, status) = IMint(MINT_ADDRESS).proposalRewardSettlement(tokenAddress, round, proposalId);
        if (status == ProposalRewardStatus.Minted || status == ProposalRewardStatus.Cancelled) return amount;
        mintCalls++;
        return IMint(MINT_ADDRESS).mintProposalReward(
            tokenAddress, round, proposalId, address(this)
        );
    }
}
