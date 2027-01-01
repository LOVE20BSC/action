// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IGroupJoin} from "./interfaces/IGroupJoin.sol";
import {RoundHistoryString} from "@libs/RoundHistoryString.sol";
import {RoundHistoryUint256} from "@libs/RoundHistoryUint256.sol";
import {RoundHistoryUint256Set} from "@libs/RoundHistoryUint256Set.sol";
import {Uint256Set} from "@libs/Uint256Set.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

library GroupActionStorage {
    using RoundHistoryUint256 for RoundHistoryUint256.History;
    using RoundHistoryUint256Set for RoundHistoryUint256Set.Storage;

    uint256 constant PRECISION = 1e18;
    uint256 constant MAX_ORIGIN_SCORE = 100;
    uint256 constant SCORES_PER_SLOT = 32;
    uint256 constant MAX_DESCRIPTION_BYTES = 1024;

    struct Protocol {
        address mintAddress;
        address memberNFTAddress;
        address phaseAddress;
        address groupMemberRelationAddress;
    }

    struct GroupVerification {
        uint256 verifiedMemberCount;
        // The frozen roster packs 32 deductions per slot. Only the verified prefix has scores.
        mapping(uint256 => uint8[SCORES_PER_SLOT]) deductionsBySlot;
        // An empty submission completes a listed group without advancing its member count.
        bool emptyGroupVerified;
    }

    struct ProviderScores {
        // Longest path actually reached, independent of the proposed upper bound.
        uint256 depth;
        // Owner score at each layer is the group score minus external attribution.
        mapping(uint256 => uint256) externalScoreByLayer;
        mapping(uint256 => mapping(uint256 => uint256)) scoreByProviderIdAtLayer;
        // One positive-score entry per Provider across all configured layers.
        mapping(uint256 => bool) providerRecorded;
    }

    struct ProviderActionRewardStats {
        uint256 processedActionCount;
        // The owner receives the full group reward at all implicit layers.
        uint256 ownerBaseline;
        // External reward, or the reduction from ownerBaseline for the owner.
        mapping(uint256 => uint256) amountByLayer;
    }

    struct GroupActionRewardStats {
        uint256 depth;
        uint256 processedActionCount;
        uint256 rewardAmount;
        mapping(uint256 => ProviderActionRewardStats) byProviderId;
    }

    struct VerifierCandidate {
        // First vote round covered by the outstanding stake. Zero means no stake to settle, even for a zero deposit.
        uint256 stakeStartRound;
        RoundHistoryString.History descriptionHistory;
        uint256 scheduledDescriptionRound;
        string scheduledDescription;
        // The current voting round can appear at the end as a provisional win.
        uint256[] electedRounds;
    }

    struct Layout {
        IGroupJoin GROUP_JOIN;
        // A configured join token guards against duplicate creation callbacks.
        mapping(address => mapping(uint256 => address)) joinTokenAddressByActionId;
        // tokenAddress => actionId => max join amount ratio (1e18 precision)
        mapping(address => mapping(uint256 => uint256)) maxJoinAmountRatioByActionId;
        // tokenAddress => actionId => fixed verifier stake required to apply
        mapping(address => mapping(uint256 => uint256)) requiredVerifierStakeByActionId;
        // Core proposals start at round 1. Zero means the action has not been created.
        mapping(address => mapping(uint256 => uint256)) createdRoundByActionId;

        // Load-bearing: verified-ness is positional — scored members are exactly the first
        // `verifiedMemberCount` slots of the round's member set. The set is written only at the current
        // join round (phase - 1) while verification runs for `phase - 2`; a later write to that round
        // would shift the prefix and silently misreport scores.
        // tokenAddress => actionId => round => groupId => verification progress and deductions
        mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => GroupVerification)))) verificationByGroupId;
        // tokenAddress => actionId => verification roster by join round. The roster
        // is the verification authority and may contain a stale group after a failed notification.
        mapping(address => mapping(uint256 => RoundHistoryUint256Set.Storage)) verificationGroupIdsByActionId;
        // Load-bearing: the roster freezes when joining closes. Completed groups cannot
        // submit again, so this count reaches the roster count exactly once.
        // tokenAddress => actionId => round => completed groups, including confirmed empty groups
        mapping(address => mapping(uint256 => mapping(uint256 => uint256))) verifiedGroupCountByRound;
        // tokenAddress => actionId => round => every listed group is processed
        mapping(address => mapping(uint256 => mapping(uint256 => bool))) roundVerified;
        // tokenAddress => actionId => round => groupId => accumulated final score
        mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => uint256)))) finalScoreByGroupId;
        // tokenAddress => actionId => round => total final score across groups
        mapping(address => mapping(uint256 => mapping(uint256 => uint256))) totalActionFinalScore;
        // tokenAddress => actionId => candidate verifier ids, by vote round
        mapping(address => mapping(uint256 => RoundHistoryUint256Set.Storage)) verifierCandidateIds;
        // tokenAddress => actionId => verifierId => description, outstanding stake period, and election history
        mapping(address => mapping(uint256 => mapping(uint256 => VerifierCandidate))) verifierCandidates;
        // tokenAddress => actionId => round => verifierId => votes cast in that round
        mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => uint256)))) voteAmountByVerifierId;
        // tokenAddress => actionId => round => verifier ids with votes, in first-vote order
        mapping(address => mapping(uint256 => mapping(uint256 => uint256[]))) votedVerifierIds;
        // tokenAddress => actionId => round => leading verifier id, final after voting closes
        mapping(address => mapping(uint256 => mapping(uint256 => uint256))) electedVerifierId;

        // tokenAddress => actionId => round => memberId => reward already settled
        mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => bool)))) memberMinted;
        // tokenAddress => actionId => round => memberId => minted amount
        mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => uint256)))) memberMintedReward;

        // Load-bearing: append-only, never removed — a round's tally stops growing when its vote
        // phase closes — so `reverse` is exactly the reverse of first-vote order (no swap-and-pop).
        // tokenAddress => actionId => round => verifierId => voter ids, in first-vote order
        mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => Uint256Set.Storage))))
            voterIdsByVerifierId;
        // tokenAddress => actionId => round => verifierId => voterId => votes that voter cast
        mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => mapping(uint256 => uint256)))))
            voteAmountByVerifierIdByVoterId;
        // tokenAddress => actionId => fixed verifier punishment ratio (1e18 precision)
        mapping(address => mapping(uint256 => uint256)) verifierPunishmentRatioByActionId;

        // tokenAddress => round => sum of rewards from fully verified actions
        mapping(address => mapping(uint256 => uint256)) totalGeneratedActionReward;
        // tokenAddress => round => verifierId => rewards from the actions verified by that verifier
        mapping(address => mapping(uint256 => mapping(uint256 => uint256))) totalGeneratedActionRewardByVerifierId;
        // tokenAddress => round => fully verified actions with positive rewards, in completion order
        mapping(address => mapping(uint256 => uint256[])) actionIdsWithGeneratedActionReward;
        // tokenAddress => actionId => round => proposal reward recorded at verification completion
        mapping(address => mapping(uint256 => mapping(uint256 => uint256))) generatedActionReward;
        // tokenAddress => actionId => round => groupId => Provider scores
        mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => ProviderScores)))) providerScoresByGroupId;
        // tokenAddress => round => groupId => actions for which the group finished verification with a positive score
        mapping(address => mapping(uint256 => mapping(uint256 => uint256[]))) verifiedActionIdsByGroupId;
        // tokenAddress => round => providerId => other groups with positive direct or indirect Provider scores
        mapping(address => mapping(uint256 => mapping(uint256 => uint256[]))) providerGroupIdsByProviderId;
        // tokenAddress => round => providerId => groupId => actions with positive direct or indirect Provider scores
        mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => uint256[]))))
            providerActionIdsByGroupIdByProviderId;
        // tokenAddress => round => actionId => groupId => positive-score Provider ids across layers
        mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => uint256[]))))
            providerIdsByGroupIdByActionId;
        // tokenAddress => total outstanding verifier collateral across actions, by join round
        mapping(address => RoundHistoryUint256.History) totalVerifierStakeHistory;
        // tokenAddress => verifierId => outstanding verifier collateral across actions, by join round
        mapping(address => mapping(uint256 => RoundHistoryUint256.History)) verifierStakeHistoryByVerifierId;

        // tokenAddress => actionId => configured number of Provider trace layers.
        mapping(address => mapping(uint256 => uint256)) providerTraceDepthByActionId;
        // tokenAddress => round => groupId => reward stats for the processed actions in a closed round.
        mapping(address => mapping(uint256 => mapping(uint256 => GroupActionRewardStats))) groupActionRewardStats;
    }

    function generatedActionRewardByGroupId(
        Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) internal view returns (uint256) {
        uint256 groupFinalScore = self.finalScoreByGroupId[tokenAddress][actionId][round][groupId];
        return generatedActionRewardFromScore(self, tokenAddress, round, actionId, groupFinalScore);
    }

    function generatedActionRewardFromScore(
        Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 score
    ) internal view returns (uint256) {
        if (score == 0) return 0;
        uint256 actionReward = self.generatedActionReward[tokenAddress][actionId][round];
        if (actionReward == 0) return 0;
        return Math.mulDiv(actionReward, score, self.totalActionFinalScore[tokenAddress][actionId][round]);
    }

    // forge-lint: disable-next-item(boolean-cst)
    function originScore(
        Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) internal view returns (uint256 score, bool verified) {
        (uint256 groupId, uint256 indexPlusOne) =
            self.GROUP_JOIN.memberPosition(tokenAddress, round, actionId, memberId);
        GroupVerification storage verification = self.verificationByGroupId[tokenAddress][actionId][round][groupId];
        if (indexPlusOne == 0 || indexPlusOne > verification.verifiedMemberCount) {
            return (0, false);
        }
        uint256 index = indexPlusOne - 1;
        uint256 deduction = verification.deductionsBySlot[index / SCORES_PER_SLOT][index % SCORES_PER_SLOT];
        return (MAX_ORIGIN_SCORE - deduction, true);
    }

    function finalScore(
        Layout storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) internal view returns (uint256 score, bool verified) {
        (score, verified) = originScore(self, tokenAddress, round, actionId, memberId);
        if (!verified) {
            // forge-lint: disable-next-line(boolean-cst)
            return (0, false);
        }
        uint256 amount = self.GROUP_JOIN.joinedAmountByMemberId(tokenAddress, round, actionId, memberId);
        // forge-lint: disable-next-line(boolean-cst)
        return (amount * score, true);
    }
}
