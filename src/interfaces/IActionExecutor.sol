// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IProposalExecutor} from "@core/interfaces/IProposalExecutor.sol";

interface IActionExecutorEvents {
    event MemberRewardMinted(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed memberId,
        uint256 round,
        uint256 mintAmount,
        uint256 burnAmount
    );
}

interface IActionExecutorErrors {
    error NotSubmit(address caller);
    error NotVote(address caller);
    error ActionNotCreated(
        address tokenAddress,
        uint256 actionId
    );
    error AlreadyCreated(
        address tokenAddress,
        uint256 actionId
    );
    error NotMemberOwner(uint256 memberId);
    error RewardAlreadyMinted(
        address tokenAddress,
        uint256 actionId,
        uint256 memberId,
        uint256 round
    );
    error ZeroEffectiveJoinAmount(
        address tokenAddress,
        uint256 actionId,
        uint256 memberId
    );
    error ZeroFinalScore(
        address tokenAddress,
        uint256 actionId,
        uint256 memberId
    );
    error ZeroRewardWeight(
        address tokenAddress,
        uint256 actionId,
        uint256 memberId
    );
    error MemberRewardPoolEmpty(
        address tokenAddress,
        uint256 round
    );
    error MemberRewardRoundedToZero(
        address tokenAddress,
        uint256 round,
        uint256 memberId
    );
    error BatchLengthMismatch(
        uint256 actionIdsLength,
        uint256 roundsLength
    );
    error TooManyMemberRewardActions(
        uint256 actual,
        uint256 limit
    );
    error RoundNotStarted(
        uint256 requiredRound,
        uint256 currentRound
    );
    error RoundBeforeActionCreated(
        uint256 round,
        uint256 createdRound
    );
    error RoundAfterMintWindow(
        uint256 round,
        uint256 mintRound
    );
    error ProposalRewardStillClaimable(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    );
}

interface IActionExecutor is IProposalExecutor, IActionExecutorEvents, IActionExecutorErrors {
    function MINT_ADDRESS() external view returns (address);
    function SUBMIT_ADDRESS() external view returns (address);
    function VOTE_ADDRESS() external view returns (address);
    function STAKE_ADDRESS() external view returns (address);
    function MEMBER_NFT_ADDRESS() external view returns (address);
    function PHASE_ADDRESS() external view returns (address);

    function currentVoteRound() external view returns (uint256);
    function currentJoinRound() external view returns (uint256);
    function currentMintRound() external view returns (uint256);
    function cancelProposalReward(address tokenAddress, uint256 round, uint256 actionId) external;
}
