// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {MAX_PROVIDER_LAYERS as PROVIDER_LAYER_LIMIT} from "./ProviderIncentives.sol";
import {GroupActionStorage} from "./GroupActionStorage.sol";
import {ActionRoundAxis} from "./ActionRoundAxis.sol";
import {GroupActionRoundAxis} from "./GroupActionRoundAxis.sol";
import {GroupActionRewards} from "./GroupActionRewards.sol";
import {GroupJoinCallbacks} from "./GroupJoinCallbacks.sol";
import {IGroupJoin} from "./interfaces/IGroupJoin.sol";
import {GroupJoinContext} from "./interfaces/IGroupJoinExecutor.sol";
import {GroupActionVerify} from "./GroupActionVerify.sol";
import {ProposalReward} from "./ProposalReward.sol";
import {IGroupManagerExecutorErrors} from "./interfaces/IGroupManagerExecutor.sol";
import {ExecutorBase} from "./ExecutorBase.sol";
import {IGroupActionExecutor, GroupActionCreationParams} from "./interfaces/IGroupActionExecutor.sol";
import {VerifierElectionStatus, VerifierStakeWithdrawalStatus} from "./interfaces/IGroupActionVerify.sol";
import {MemberRewardStatus} from "./interfaces/IMemberRewardExecutor.sol";
import {IPhase} from "@core/interfaces/IPhase.sol";
import {IVote} from "@core/interfaces/IVote.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract GroupActionExecutor is IGroupActionExecutor, ExecutorBase {
    uint256 public constant MAX_PROVIDER_LAYERS = PROVIDER_LAYER_LIMIT;

    GroupActionStorage.Layout internal _layout;
    address public immutable override GROUP_MANAGER_ADDRESS;
    address public immutable GROUP_MEMBER_RELATION_ADDRESS;

    // forge-lint: disable-next-item(missing-zero-check)
    constructor(address mintAddress, address groupJoinAddress)
        ExecutorBase(mintAddress)
    {
        _layout.GROUP_JOIN = IGroupJoin(groupJoinAddress);
        GROUP_MANAGER_ADDRESS = _layout.GROUP_JOIN.GROUP_MANAGER_ADDRESS();
        GROUP_MEMBER_RELATION_ADDRESS = _layout.GROUP_JOIN.GROUP_MEMBER_RELATION_ADDRESS();
    }

    function GROUP_JOIN_ADDRESS() external view returns (address groupJoinAddress) {
        return address(_layout.GROUP_JOIN);
    }

    modifier onlyGroupJoin() {
        if (msg.sender != address(_layout.GROUP_JOIN)) revert NotGroupJoin(msg.sender);
        _;
    }

    modifier onlyGroupManager() {
        if (msg.sender != GROUP_MANAGER_ADDRESS) revert IGroupManagerExecutorErrors.NotGroupManager(msg.sender);
        _;
    }

    function _protocol() internal view returns (GroupActionStorage.Protocol memory protocol) {
        protocol.mintAddress = MINT_ADDRESS;
        protocol.memberNFTAddress = MEMBER_NFT_ADDRESS;
        protocol.phaseAddress = PHASE_ADDRESS;
        protocol.groupMemberRelationAddress = GROUP_MEMBER_RELATION_ADDRESS;
    }

    function joinTokenAddress(
        address tokenAddress,
        uint256 actionId
    ) external view returns (address joinedTokenAddress) {
        return _layout.joinTokenAddressByActionId[tokenAddress][actionId];
    }

    function requiredGroupActivationStakeAmount(address tokenAddress, uint256 actionId)
        external
        view
        override
        returns (uint256)
    {
        return _layout.requiredGroupActivationStakeAmountByActionId[tokenAddress][actionId];
    }

    function onGroupActivated(
        address tokenAddress,
        uint256 phase,
        uint256 actionId,
        uint256 groupId,
        uint256
    ) external override onlyGroupManager {
        uint256 round = ActionRoundAxis.joinRoundAtPhase(phase);
        if (round != 0 && _layout.GROUP_JOIN.joinedAmountByGroupId(tokenAddress, round, actionId, groupId) != 0) {
            GroupActionVerify.addVerificationGroup(_layout, tokenAddress, round, actionId, groupId);
        }
    }

    function onGroupDeactivated(
        address tokenAddress,
        uint256 phase,
        uint256 actionId,
        uint256 groupId,
        uint256
    ) external override onlyGroupManager {
        GroupActionVerify.removeVerificationGroup(
            _layout, tokenAddress, ActionRoundAxis.joinRoundAtPhase(phase), actionId, groupId
        );
    }

    function maxJoinAmountRatio(address tokenAddress, uint256 actionId) external view returns (uint256) {
        return _layout.maxJoinAmountRatioByActionId[tokenAddress][actionId];
    }

    function isGroupActionCreated(address tokenAddress, uint256 actionId) external view returns (bool) {
        return _layout.createdRoundByActionId[tokenAddress][actionId] != 0;
    }

    function requiredVerifierStake(address tokenAddress, uint256 actionId) external view returns (uint256) {
        return _layout.requiredVerifierStakeByActionId[tokenAddress][actionId];
    }

    function verifierPunishmentRatio(address tokenAddress, uint256 actionId) external view returns (uint256) {
        return _layout.verifierPunishmentRatioByActionId[tokenAddress][actionId];
    }

    function providerTraceDepth(address tokenAddress, uint256 actionId) external view returns (uint256) {
        return _layout.providerTraceDepthByActionId[tokenAddress][actionId];
    }

    function currentVerifyRound() external view returns (uint256) {
        return GroupActionRoundAxis.currentVerifyRoundAtPhase(_currentPhase());
    }

    function generatedActionRewardByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (uint256) {
        return GroupActionStorage.generatedActionRewardByGroupId(_layout, tokenAddress, round, actionId, groupId);
    }

    function providerScoreAtLayer(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 score, uint256 groupFinalScore) {
        return GroupActionRewards.providerScoreAtLayer(
            _layout, tokenAddress, round, actionId, groupId, providerId, layer
        );
    }

    function providerIdsWithPositiveScoreByActionIdByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory providerIds, uint256 totalCount) {
        return GroupActionRewards.providerIdsWithPositiveScoreByActionIdByGroupId(
            _layout, tokenAddress, round, actionId, groupId, offset, limit, reverse
        );
    }

    function groupIdsWithProviderRewardByProviderId(
        address tokenAddress,
        uint256 round,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return GroupActionRewards.groupIdsWithProviderRewardByProviderId(
            _layout, tokenAddress, round, providerId, offset, limit, reverse
        );
    }

    function actionIdsWithProviderRewardByGroupIdByProviderId(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        return GroupActionRewards.actionIdsWithProviderRewardByGroupIdByProviderId(
            _layout, tokenAddress, round, groupId, providerId, offset, limit, reverse
        );
    }

    function generatedActionReward(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (uint256) {
        return _layout.generatedActionReward[tokenAddress][actionId][round];
    }

    function totalGeneratedActionReward(
        address tokenAddress,
        uint256 round
    ) external view returns (uint256) {
        return _layout.totalGeneratedActionReward[tokenAddress][round];
    }

    function totalGeneratedActionRewardByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 groupId
    ) external view returns (uint256 rewardAmount) {
        return GroupActionRewards.totalGeneratedActionRewardByGroupId(_layout, tokenAddress, round, groupId);
    }

    function totalProviderGeneratedActionRewardsByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId
    ) external view returns (uint256[] memory rewardsByLayer) {
        return GroupActionRewards.totalProviderGeneratedActionRewardsByGroupId(
            _layout, tokenAddress, round, groupId, providerId
        );
    }

    function totalProviderGeneratedActionRewardByGroupIdByLayer(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 attributedRewardAmount) {
        return GroupActionRewards.totalProviderGeneratedActionRewardByGroupIdByLayer(
            _layout, tokenAddress, round, groupId, providerId, layer
        );
    }

    function totalProviderGeneratedActionRewardsByGroupIdByLayers(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata layers
    ) external view returns (uint256[] memory rewardAmounts) {
        return GroupActionRewards.totalProviderGeneratedActionRewardsByGroupIdByLayers(
            _layout, tokenAddress, round, groupId, providerId, layers
        );
    }

    function providerGeneratedActionRewardsByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId
    ) external view returns (uint256 traceDepth, uint256[] memory rewardsByLayer) {
        return GroupActionRewards.providerGeneratedActionRewardsByGroupId(
            _layout, tokenAddress, round, actionId, groupId, providerId
        );
    }

    function providerGeneratedActionRewardByGroupIdByLayer(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 attributedRewardAmount) {
        return GroupActionRewards.providerGeneratedActionRewardByGroupIdByLayer(
            _layout, tokenAddress, round, actionId, groupId, providerId, layer
        );
    }

    function providerGeneratedActionRewardsByGroupIdByLayers(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata layers
    ) external view returns (uint256[] memory rewardAmounts) {
        return GroupActionRewards.providerGeneratedActionRewardsByGroupIdByLayers(
            _layout, tokenAddress, round, actionId, groupId, providerId, layers
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function prepareGeneratedGroupActionRewardStats(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256 maxActions
    ) external returns (uint256 processedActionCount, uint256 totalActionCount) {
        return GroupActionRewards.prepareGeneratedGroupActionRewardStats(
            _layout, PHASE_ADDRESS, tokenAddress, round, groupId, providerId, maxActions
        );
    }

    function totalGeneratedActionRewardByProviderIdByLayer(
        address tokenAddress,
        uint256 round,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 attributedRewardAmount) {
        return GroupActionRewards.totalGeneratedActionRewardByProviderIdByLayer(
            _layout, tokenAddress, round, providerId, layer
        );
    }

    function totalGeneratedActionRewardByVerifierId(
        address tokenAddress,
        uint256 round,
        uint256 verifierId
    ) external view returns (uint256) {
        return _layout.totalGeneratedActionRewardByVerifierId[tokenAddress][round][verifierId];
    }

    function actionIdsWithGeneratedActionReward(
        address tokenAddress,
        uint256 round,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        return GroupActionRewards.actionIdsWithGeneratedActionReward(_layout, tokenAddress, round, offset, limit, reverse);
    }

    function onProposalCreated(
        address tokenAddress,
        uint256 proposalId,
        bytes calldata creationData
    ) external override onlySubmit {
        if (_layout.joinTokenAddressByActionId[tokenAddress][proposalId] != address(0)) {
            revert AlreadyCreated(tokenAddress, proposalId);
        }
        // Only decoding failures are translated. Creation and registration errors propagate unchanged.
        try this.decodeCreationParams(creationData) returns (GroupActionCreationParams memory params) {
            _createAction(tokenAddress, proposalId, params);
        } catch {
            revert InvalidGroupActionCreationData(creationData.length);
        }
    }

    function decodeCreationParams(bytes calldata creationData)
        external
        pure
        returns (GroupActionCreationParams memory params)
    {
        return abi.decode(creationData, (GroupActionCreationParams));
    }

    // GroupActionCreated below records the full configuration after registration succeeds.
    // forge-lint: disable-next-item(missing-events-access-control)
    function _createAction(address tokenAddress, uint256 actionId, GroupActionCreationParams memory params) private {
        if (params.providerTraceDepth > MAX_PROVIDER_LAYERS) {
            revert ProviderTraceDepthExceeded(params.providerTraceDepth, MAX_PROVIDER_LAYERS);
        }
        if (params.maxJoinAmountRatio > GroupActionStorage.PRECISION) {
            revert InvalidMaxJoinAmountRatio(params.maxJoinAmountRatio);
        }
        if (params.verifierPunishmentRatio == 0 || params.verifierPunishmentRatio >= GroupActionStorage.PRECISION) {
            revert InvalidVerifierPunishmentRatio(params.verifierPunishmentRatio);
        }

        if (params.minJoinAmount == 0) revert ZeroMinJoinAmount();
        _layout.joinTokenAddressByActionId[tokenAddress][actionId] = params.joinTokenAddress;
        // Fixed at action creation. GroupManager records the amount paid by each group for its refund.
        _layout.requiredGroupActivationStakeAmountByActionId[tokenAddress][actionId] = params.activationStakeAmount;
        _layout.maxJoinAmountRatioByActionId[tokenAddress][actionId] = params.maxJoinAmountRatio;
        _layout.requiredVerifierStakeByActionId[tokenAddress][actionId] = params.verifierStakeAmount;
        _layout.verifierPunishmentRatioByActionId[tokenAddress][actionId] = params.verifierPunishmentRatio;
        _layout.providerTraceDepthByActionId[tokenAddress][actionId] = params.providerTraceDepth;
        _layout.createdRoundByActionId[tokenAddress][actionId] = _currentPhase();

        _layout.GROUP_JOIN.registerAction(
            tokenAddress,
            actionId,
            params.joinTokenAddress,
            params.minJoinAmount,
            params.verificationKeys,
            params.verificationDescriptions,
            // Load-bearing: the roster callbacks assume only first joins and last exits reach them.
            GroupJoinCallbacks.FIRST_MEMBER_JOIN | GroupJoinCallbacks.LAST_MEMBER_EXIT
        );
        emit GroupActionCreated({
            tokenAddress: tokenAddress,
            actionId: actionId,
            joinTokenAddress: params.joinTokenAddress,
            activationStakeAmount: params.activationStakeAmount,
            minJoinAmount: params.minJoinAmount,
            maxJoinAmountRatio: params.maxJoinAmountRatio,
            verifierStakeAmount: params.verifierStakeAmount,
            verifierPunishmentRatio: params.verifierPunishmentRatio,
            providerTraceDepth: params.providerTraceDepth,
            verificationKeys: params.verificationKeys,
            verificationDescriptions: params.verificationDescriptions
        });
    }

    function onProposalVoted(
        address tokenAddress,
        uint256 round,
        uint256 proposalId,
        uint256 voterId,
        uint256 voteAmount,
        bytes calldata voteData
    ) external override onlyVote {
        GroupActionVerify.onProposalVoted(_layout, tokenAddress, round, proposalId, voterId, voteAmount, voteData);
    }

    function isGroupMember(uint256 groupId, uint256 memberId) external view returns (bool) {
        return _layout.GROUP_JOIN.isGroupMember(groupId, memberId);
    }

    function isJoined(address tokenAddress, uint256 actionId, uint256 memberId) external view returns (bool joined) {
        return _layout.createdRoundByActionId[tokenAddress][actionId] != 0
            && _layout.GROUP_JOIN.isJoined(tokenAddress, actionId, memberId);
    }

    function onGroupActionJoined(GroupJoinContext calldata context, bool, string[] calldata) external onlyGroupJoin {
        GroupActionVerify.addVerificationGroup(
            _layout, context.tokenAddress, context.round, context.actionId, context.groupId
        );
    }

    function onGroupActionExited(GroupJoinContext calldata context, bool) external onlyGroupJoin {
        GroupActionVerify.removeVerificationGroup(
            _layout, context.tokenAddress, context.round, context.actionId, context.groupId
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function submitOriginScores(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId,
        uint256 groupId,
        uint256 startIndex,
        uint256[] calldata originScores
    ) external {
        GroupActionVerify.submitOriginScores(
            _layout, _protocol(), tokenAddress, actionId, verifierId, groupId, startIndex, originScores
        );
    }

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
        )
    {
        return GroupActionVerify.originScore(_layout, tokenAddress, round, actionId, memberId);
    }

    function finalScore(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256 score, bool verified) {
        return GroupActionVerify.finalScore(_layout, tokenAddress, round, actionId, memberId);
    }

    function totalActionFinalScore(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (uint256 score) {
        return _layout.totalActionFinalScore[tokenAddress][actionId][round];
    }

    function verificationGroupIdsByActionId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        _checkJoinRound(round);
        return GroupActionVerify.verificationGroupIdsByActionId(
            _layout, tokenAddress, round, actionId, offset, limit, reverse
        );
    }

    function verifiedMemberCount(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (uint256) {
        return _layout.verificationByGroupId[tokenAddress][actionId][round][groupId].verifiedMemberCount;
    }

    function isGroupVerified(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (bool verified) {
        GroupActionStorage.GroupVerification storage verification =
            _layout.verificationByGroupId[tokenAddress][actionId][round][groupId];
        uint256 verifiedCount = verification.verifiedMemberCount;
        if (verifiedCount == 0) return verification.emptyGroupVerified;
        (, uint256 memberCount) =
            _layout.GROUP_JOIN.memberIdsByGroupId(tokenAddress, round, actionId, groupId, 0, 0, false);
        return verifiedCount == memberCount;
    }

    function isRoundVerified(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (bool) {
        return _layout.roundVerified[tokenAddress][actionId][round];
    }

    function verifierElectionByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (uint256 verifierId, uint256 voteAmount, VerifierElectionStatus status) {
        return GroupActionVerify.verifierElectionByRound(_layout, tokenAddress, _currentPhase(), round, actionId);
    }

    function electedRoundsByVerifierId(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory rounds, uint256 totalCount) {
        return GroupActionVerify.electedRoundsByVerifierId(
            _layout, tokenAddress, actionId, verifierId, _currentPhase(), offset, limit, reverse
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function joinVerifierCandidate(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId,
        string calldata description
    ) external nonReentrant {
        GroupActionVerify.joinVerifierCandidate(_layout, _protocol(), tokenAddress, actionId, verifierId, description);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function resumeVerifierCandidate(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId
    ) external nonReentrant {
        GroupActionVerify.resumeVerifierCandidate(_layout, _protocol(), tokenAddress, actionId, verifierId);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function updateVerifierCandidateNextRound(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId,
        string calldata description
    ) external nonReentrant {
        GroupActionVerify.updateVerifierCandidateNextRound(
            _layout, _protocol(), tokenAddress, actionId, verifierId, description
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function exitVerifierCandidate(address tokenAddress, uint256 actionId, uint256 verifierId) external nonReentrant {
        GroupActionVerify.exitVerifierCandidate(_layout, _protocol(), tokenAddress, actionId, verifierId);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function withdrawVerifierStake(address tokenAddress, uint256 actionId, uint256 verifierId) external nonReentrant {
        GroupActionVerify.withdrawVerifierStake(_layout, _protocol(), tokenAddress, actionId, verifierId);
    }

    function verifierStake(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId
    ) external view returns (uint256) {
        if (_layout.verifierCandidates[tokenAddress][actionId][verifierId].stakeStartRound == 0) return 0;
        return _layout.requiredVerifierStakeByActionId[tokenAddress][actionId];
    }

    function totalVerifierStakeByRound(
        address tokenAddress,
        uint256 round
    ) external view returns (uint256 amount) {
        _checkJoinRound(round);
        return GroupActionVerify.totalVerifierStakeByRound(_layout, tokenAddress, round);
    }

    function totalVerifierStakeByRoundByVerifierId(
        address tokenAddress,
        uint256 round,
        uint256 verifierId
    ) external view returns (uint256 amount) {
        _checkJoinRound(round);
        return GroupActionVerify.totalVerifierStakeByRoundByVerifierId(_layout, tokenAddress, round, verifierId);
    }

    function verifierStakeWithdrawalStatus(
        address tokenAddress,
        uint256 actionId,
        uint256 verifierId
    ) external view returns (VerifierStakeWithdrawalStatus memory status) {
        return GroupActionVerify.verifierStakeWithdrawalStatus(_layout, tokenAddress, _currentPhase(), actionId, verifierId);
    }

    function verifierCandidateByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 verifierId
    ) external view returns (bool listed, string memory description) {
        return GroupActionVerify.verifierCandidateByRound(_layout, tokenAddress, round, actionId, verifierId);
    }

    function verifierCandidateIdsByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory verifierIds, uint256 totalCount) {
        return GroupActionVerify.verifierCandidateIdsByRound(_layout, tokenAddress, round, actionId, offset, limit, reverse);
    }

    function votedVerifierIdsByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory verifierIds, uint256 totalCount) {
        return GroupActionVerify.votedVerifierIdsByRound(_layout, tokenAddress, round, actionId, offset, limit, reverse);
    }

    function voteAmountsByVerifierIds(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256[] calldata verifierIds
    ) external view returns (uint256[] memory voteAmounts) {
        return GroupActionVerify.voteAmountsByVerifierIds(_layout, tokenAddress, round, actionId, verifierIds);
    }

    function voterIdsByVerifierId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 verifierId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory voterIds, uint256[] memory voteAmounts, uint256 totalCount) {
        return GroupActionVerify.voterIdsByVerifierId(_layout, tokenAddress, round, actionId, verifierId, offset, limit, reverse);
    }

    function minJoinAmount(address tokenAddress, uint256 actionId) external view returns (uint256 amount) {
        if (_layout.joinTokenAddressByActionId[tokenAddress][actionId] == address(0)) return 0;
        return _layout.GROUP_JOIN.minJoinAmount(tokenAddress, actionId);
    }

    function maxJoinAmount(address tokenAddress, uint256 actionId) external view returns (uint256 amount) {
        uint256 round = _joinRound();
        if (round == 0) {
            return 0;
        }
        uint256 totalVoteAmount = IVote(VOTE_ADDRESS).totalVoteAmount(tokenAddress, round);
        if (totalVoteAmount == 0) {
            return 0;
        }
        uint256 actionVoteAmount = IVote(VOTE_ADDRESS).voteAmountByProposalId(tokenAddress, round, actionId);
        if (actionVoteAmount == 0) {
            return 0;
        }
        address participationTokenAddress = _layout.joinTokenAddressByActionId[tokenAddress][actionId];
        if (participationTokenAddress == address(0)) return 0;
        uint256 totalMinted = IERC20(participationTokenAddress).totalSupply();
        uint256 baseAmount = Math.mulDiv(
            totalMinted,
            _layout.maxJoinAmountRatioByActionId[tokenAddress][actionId],
            GroupActionStorage.PRECISION
        );
        return Math.mulDiv(baseAmount, actionVoteAmount, totalVoteAmount);
    }

    function memberReward(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256 pendingAmount, uint256 mintedAmount, MemberRewardStatus status) {
        return GroupActionRewards.memberReward(
            _layout, MINT_ADDRESS, PHASE_ADDRESS, tokenAddress, round, actionId, memberId
        );
    }

    function _currentPhase() private view returns (uint256) {
        return IPhase(PHASE_ADDRESS).currentPhase();
    }

    function _mintRound() internal view override returns (uint256) {
        return GroupActionRoundAxis.mintRoundAtPhase(_currentPhase());
    }

    function cancelProposalReward(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external override {
        _checkMintWindow(
            tokenAddress,
            round,
            actionId,
            _layout.createdRoundByActionId[tokenAddress][actionId]
        );
        if (_layout.generatedActionReward[tokenAddress][actionId][round] != 0) {
            revert ProposalRewardStillClaimable(tokenAddress, round, actionId);
        }
        ProposalReward.cancel(MINT_ADDRESS, tokenAddress, round, actionId);
    }

    function _mintMemberRewards(
        address tokenAddress,
        uint256[] calldata rounds,
        uint256[] calldata actionIds,
        uint256 memberId
    ) internal override returns (uint256[] memory mintAmounts) {
        return GroupActionRewards.mintMemberRewards(
            _layout, MINT_ADDRESS, PHASE_ADDRESS, tokenAddress, rounds, actionIds, memberId
        );
    }

    function _mintMemberReward(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) internal override returns (uint256 mintAmount, uint256 burnAmount) {
        mintAmount = GroupActionRewards.mintMemberReward(
            _layout, MINT_ADDRESS, PHASE_ADDRESS, tokenAddress, round, actionId, memberId
        );
        burnAmount = 0;
    }
}
