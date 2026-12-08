// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {MAX_PROVIDER_LAYERS} from "./ProviderIncentives.sol";
import {ActionRoundAxis} from "./ActionRoundAxis.sol";
import {GroupActionStorage} from "./GroupActionStorage.sol";
import {GroupActionRoundAxis} from "./GroupActionRoundAxis.sol";
import {IGroupActionExecutorErrors} from "./interfaces/IGroupActionExecutor.sol";
import {ProposalReward} from "./ProposalReward.sol";
import {
    VerifierElectionStatus,
    VerifierStakeWithdrawalBlocker,
    VerifierStakeWithdrawalStatus,
    IGroupActionVerifyEvents,
    IGroupActionVerifyErrors
} from "./interfaces/IGroupActionVerify.sol";
import {ILOVE20Token} from "@core/interfaces/ILOVE20Token.sol";
import {IStake} from "@core/interfaces/IStake.sol";
import {IPhase} from "@core/interfaces/IPhase.sol";
import {IMemberNFT} from "@core/interfaces/IMemberNFT.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {RoundHistoryUint256} from "@libs/RoundHistoryUint256.sol";
import {RoundHistoryUint256Set} from "@libs/RoundHistoryUint256Set.sol";
import {RoundHistoryString} from "@libs/RoundHistoryString.sol";
import {Uint256Set} from "@libs/Uint256Set.sol";
import {Pagination} from "@libs/Pagination.sol";
import {IActionExecutorErrors} from "./interfaces/IActionExecutor.sol";

library GroupActionVerify {
    using GroupActionStorage for GroupActionStorage.Layout;
    using RoundHistoryUint256 for RoundHistoryUint256.History;
    using RoundHistoryUint256Set for RoundHistoryUint256Set.Storage;
    using RoundHistoryString for RoundHistoryString.History;
    using SafeERC20 for IERC20;
    using Uint256Set for Uint256Set.Storage;

    uint256 private constant VERIFIER_VOTE_DATA_BYTES = 32;
    uint256 private constant MAX_VERIFIER_DUTIES = 3;
    uint256 private constant PROVIDER_TRACE_PATH_LENGTH = MAX_PROVIDER_LAYERS + 1;
    uint256 private constant PROVIDER_OWN_CACHE_SIZE = 16;

    struct RecentDuties {
        uint256[MAX_VERIFIER_DUTIES] pendingRounds;
        uint256[MAX_VERIFIER_DUTIES] failedRounds;
        uint256 pendingCount;
        uint256 failedCount;
    }

    struct OriginSubmission {
        address tokenAddress;
        uint256 actionId;
        uint256 groupId;
        uint256 verifierId;
        uint256 startIndex;
    }

    struct ProviderTrace {
        uint256 groupId;
        uint256 currentProviderId;
        uint256 verifiedRound;
        uint256 pathLength;
        uint256[PROVIDER_TRACE_PATH_LENGTH] path;
    }

    struct ProviderOwn {
        uint256 providerId;
        uint256 amount;
    }

    struct BatchScoring {
        uint256 round;
        uint256 traceDepth;
        ProviderOwn[PROVIDER_OWN_CACHE_SIZE] providerOwnCache;
    }

    struct ScoredMember {
        uint256 memberId;
        uint256 amount;
        uint256 originScore;
        uint256 weighted;
    }

    modifier onlyMemberOwner(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        uint256 memberId
    ) {
        if (IMemberNFT(protocol.memberNFTAddress).ownerOf(memberId) != msg.sender) {
            revert IActionExecutorErrors.NotMemberOwner(memberId);
        }
        _;
    }

    function submitOriginScores(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId,
        uint256 groupId,
        uint256 startIndex,
        uint256[] calldata originScores
    ) external onlyMemberOwner(self, protocol, verifierId) {
        _submitOriginScores(
            self,
            protocol,
            OriginSubmission({
                tokenAddress: tokenAddress,
                actionId: actionId,
                groupId: groupId,
                verifierId: verifierId,
                startIndex: startIndex
            }),
            originScores
        );
    }

    function originScore(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256 score, bool verified) {
        return self.originScoreAt(tokenAddress, round, actionId, memberId);
    }

    function finalScore(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256 score, bool verified) {
        return self.finalScoreAt(tokenAddress, round, actionId, memberId);
    }

    function totalActionFinalScore(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (uint256 score) {
        return self.totalActionFinalScore[tokenAddress][actionId][round];
    }

    function verifiedMemberCount(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (uint256) {
        return self.verifiedMemberCountByGroupId[tokenAddress][actionId][round][groupId];
    }

    function isRoundVerified(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (bool) {
        return self.roundVerified[tokenAddress][actionId][round];
    }

    function verifierElectionByRound(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 phase,
        uint256 round,
        uint256 actionId
    ) external view returns (uint256 verifierId, uint256 voteAmount, VerifierElectionStatus status) {
        if (round == 0 || round > phase) return (0, 0, VerifierElectionStatus.NoWinner);
        verifierId = self.electedVerifierId[tokenAddress][actionId][round];
        voteAmount = self.voteAmountByVerifierId[tokenAddress][actionId][round][verifierId];
        if (round == phase) return (verifierId, voteAmount, VerifierElectionStatus.Voting);
        if (verifierId == 0) return (0, 0, VerifierElectionStatus.NoWinner);
        status = _dutyStatus(self, tokenAddress, phase, round, actionId);
    }

    function electedRoundsByVerifierId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId,
        uint256 phase,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory rounds, uint256 totalCount) {
        uint256[] storage history = self.verifierCandidates[tokenAddress][actionId][verifierId].electedRounds;
        totalCount = _finalizedWinCount(history, phase);
        rounds = new uint256[](Pagination.pageCount(totalCount, offset, limit));
        for (uint256 i = 0; i < rounds.length; ++i) {
            rounds[i] = history[Pagination.pageIndex(totalCount, offset, i, reverse)];
        }
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function joinVerifierCandidate(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId,
        string calldata description
    ) external onlyMemberOwner(self, protocol, verifierId) {
        uint256 round = _currentVoteRound(protocol.phaseAddress);
        _checkDescription(description);
        _checkCandidateRegistration(self, protocol.stakeAddress, tokenAddress, round, actionId, verifierId);
        if (self.voteAmountByVerifierId[tokenAddress][actionId][round][verifierId] != 0) {
            revert IGroupActionVerifyErrors.VerifierCandidateHasVotes(verifierId, round);
        }
        GroupActionStorage.VerifierCandidate storage candidate = self.verifierCandidates[tokenAddress][actionId][verifierId];
        _recordScheduledDescription(candidate, round);
        delete candidate.scheduledDescriptionRound;
        delete candidate.scheduledDescription;
        candidate.descriptionHistory.record(round, description);
        _addVerifierCandidate(self, tokenAddress, round, actionId, verifierId);
        emit IGroupActionVerifyEvents.VerifierCandidateJoined({
            tokenAddress: tokenAddress,
            actionId: actionId,
            verifierId: verifierId,
            round: round,
            description: description
        });
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function resumeVerifierCandidate(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId
    ) external onlyMemberOwner(self, protocol, verifierId) {
        uint256 round = _currentVoteRound(protocol.phaseAddress);
        _checkCandidateRegistration(self, protocol.stakeAddress, tokenAddress, round, actionId, verifierId);
        if (self.voteAmountByVerifierId[tokenAddress][actionId][round][verifierId] == 0) {
            revert IGroupActionVerifyErrors.VerifierCandidateHasNoVotes(verifierId, round);
        }
        _addVerifierCandidate(self, tokenAddress, round, actionId, verifierId);
        emit IGroupActionVerifyEvents.VerifierCandidateResumed({
            tokenAddress: tokenAddress,
            actionId: actionId,
            verifierId: verifierId,
            round: round
        });
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function updateVerifierCandidateNextRound(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId,
        string calldata description
    ) external onlyMemberOwner(self, protocol, verifierId) {
        uint256 round = _currentVoteRound(protocol.phaseAddress);
        _checkDescription(description);
        _checkCandidateEligibility(self, protocol.stakeAddress, tokenAddress, round, actionId, verifierId);
        _checkAcceptingVotes(self, tokenAddress, round, actionId, verifierId);
        GroupActionStorage.VerifierCandidate storage candidate = self.verifierCandidates[tokenAddress][actionId][verifierId];
        uint256 effectiveRound = round + 1;
        if (keccak256(bytes(_descriptionAtRound(candidate, effectiveRound))) == keccak256(bytes(description))) return;
        _recordScheduledDescription(candidate, effectiveRound);
        candidate.scheduledDescriptionRound = effectiveRound;
        candidate.scheduledDescription = description;
        emit IGroupActionVerifyEvents.VerifierCandidateDescriptionUpdated({
            tokenAddress: tokenAddress,
            actionId: actionId,
            verifierId: verifierId,
            effectiveRound: effectiveRound,
            description: description
        });
    }

    function exitVerifierCandidate(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId
    ) external onlyMemberOwner(self, protocol, verifierId) {
        uint256 round = IPhase(protocol.phaseAddress).currentPhase();
        if (!self.verifierCandidateIds[tokenAddress][actionId].remove(round, verifierId)) {
            revert IGroupActionVerifyErrors.VerifierNotCandidate(verifierId);
        }
        emit IGroupActionVerifyEvents.VerifierCandidateExited({
            tokenAddress: tokenAddress,
            actionId: actionId,
            verifierId: verifierId,
            round: round
        });
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function withdrawVerifierStake(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId
    ) external onlyMemberOwner(self, protocol, verifierId) {
        uint256 round = IPhase(protocol.phaseAddress).currentPhase();
        VerifierStakeWithdrawalStatus memory status = _withdrawalStatus(self, tokenAddress, round, actionId, verifierId);
        if (status.blocker == VerifierStakeWithdrawalBlocker.NoOutstandingVerifierStake) {
            revert IGroupActionVerifyErrors.NoOutstandingVerifierStake(verifierId);
        }
        if (status.blocker == VerifierStakeWithdrawalBlocker.VerifierCandidateStillListed) {
            revert IGroupActionVerifyErrors.VerifierCandidateStillListed(verifierId);
        }
        if (status.blocker == VerifierStakeWithdrawalBlocker.VerifierLeadingCurrentRound) {
            revert IGroupActionVerifyErrors.VerifierLeadingCurrentRound(verifierId, round);
        }
        if (status.blocker == VerifierStakeWithdrawalBlocker.VerifierDutiesPending) {
            revert IGroupActionVerifyErrors.VerifierDutiesPending(verifierId, status.pendingRounds[0]);
        }
        delete self.verifierCandidates[tokenAddress][actionId][verifierId].stakeStartRound;
        uint256 stakeAmount = status.punishmentAmount + status.refundAmount;
        if (stakeAmount != 0) {
            uint256 joinRound = ActionRoundAxis.joinRoundAtPhase(round);
            self.totalVerifierStakeHistory[tokenAddress].decrease(joinRound, stakeAmount);
            self.verifierStakeHistoryByVerifierId[tokenAddress][verifierId].decrease(joinRound, stakeAmount);
        }
        if (status.punishmentAmount != 0) ILOVE20Token(tokenAddress).burn(status.punishmentAmount);
        if (status.refundAmount != 0) IERC20(tokenAddress).safeTransfer(msg.sender, status.refundAmount);
        emit IGroupActionVerifyEvents.VerifierStakeWithdrawn({
            tokenAddress: tokenAddress,
            actionId: actionId,
            verifierId: verifierId,
            round: round,
            stakeStartRound: status.stakeStartRound,
            refundedAmount: status.refundAmount,
            burnedAmount: status.punishmentAmount,
            failedRounds: status.failedRounds
        });
    }

    function verifierStakeWithdrawalStatus(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 phase,
        uint256 actionId,
        uint256 verifierId
    ) external view returns (VerifierStakeWithdrawalStatus memory) {
        return _withdrawalStatus(self, tokenAddress, phase, actionId, verifierId);
    }

    function totalVerifierStakeByRound(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round
    ) external view returns (uint256) {
        return self.totalVerifierStakeHistory[tokenAddress].value(round);
    }

    function totalVerifierStakeByRoundByVerifierId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 verifierId
    ) external view returns (uint256) {
        return self.verifierStakeHistoryByVerifierId[tokenAddress][verifierId].value(round);
    }

    function verifierCandidateByRound(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 verifierId
    ) external view returns (bool listed, string memory description) {
        listed = self.verifierCandidateIds[tokenAddress][actionId].containsByRound(verifierId, round);
        if (listed || self.voteAmountByVerifierId[tokenAddress][actionId][round][verifierId] != 0) {
            description = _descriptionAtRound(self.verifierCandidates[tokenAddress][actionId][verifierId], round);
        }
    }

    function verifierCandidateIdsByRound(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory verifierIds, uint256 totalCount) {
        return self.verifierCandidateIds[tokenAddress][actionId].valuesByRound(round, offset, limit, reverse);
    }

    function votedVerifierIdsByRound(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory verifierIds, uint256 totalCount) {
        return Pagination.paginate(self.votedVerifierIds[tokenAddress][actionId][round], offset, limit, reverse);
    }

    function voteAmountsByVerifierIds(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256[] calldata verifierIds
    ) external view returns (uint256[] memory voteAmounts) {
        mapping(uint256 => uint256) storage tally = self.voteAmountByVerifierId[tokenAddress][actionId][round];
        voteAmounts = new uint256[](verifierIds.length);
        for (uint256 i = 0; i < verifierIds.length; ++i) {
            voteAmounts[i] = tally[verifierIds[i]];
        }
    }

    function voterIdsByVerifierId(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 verifierId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory voterIds, uint256[] memory voteAmounts, uint256 totalCount) {
        (voterIds, totalCount) = self.voterIdsByVerifierId[tokenAddress][actionId][round][verifierId]
            .values(offset, limit, reverse);
        mapping(uint256 => uint256) storage tally = self.voteAmountByVerifierIdByVoterId[tokenAddress][actionId][round][verifierId];
        voteAmounts = new uint256[](voterIds.length);
        for (uint256 i = 0; i < voterIds.length; ++i) {
            voteAmounts[i] = tally[voterIds[i]];
        }
    }

    function verificationSchema(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 actionId
    ) external view returns (string[] memory keys, string[] memory descriptions) {
        return (self.verificationKeysByActionId[tokenAddress][actionId], self.verificationDescriptionsByActionId[tokenAddress][actionId]);
    }

    function verificationInfosByRound(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (string[] memory keys, string[] memory values) {
        return _verificationValues(self, tokenAddress, round, actionId, memberId);
    }

    function onProposalVoted(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 voterId,
        uint256 voteAmount,
        bytes calldata voteData
    ) external {
        if (voteData.length == 0) return;
        if (voteData.length != VERIFIER_VOTE_DATA_BYTES) {
            revert IGroupActionExecutorErrors.InvalidVoteDataLength(voteData.length, VERIFIER_VOTE_DATA_BYTES);
        }
        uint256 verifierId = abi.decode(voteData, (uint256));
        // The Core Vote callback supplies the current vote round.
        _checkAcceptingVotes(self, tokenAddress, round, actionId, verifierId);
        if (voteAmount == 0) return;

        mapping(uint256 => uint256) storage tally = self.voteAmountByVerifierId[tokenAddress][actionId][round];
        uint256 previousAmount = tally[verifierId];
        if (previousAmount == 0) self.votedVerifierIds[tokenAddress][actionId][round].push(verifierId);
        uint256 voteAmountTotal = previousAmount + voteAmount;
        tally[verifierId] = voteAmountTotal;
        self.voterIdsByVerifierId[tokenAddress][actionId][round][verifierId].add(voterId);
        self.voteAmountByVerifierIdByVoterId[tokenAddress][actionId][round][verifierId][voterId] += voteAmount;
        _updateElectedVerifier(self, tokenAddress, round, actionId, verifierId);
        emit IGroupActionVerifyEvents.VerifierVoteRecorded({
            tokenAddress: tokenAddress,
            actionId: actionId,
            voterId: voterId,
            round: round,
            verifierId: verifierId,
            voteAmountAdded: voteAmount,
            voteAmountTotal: voteAmountTotal
        });
    }

    function _withdrawalStatus(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 phase,
        uint256 actionId,
        uint256 verifierId
    ) private view returns (VerifierStakeWithdrawalStatus memory status) {
        status.stakeStartRound = self.verifierCandidates[tokenAddress][actionId][verifierId].stakeStartRound;
        if (status.stakeStartRound == 0) {
            status.blocker = VerifierStakeWithdrawalBlocker.NoOutstandingVerifierStake;
            return status;
        }
        RecentDuties memory duties = _recentDuties(self, tokenAddress, phase, actionId, verifierId);
        status.pendingRounds = _dutyRounds(duties.pendingRounds, duties.pendingCount);
        status.failedRounds = _dutyRounds(duties.failedRounds, duties.failedCount);
        uint256 stakeAmount = self.requiredVerifierStakeByActionId[tokenAddress][actionId];
        status.punishmentAmount = Math.mulDiv(
            stakeAmount,
            self.verifierPunishmentRatioByActionId[tokenAddress][actionId] * duties.failedCount,
            MAX_VERIFIER_DUTIES * GroupActionStorage.PRECISION
        );
        status.refundAmount = stakeAmount - status.punishmentAmount;
        if (self.verifierCandidateIds[tokenAddress][actionId].contains(verifierId)) {
            status.blocker = VerifierStakeWithdrawalBlocker.VerifierCandidateStillListed;
        } else if (self.electedVerifierId[tokenAddress][actionId][phase] == verifierId) {
            status.blocker = VerifierStakeWithdrawalBlocker.VerifierLeadingCurrentRound;
        } else if (duties.pendingCount != 0) {
            status.blocker = VerifierStakeWithdrawalBlocker.VerifierDutiesPending;
        } else {
            status.canWithdraw = true;
        }
    }

    function _dutyRounds(uint256[MAX_VERIFIER_DUTIES] memory buffer, uint256 count)
        private pure returns (uint256[] memory rounds)
    {
        rounds = new uint256[](count);
        for (uint256 i = 0; i < count; ++i) rounds[i] = buffer[i];
    }

    function _finalizedWinCount(uint256[] storage history, uint256 phase) private view returns (uint256 count) {
        count = history.length;
        if (count != 0 && history[count - 1] >= phase) --count;
    }

    function _recentDuties(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 phase,
        uint256 actionId,
        uint256 verifierId
    ) private view returns (RecentDuties memory duties) {
        GroupActionStorage.VerifierCandidate storage candidate = self.verifierCandidates[tokenAddress][actionId][verifierId];
        uint256[] storage history = candidate.electedRounds;
        uint256 stakeStartRound = candidate.stakeStartRound;
        uint256 count = _finalizedWinCount(history, phase);
        uint256 start = count > MAX_VERIFIER_DUTIES ? count - MAX_VERIFIER_DUTIES : 0;
        // A fourth win can only occur after the first duty has resolved. The voting check keeps a
        // failed duty from being displaced by a later win while the same stake is outstanding.
        for (uint256 i = start; i < count; ++i) {
            uint256 round = history[i];
            if (round < stakeStartRound) continue;
            VerifierElectionStatus status = _dutyStatus(self, tokenAddress, phase, round, actionId);
            if (status == VerifierElectionStatus.Pending) duties.pendingRounds[duties.pendingCount++] = round;
            if (status == VerifierElectionStatus.Failed) duties.failedRounds[duties.failedCount++] = round;
        }
    }

    function _dutyStatus(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 phase,
        uint256 round,
        uint256 actionId
    ) private view returns (VerifierElectionStatus) {
        // The winner is known after voting in R. The roster freezes after joining in R+1.
        if (round >= ActionRoundAxis.joinRoundAtPhase(phase)) return VerifierElectionStatus.Pending;
        if (self.roundVerified[tokenAddress][actionId][round]) return VerifierElectionStatus.Completed;
        if (self.groupIdsByRound[tokenAddress][actionId].countByRound(round) == 0) return VerifierElectionStatus.NotRequired;
        if (round >= GroupActionRoundAxis.verifyRoundAtPhase(phase)) return VerifierElectionStatus.Pending;
        return VerifierElectionStatus.Failed;
    }

    function _checkAcceptingVotes(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 verifierId
    ) private view {
        if (!self.verifierCandidateIds[tokenAddress][actionId].contains(verifierId)) {
            revert IGroupActionVerifyErrors.VerifierNotCandidate(verifierId);
        }
        RecentDuties memory duties = _recentDuties(self, tokenAddress, round, actionId, verifierId);
        if (duties.failedCount != 0) {
            revert IGroupActionVerifyErrors.VerifierOverdue(verifierId, duties.failedRounds[0]);
        }
    }

    function _scoreBatch(
        GroupActionStorage.Layout storage self,
        OriginSubmission memory submission,
        uint256 round,
        uint256 memberCount,
        uint256[] calldata originScores
    ) internal returns (bool groupVerified) {
        (uint256[] memory memberIds,) = _memberIds(
            self,
            submission.tokenAddress,
            round,
            submission.actionId,
            submission.groupId,
            submission.startIndex,
            originScores.length
        );
        uint256 batchTotal = _scoreMembers(self, submission, round, memberIds, originScores);
        uint256 groupScore =
            self.finalScoreByGroupId[submission.tokenAddress][submission.actionId][round][submission.groupId] + batchTotal;
        self.finalScoreByGroupId[submission.tokenAddress][submission.actionId][round][submission.groupId] = groupScore;
        self.totalActionFinalScore[submission.tokenAddress][submission.actionId][round] += batchTotal;
        uint256 newVerifiedCount = submission.startIndex + originScores.length;
        self.verifiedMemberCountByGroupId[submission.tokenAddress][submission.actionId][round][submission.groupId] = newVerifiedCount;
        groupVerified = _markGroupVerified(self, submission.tokenAddress, round, submission.actionId, newVerifiedCount, memberCount);
        if (groupVerified && groupScore != 0) {
            self.verifiedActionIdsByGroupId[submission.tokenAddress][round][submission.groupId].push(submission.actionId);
        }
    }

    function _scoreMembers(
        GroupActionStorage.Layout storage self,
        OriginSubmission memory submission,
        uint256 round,
        uint256[] memory memberIds,
        uint256[] calldata originScores
    ) private returns (uint256 batchTotal) {
        BatchScoring memory batch;
        batch.round = round;
        batch.traceDepth = self.providerTraceDepthByActionId[submission.tokenAddress][submission.actionId];

        uint256[MAX_PROVIDER_LAYERS] memory ownerRemainder;
        GroupActionStorage.ProviderScores storage scores =
            self.providerScoresByGroupId[submission.tokenAddress][submission.actionId][round][submission.groupId];
        ScoredMember memory member;
        for (uint256 i = 0; i < originScores.length; ++i) {
            member.memberId = memberIds[i];
            member.originScore = originScores[i];
            (member.weighted, member.amount) = _scoreMember(
                self, submission.tokenAddress, round, submission.actionId, member.memberId, member.originScore
            );
            batchTotal += member.weighted;
            if (member.weighted != 0 && batch.traceDepth != 0) {
                _recordProviderScores(self, submission, batch, scores, member, ownerRemainder);
            }
        }
        if (batchTotal != 0) _recordOwnerScores(self, submission, batch, scores, ownerRemainder);
    }

    function _recordProviderScores(
        GroupActionStorage.Layout storage self,
        OriginSubmission memory submission,
        BatchScoring memory batch,
        GroupActionStorage.ProviderScores storage scores,
        ScoredMember memory member,
        uint256[MAX_PROVIDER_LAYERS] memory ownerRemainder
    ) private {
        ProviderTrace memory trace;
        trace.groupId = submission.groupId;
        // Load-bearing: the member already belongs to the closed join-round snapshot, which fixes the first hop.
        trace.currentProviderId = self.providerAttribution[trace.groupId][member.memberId].providerId;
        if (trace.currentProviderId == 0) trace.currentProviderId = trace.groupId;
        trace.verifiedRound = batch.round;
        trace.path[0] = member.memberId;
        trace.pathLength = 1;
        for (uint256 layer = 0; layer < batch.traceDepth; ++layer) {
            uint256 providerId = trace.currentProviderId;
            if (providerId == trace.groupId) {
                ownerRemainder[layer] += member.weighted;
            } else {
                uint256 own = _effectiveProviderOwn(self, submission, batch, providerId);
                uint256 providerScore = Math.min(member.amount, own) * member.originScore;
                if (providerScore != 0) {
                    scores.scoreByProviderIdAtLayer[layer][providerId] += providerScore;
                    _recordPositiveProvider(self, submission, batch.round, scores, providerId);
                }
                ownerRemainder[layer] += member.weighted - providerScore;
            }
            if (layer + 1 < batch.traceDepth && providerId != trace.groupId) {
                trace.path[trace.pathLength++] = providerId;
                trace.currentProviderId = _nextProviderId(self, trace);
            }
        }
    }

    function _effectiveProviderOwn(
        GroupActionStorage.Layout storage self,
        OriginSubmission memory submission,
        BatchScoring memory batch,
        uint256 providerId
    ) private view returns (uint256 own) {
        uint256 slot = providerId % PROVIDER_OWN_CACHE_SIZE;
        uint256 insertSlot = PROVIDER_OWN_CACHE_SIZE;
        for (uint256 probe = 0; probe < PROVIDER_OWN_CACHE_SIZE; ++probe) {
            ProviderOwn memory entry = batch.providerOwnCache[slot];
            if (entry.providerId == providerId) return entry.amount;
            if (entry.providerId == 0) {
                insertSlot = slot;
                break;
            }
            slot = slot + 1 == PROVIDER_OWN_CACHE_SIZE ? 0 : slot + 1;
        }

        // Load-bearing: own history has no group key. Both histories must be read at the verified round.
        if (self.groupHistoryByMemberId[submission.tokenAddress][submission.actionId][providerId].value(batch.round)
            == submission.groupId)
        {
            own = self.ownAmountHistoryByMemberId[submission.tokenAddress][submission.actionId][providerId].value(batch.round);
        }
        if (insertSlot != PROVIDER_OWN_CACHE_SIZE) {
            ProviderOwn memory entry = batch.providerOwnCache[insertSlot];
            entry.providerId = providerId;
            entry.amount = own;
        }
    }

    function _recordOwnerScores(
        GroupActionStorage.Layout storage self,
        OriginSubmission memory submission,
        BatchScoring memory batch,
        GroupActionStorage.ProviderScores storage scores,
        uint256[MAX_PROVIDER_LAYERS] memory ownerRemainder
    ) private {
        bool ownerRecorded = false;
        uint256 groupId = submission.groupId;
        for (uint256 layer = 0; layer < batch.traceDepth; ++layer) {
            uint256 remainder = ownerRemainder[layer];
            if (remainder == 0) continue;
            if (!ownerRecorded) {
                _recordPositiveProvider(self, submission, batch.round, scores, groupId);
                ownerRecorded = true;
            }
            // Load-bearing: providerScoreAtLayer reads the final discounted scores, including this remainder.
            scores.scoreByProviderIdAtLayer[layer][groupId] += remainder;
        }
        if (!ownerRecorded && batch.traceDepth < MAX_PROVIDER_LAYERS) {
            // Untraced layers give the owner the group's score without storing a score per layer.
            _recordPositiveProvider(self, submission, batch.round, scores, groupId);
        }
    }

    function _recordPositiveProvider(
        GroupActionStorage.Layout storage self,
        OriginSubmission memory submission,
        uint256 round,
        GroupActionStorage.ProviderScores storage scores,
        uint256 providerId
    ) private {
        if (scores.providerRecorded[providerId]) return;
        scores.providerRecorded[providerId] = true;
        self.providerIdsByGroupIdByActionId[submission.tokenAddress][round][submission.actionId][submission.groupId]
            .push(providerId);
        if (providerId != submission.groupId) _recordProviderRewardSource(self, submission, round, providerId);
    }

    function _nextProviderId(
        GroupActionStorage.Layout storage self,
        ProviderTrace memory trace
    ) private view returns (uint256) {
        GroupActionStorage.ProviderAttribution storage currentAttribution =
            self.providerAttribution[trace.groupId][trace.currentProviderId];
        uint256 upstreamId = currentAttribution.providerId;
        // Load-bearing: joins record `currentJoinRound = phase - 1` and scores are only submitted at
        // `phase - 2` (`GroupActionRoundAxis`), while `Phase` appends future segments and never moves a
        // past boundary — so the verified round's join window is closed, and an edge formed afterwards
        // carries a strictly later round.
        if (upstreamId == 0 || currentAttribution.joinedRound > trace.verifiedRound) {
            return trace.groupId;
        }
        if (_containsProvider(trace.path, trace.pathLength, upstreamId)) return trace.groupId;
        return upstreamId;
    }

    function _containsProvider(
        uint256[PROVIDER_TRACE_PATH_LENGTH] memory providerPath,
        uint256 providerPathLength,
        uint256 providerId
    ) private pure returns (bool) {
        for (uint256 i = 0; i < providerPathLength; ++i) {
            if (providerPath[i] == providerId) return true;
        }
        return false;
    }

    function _recordProviderRewardSource(
        GroupActionStorage.Layout storage self,
        OriginSubmission memory submission,
        uint256 round,
        uint256 providerId
    ) private {
        uint256[] storage actionIds =
            self.providerActionIdsByGroupIdByProviderId[submission.tokenAddress][round][providerId][submission.groupId];
        if (actionIds.length == 0) {
            self.providerGroupIdsByProviderId[submission.tokenAddress][round][providerId].push(submission.groupId);
        }
        actionIds.push(submission.actionId);
    }

    function _markGroupVerified(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 verifiedCount,
        uint256 memberCount
    ) internal returns (bool groupVerified) {
        if (verifiedCount != memberCount) {
            return false;
        }
        // Load-bearing: a round only ever becomes verified through this branch, and `isRoundVerified`
        // no longer re-derives it. A missed write leaves the round unsettled forever with no revert.
        uint256 verifiedGroups = ++self.verifiedGroupCountByRound[tokenAddress][actionId][round];
        if (verifiedGroups == self.groupIdsByRound[tokenAddress][actionId].countByRound(round)) {
            self.roundVerified[tokenAddress][actionId][round] = true;
        }
        return true;
    }

    function _scoreMember(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId,
        uint256 score
    ) internal returns (uint256 weighted, uint256 amount) {
        if (score < GroupActionStorage.MAX_ORIGIN_SCORE) {
            uint256 deduction = GroupActionStorage.MAX_ORIGIN_SCORE - score;
            self.originScoreDeductionByMemberId[tokenAddress][actionId][round][memberId] = deduction;
        }
        amount = self.memberAmountAt(tokenAddress, round, actionId, memberId);
        weighted = amount * score;
    }

    function _memberIds(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 offset,
        uint256 limit
    ) internal view returns (uint256[] memory memberIds, uint256 total) {
        RoundHistoryUint256Set.Storage storage memberSet = self.memberIdsByGroupId[tokenAddress][actionId][groupId];
        return memberSet.valuesByRound(round, offset, limit, false);
    }

    function _checkElectedVerifier(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 verifierId
    ) private view {
        if (verifierId == 0 || self.electedVerifierId[tokenAddress][actionId][round] != verifierId) {
            revert IGroupActionVerifyErrors.VerifierNotElected(verifierId, round);
        }
    }

    function _updateElectedVerifier(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 verifierId
    ) private {
        uint256 previousId = self.electedVerifierId[tokenAddress][actionId][round];
        if (previousId == verifierId) return;
        mapping(uint256 => uint256) storage tally = self.voteAmountByVerifierId[tokenAddress][actionId][round];
        if (tally[verifierId] <= tally[previousId]) return;
        if (previousId != 0) self.verifierCandidates[tokenAddress][actionId][previousId].electedRounds.pop();
        self.electedVerifierId[tokenAddress][actionId][round] = verifierId;
        self.verifierCandidates[tokenAddress][actionId][verifierId].electedRounds.push(round);
    }

    function _verificationValues(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) internal view returns (string[] memory keys, string[] memory values) {
        keys = self.verificationKeysByActionId[tokenAddress][actionId];
        values = new string[](keys.length);
        for (uint256 i = 0; i < keys.length; i++) {
            values[i] = self.verificationValueHistory[tokenAddress][actionId][memberId][i].value(round);
        }
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _submitOriginScores(
        GroupActionStorage.Layout storage self,
        GroupActionStorage.Protocol memory protocol,
        OriginSubmission memory submission,
        uint256[] calldata originScores
    ) private {
        if (originScores.length == 0) {
            revert IGroupActionVerifyErrors.OriginScoresEmpty();
        }
        if (originScores.length > GroupActionStorage.MAX_VERIFICATION_BATCH) {
            revert IGroupActionVerifyErrors.VerificationBatchTooLarge(
                originScores.length, GroupActionStorage.MAX_VERIFICATION_BATCH
            );
        }
        for (uint256 i = 0; i < originScores.length; i++) {
            if (originScores[i] > GroupActionStorage.MAX_ORIGIN_SCORE) {
                revert IGroupActionVerifyErrors.ScoreLimitExceeded(
                    i, originScores[i], GroupActionStorage.MAX_ORIGIN_SCORE
                );
            }
        }

        uint256 round = GroupActionRoundAxis.currentVerifyRound(protocol.phaseAddress);
        bool groupVerified;
        {
            _checkElectedVerifier(self, submission.tokenAddress, round, submission.actionId, submission.verifierId);

            uint256 memberCount = self.memberIdsByGroupId[submission.tokenAddress][submission.actionId][submission.groupId]
                .countByRound(round);
            uint256 verifiedCount =
                self.verifiedMemberCountByGroupId[submission.tokenAddress][submission.actionId][round][submission.groupId];
            if (memberCount != 0 && verifiedCount == memberCount) {
                revert IGroupActionVerifyErrors.GroupVerificationAlreadyComplete(submission.groupId, round);
            }
            if (submission.startIndex != verifiedCount) {
                revert IGroupActionVerifyErrors.StartIndexMismatch(verifiedCount, submission.startIndex);
            }
            if (submission.startIndex + originScores.length > memberCount) {
                revert IGroupActionVerifyErrors.ScoreCountExceeded(
                    submission.startIndex, originScores.length, memberCount
                );
            }

            groupVerified = _scoreBatch(self, submission, round, memberCount, originScores);
        }

        if (groupVerified && self.roundVerified[submission.tokenAddress][submission.actionId][round]) {
            _recordGeneratedActionReward(self, protocol.mintAddress, submission, round);
        }

        emit IGroupActionVerifyEvents.OriginScoresSubmitted({
            tokenAddress: submission.tokenAddress,
            actionId: submission.actionId,
            groupId: submission.groupId,
            round: round,
            verifierId: submission.verifierId,
            startIndex: submission.startIndex,
            totalActionFinalScore: self.totalActionFinalScore[submission.tokenAddress][submission.actionId][round],
            verifiedGroupCount: self.verifiedGroupCountByRound[submission.tokenAddress][submission.actionId][round],
            roundVerified: self.roundVerified[submission.tokenAddress][submission.actionId][round],
            groupVerified: groupVerified,
            scores: originScores
        });
    }

    function _recordGeneratedActionReward(
        GroupActionStorage.Layout storage self,
        address mintAddress,
        OriginSubmission memory submission,
        uint256 round
    ) private {
        address tokenAddress = submission.tokenAddress;
        uint256 actionId = submission.actionId;
        if (self.totalActionFinalScore[tokenAddress][actionId][round] == 0) return;

        // Load-bearing: Vote totals are frozen and the proposal pool reserved before verification.
        // Verification records the qualified amount and ownership remains lazy until the first claim.
        (uint256 reward,) = ProposalReward.settlement(mintAddress, tokenAddress, round, actionId);
        if (reward == 0) return;

        self.generatedActionReward[tokenAddress][actionId][round] = reward;
        self.totalGeneratedActionReward[tokenAddress][round] += reward;
        self.totalGeneratedActionRewardByVerifierId[tokenAddress][round][submission.verifierId] += reward;
        self.actionIdsWithGeneratedActionReward[tokenAddress][round].push(actionId);
    }

    function _addVerifierCandidate(
        GroupActionStorage.Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 verifierId
    ) private {
        self.verifierCandidates[tokenAddress][actionId][verifierId].stakeStartRound = round;
        self.verifierCandidateIds[tokenAddress][actionId].add(round, verifierId);
        uint256 stakeAmount = self.requiredVerifierStakeByActionId[tokenAddress][actionId];
        if (stakeAmount == 0) return;

        uint256 joinRound = ActionRoundAxis.joinRoundAtPhase(round);
        self.totalVerifierStakeHistory[tokenAddress].increase(joinRound, stakeAmount);
        self.verifierStakeHistoryByVerifierId[tokenAddress][verifierId].increase(joinRound, stakeAmount);
        IERC20(tokenAddress).safeTransferFrom(msg.sender, address(this), stakeAmount);
        emit IGroupActionVerifyEvents.VerifierStakeDeposited({
            tokenAddress: tokenAddress,
            actionId: actionId,
            verifierId: verifierId,
            round: round,
            amount: stakeAmount
        });
    }

    function _recordScheduledDescription(GroupActionStorage.VerifierCandidate storage candidate, uint256 beforeRound)
        private
    {
        // Save effective descriptions before replacing the scheduled update. A fresh zero-vote join
        // may replace its own round's description, including an update scheduled for that round.
        uint256 scheduledRound = candidate.scheduledDescriptionRound;
        if (scheduledRound != 0 && scheduledRound < beforeRound) {
            candidate.descriptionHistory.record(scheduledRound, candidate.scheduledDescription);
        }
    }

    function _descriptionAtRound(GroupActionStorage.VerifierCandidate storage candidate, uint256 round)
        private view returns (string memory)
    {
        uint256 scheduledRound = candidate.scheduledDescriptionRound;
        if (scheduledRound != 0 && scheduledRound <= round) return candidate.scheduledDescription;
        return candidate.descriptionHistory.value(round);
    }

    function _checkDescription(string calldata description) private pure {
        uint256 descriptionLength = bytes(description).length;
        if (descriptionLength > GroupActionStorage.MAX_DESCRIPTION_BYTES) {
            revert IGroupActionExecutorErrors.DescriptionTooLong(descriptionLength, GroupActionStorage.MAX_DESCRIPTION_BYTES);
        }
    }

    function _checkCandidateRegistration(
        GroupActionStorage.Layout storage self,
        address stakeAddress,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 verifierId
    ) private view {
        _checkCandidateEligibility(self, stakeAddress, tokenAddress, round, actionId, verifierId);
        if (self.verifierCandidates[tokenAddress][actionId][verifierId].stakeStartRound != 0) {
            revert IGroupActionVerifyErrors.VerifierStakeUnsettled(verifierId);
        }
    }

    function _checkCandidateEligibility(
        GroupActionStorage.Layout storage self,
        address stakeAddress,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 verifierId
    ) private view {
        if (self.createdRoundByActionId[tokenAddress][actionId] == 0) {
            revert IActionExecutorErrors.ActionNotCreated(tokenAddress, actionId);
        }
        if (IStake(stakeAddress).govPower(tokenAddress, round, verifierId) == 0) {
            revert IGroupActionVerifyErrors.ZeroVerifierGovPower(tokenAddress, verifierId);
        }
    }

    function _currentVoteRound(address phaseAddress) private view returns (uint256 round) {
        round = IPhase(phaseAddress).currentPhase();
        if (round == 0) revert IActionExecutorErrors.RoundNotStarted(1, 0);
    }
}
