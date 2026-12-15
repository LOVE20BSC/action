// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IActionExecutor} from "./IActionExecutor.sol";
import {IActionParticipation} from "./IActionParticipation.sol";
import {IActionParticipationIndexes} from "./IActionParticipationIndexes.sol";
import {IMemberRewardExecutor, MemberRewardStatus} from "./IMemberRewardExecutor.sol";

struct LpCreationParams {
    address joinTokenAddress;
    uint256 govRatioMultiplier;
}

interface ILpExecutorErrors {
    error ZeroJoinTokenAddress();
    error InvalidJoinTokenFactory(
        address joinToken,
        address factory
    );
    error InvalidCreationDataLength(
        uint256 length,
        uint256 expectedLength
    );
    error InvalidCreationDataEncoding();
    error UnexpectedVoteData();
    error ZeroParticipationAmount();
    error WithdrawAmountExceeded(
        uint256 amount,
        uint256 joined
    );
    error NotJoined(
        address tokenAddress,
        uint256 actionId,
        uint256 memberId
    );
    error JoinNotOpen(
        address tokenAddress,
        uint256 actionId,
        uint256 currentRound,
        uint256 createdRound
    );
}

interface ILpExecutorEvents {
    event LpActionCreated(
        address indexed tokenAddress,
        uint256 indexed actionId,
        address joinTokenAddress,
        uint256 govRatioMultiplier
    );
    event LpJoined(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed memberId,
        uint256 round,
        uint256 amount
    );
    event LpWithdrawn(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed memberId,
        uint256 round,
        uint256 amount
    );
    event LpExited(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed memberId,
        uint256 round
    );
}

interface ILpExecutor is
    IActionExecutor,
    IMemberRewardExecutor,
    ILpExecutorErrors,
    ILpExecutorEvents,
    IActionParticipation,
    IActionParticipationIndexes
{
    struct ParticipationRecord {
        uint256 blockNumber;
        uint256 amount;
        uint256 effectiveAmount;
        bool isJoin;
    }

    function PAIR_FACTORY_ADDRESS() external view returns (address);

    function govRatioMultiplier(address tokenAddress, uint256 actionId) external view returns (uint256);

    function join(
        address tokenAddress,
        uint256 actionId,
        uint256 memberId,
        uint256 amount
    ) external;

    function withdraw(
        address tokenAddress,
        uint256 actionId,
        uint256 memberId,
        uint256 amount
    ) external;

    function deduction(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    )
        external
        view
        returns (
            uint256 amount,
            uint256[] memory joinBlocks,
            uint256[] memory joinAmounts
        );

    function participationHistory(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (ParticipationRecord[] memory);

    function deductionByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (uint256);

    function govRatio(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256 ratio, bool minted);

    function rewardDetail(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256 mintAmount, uint256 burnAmount, MemberRewardStatus status);
}
