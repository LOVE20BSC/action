// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;


enum VerifierElectionStatus {
    NoWinner,
    Voting,
    Pending,
    Completed,
    NotRequired,
    Failed
}

enum VerifierStakeWithdrawalBlocker {
    None,
    NoOutstandingVerifierStake,
    VerifierCandidateStillListed,
    VerifierLeadingCurrentRound,
    VerifierDutiesPending
}

struct VerifierStakeWithdrawalStatus {
    bool canWithdraw;
    VerifierStakeWithdrawalBlocker blocker;
    uint256 stakeStartRound;
    uint256[] pendingRounds;
    uint256[] failedRounds;
    uint256 punishmentAmount;
    uint256 refundAmount;
}

interface IGroupActionVerifyEvents {
    event VerifierCandidateJoined(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed verifierId,
        uint256 round,
        string description
    );
    event VerifierCandidateResumed(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed verifierId,
        uint256 round
    );
    event VerifierCandidateDescriptionUpdated(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed verifierId,
        uint256 effectiveRound,
        string description
    );
    event VerifierCandidateExited(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed verifierId,
        uint256 round
    );
    event OriginScoresSubmitted(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed groupId,
        uint256 round,
        uint256 verifierId,
        uint256 startIndex,
        uint256 totalActionFinalScore,
        uint256 verifiedGroupCount,
        bool roundVerified,
        bool groupVerified,
        uint256 submittedMemberCount
    );
    event VerifierStakeDeposited(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed verifierId,
        uint256 round,
        uint256 amount
    );
    event VerifierStakeWithdrawn(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed verifierId,
        uint256 round,
        uint256 stakeStartRound,
        uint256 refundedAmount,
        uint256 burnedAmount,
        uint256[] failedRounds
    );
    event VerifierVoteRecorded(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 voterId,
        uint256 round,
        uint256 indexed verifierId,
        uint256 voteAmountAdded,
        uint256 voteAmountTotal
    );
}

interface IGroupActionVerifyErrors {
    error VerifierOverdue(
        uint256 verifierId,
        uint256 round
    );
    error VerifierCandidateHasVotes(
        uint256 verifierId,
        uint256 round
    );
    error VerifierCandidateHasNoVotes(
        uint256 verifierId,
        uint256 round
    );
    error VerifierStakeUnsettled(uint256 verifierId);
    error NoOutstandingVerifierStake(uint256 verifierId);
    error VerifierCandidateStillListed(uint256 verifierId);
    error VerifierLeadingCurrentRound(
        uint256 verifierId,
        uint256 round
    );
    error VerifierDutiesPending(
        uint256 verifierId,
        uint256 round
    );
    error RoundNotCurrent(
        uint256 round,
        uint256 current
    );
    error OriginScoresEmpty();
    error VerifierNotElected(
        uint256 verifierId,
        uint256 round
    );
    error ScoreLimitExceeded(
        uint256 index,
        uint256 score,
        uint256 maxScore
    );
    error GroupVerificationAlreadyComplete(
        uint256 groupId,
        uint256 round
    );
    error GroupVerificationNotRequired(
        uint256 groupId,
        uint256 round
    );
    error StartIndexMismatch(
        uint256 expected,
        uint256 actual
    );
    error ScoreCountExceeded(
        uint256 startIndex,
        uint256 count,
        uint256 maxCount
    );
    error VerifierNotCandidate(uint256 verifierId);
}

interface IGroupActionVerify is IGroupActionVerifyEvents, IGroupActionVerifyErrors {
    /// @dev Layer 0 is the direct Provider. Each subsequent index is one hop farther upstream.
    function providerScoreAtLayer(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 score, uint256 groupFinalScore);

    function groupIdsWithProviderRewardByProviderId(
        address tokenAddress,
        uint256 round,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount);

    function actionIdsWithProviderRewardByGroupIdByProviderId(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount);

    // Bind each batch to the verification round used to read the roster, including empty groups.
    // A listed group with no members is completed once with startIndex 0 and an empty array.
    function submitOriginScores(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId,
        uint256 groupId,
        uint256 startIndex,
        uint256[] calldata originScores,
        uint256 expectedRound
    ) external;

    function originScore(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    )
        external
        view
        returns (
            uint256 score,
            bool verified
        );

    function finalScore(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256 score, bool verified);

    function totalActionFinalScore(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (uint256 score);

    // Frozen after the join phase. Includes completed groups and any listed empty groups.
    function verificationGroupIdsByActionId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount);

    function verifiedMemberCount(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (uint256);

    // Includes a listed empty group once its empty submission has been accepted.
    function isGroupVerified(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (bool verified);

    function isRoundVerified(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (bool);

    function verifierElectionByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (uint256 verifierId, uint256 voteAmount, VerifierElectionStatus status);

    function electedRoundsByVerifierId(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory rounds, uint256 totalCount);

    function joinVerifierCandidate(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId,
        string calldata description
    ) external;

    function resumeVerifierCandidate(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId
    ) external;

    function updateVerifierCandidateNextRound(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId,
        string calldata description
    ) external;

    function exitVerifierCandidate(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId
    ) external;

    function withdrawVerifierStake(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId
    ) external;

    function verifierStake(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId
    ) external view returns (uint256);

    function totalVerifierStakeByRound(
        address tokenAddress,
        uint256 round
    ) external view returns (uint256 amount);

    function totalVerifierStakeByRoundByVerifierId(
        address tokenAddress,
        uint256 round,
        uint256 verifierId
    ) external view returns (uint256 amount);

    function verifierStakeWithdrawalStatus(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId
    ) external view returns (VerifierStakeWithdrawalStatus memory status);

    function verifierCandidateByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 verifierId
    ) external view returns (bool listed, string memory description);

    function verifierCandidateIdsByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory verifierIds, uint256 totalCount);

    function votedVerifierIdsByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory verifierIds, uint256 totalCount);

    function voteAmountsByVerifierIds(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256[] calldata verifierIds
    ) external view returns (uint256[] memory voteAmounts);

    function voterIdsByVerifierId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 verifierId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (
            uint256[] memory voterIds,
            uint256[] memory voteAmounts,
            uint256 totalCount
        );
}
