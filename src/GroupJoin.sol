// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {ActionRoundAxis} from "./ActionRoundAxis.sol";
import {MemberOwner} from "./MemberOwner.sol";
import {ParticipationIndexes} from "./ParticipationIndexes.sol";
import {IGroupJoin, JoinInfo, ProviderQuotaInfo} from "./interfaces/IGroupJoin.sol";
import {GroupJoinContext, IGroupJoinExecutor} from "./interfaces/IGroupJoinExecutor.sol";
import {GroupJoinCallbacks} from "./GroupJoinCallbacks.sol";
import {GroupJoinStorage} from "./GroupJoinStorage.sol";
import {GroupMemberRelation} from "./GroupMemberRelation.sol";
import {ExecutorMode, ISubmit} from "@core/interfaces/ISubmit.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {LowLevelCall} from "@openzeppelin/contracts/utils/LowLevelCall.sol";
import {IMemberNFT} from "@core/interfaces/IMemberNFT.sol";
import {IPhase} from "@core/interfaces/IPhase.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IActionExecutorErrors} from "./interfaces/IActionExecutor.sol";
import {AddressSet} from "@libs/AddressSet.sol";
import {RoundHistoryUint256} from "@libs/RoundHistoryUint256.sol";
import {RoundHistoryUint256Set} from "@libs/RoundHistoryUint256Set.sol";
import {Uint256Set} from "@libs/Uint256Set.sol";
import {IGroupMemberRelation} from "./interfaces/IGroupMemberRelation.sol";
import {IGroupManager, IGroupManagerErrors} from "./interfaces/IGroupManager.sol";

contract GroupJoin is IGroupJoin, ReentrancyGuard {
    using AddressSet for AddressSet.Storage;
    using GroupJoinStorage for GroupJoinStorage.MembershipState;
    using RoundHistoryUint256 for RoundHistoryUint256.History;
    using RoundHistoryUint256Set for RoundHistoryUint256Set.Storage;
    using GroupJoinStorage for GroupJoinStorage.ActionState;
    using GroupJoinCallbacks for GroupJoinStorage.ActionState;
    using SafeERC20 for IERC20;
    using Uint256Set for Uint256Set.Storage;

    struct QuotaRemoval {
        uint256 refundAmount;
        GroupJoinContext context;
        bool lastMember;
    }

    struct ProviderQuotaState {
        uint256 quotaAmount;
        address boundTokenAddress;
        uint256 boundActionId;
    }

    address public immutable GROUP_MANAGER_ADDRESS;
    address public immutable GROUP_MEMBER_RELATION_ADDRESS;
    address public immutable MEMBER_NFT_ADDRESS;
    address public immutable PHASE_ADDRESS;
    address public immutable SUBMIT_ADDRESS;

    mapping(address tokenAddress => mapping(uint256 actionId => GroupJoinStorage.ActionState)) private _actionStateByActionId;
    GroupJoinStorage.MembershipState internal _membership;
    // tokenAddress => actionId => memberId => own amount history (providerId 0)
    mapping(address => mapping(uint256 => mapping(uint256 => RoundHistoryUint256.History))) internal _ownAmountHistoryByMemberId;
    // tokenAddress => actionId => memberId => amount used from the active provider
    mapping(address => mapping(uint256 => mapping(uint256 => RoundHistoryUint256.History))) internal _providerAmountHistoryByMemberId;
    // tokenAddress => actionId => memberId => provider id history
    mapping(address => mapping(uint256 => mapping(uint256 => RoundHistoryUint256.History))) internal _providerIdHistoryByMemberId;
    // tokenAddress => actionId => groupId => total joined amount history
    mapping(address => mapping(uint256 => mapping(uint256 => RoundHistoryUint256.History))) internal _joinedAmountHistoryByGroupId;
    // tokenAddress => actionId => total joined amount history
    mapping(address => mapping(uint256 => RoundHistoryUint256.History)) internal _joinedAmountHistoryByActionId;

    // Quota token => group => provider => member => outstanding grant.
    mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => ProviderQuotaState)))) internal _providerQuotas;
    mapping(uint256 => GroupJoinStorage.QuotaIndexState) internal _quotaIndexByMemberId;
    mapping(uint256 => GroupJoinStorage.QuotaIndexState) internal _quotaIndexByProviderId;

    // forge-lint: disable-next-item(missing-zero-check)
    constructor(address groupManagerAddress) {
        IGroupManager manager = IGroupManager(groupManagerAddress);
        GROUP_MANAGER_ADDRESS = groupManagerAddress;
        MEMBER_NFT_ADDRESS = manager.MEMBER_NFT_ADDRESS();
        PHASE_ADDRESS = manager.PHASE_ADDRESS();
        SUBMIT_ADDRESS = manager.SUBMIT_ADDRESS();
        GROUP_MEMBER_RELATION_ADDRESS = address(new GroupMemberRelation(groupManagerAddress));
    }

    modifier onlyMemberOwner(uint256 memberId) {
        if (!_isMemberOwner(memberId)) revert IActionExecutorErrors.NotMemberOwner(memberId);
        _;
    }

    function _isMemberOwner(uint256 memberId) private view returns (bool) {
        return IMemberNFT(MEMBER_NFT_ADDRESS).ownerOf(memberId) == msg.sender;
    }

    modifier onlyProposalExecutor(address tokenAddress, uint256 actionId) {
        (address executor, ExecutorMode mode) = ISubmit(SUBMIT_ADDRESS).proposalExecutor(tokenAddress, actionId);
        if (
            executor != msg.sender || mode != ExecutorMode.Callback
                || IGroupJoinExecutor(executor).GROUP_JOIN_ADDRESS() != address(this)
        ) {
            revert InvalidGroupJoinExecutor(tokenAddress, actionId, msg.sender);
        }
        _;
    }

    function registerAction(
        address tokenAddress,
        uint256 actionId,
        address participationTokenAddress,
        uint256 minimumJoinAmount,
        string[] calldata verificationKeys,
        string[] calldata verificationDescriptions,
        uint8 callbackFlags
    ) external nonReentrant onlyProposalExecutor(tokenAddress, actionId) {
        GroupJoinStorage.ActionState storage action = _actionState(tokenAddress, actionId);
        if (action.joinTokenAddress != address(0)) revert IActionExecutorErrors.AlreadyCreated(tokenAddress, actionId);
        if (participationTokenAddress == address(0)) revert ZeroJoinTokenAddress();
        if (!_hasReadableTotalSupply(participationTokenAddress)) {
            revert InvalidJoinTokenAddress(participationTokenAddress);
        }
        if (callbackFlags & ~GroupJoinCallbacks.ALL != 0) {
            revert InvalidGroupJoinCallbackFlags(callbackFlags);
        }
        action.registerAction(
            participationTokenAddress,
            minimumJoinAmount,
            IPhase(PHASE_ADDRESS).currentPhase(),
            verificationKeys,
            verificationDescriptions,
            callbackFlags
        );
        emit GroupJoinRegistered({
            tokenAddress: tokenAddress,
            actionId: actionId,
            executor: msg.sender,
            joinTokenAddress: participationTokenAddress,
            minJoinAmount: minimumJoinAmount,
            callbackFlags: callbackFlags,
            createdPhase: action.createdPhase
        });
    }

    function joinTokenAddress(address tokenAddress, uint256 actionId) external view returns (address joinedTokenAddress) {
        return _actionState(tokenAddress, actionId).joinTokenAddress;
    }

    function minJoinAmount(address tokenAddress, uint256 actionId) external view returns (uint256 amount) {
        return _actionState(tokenAddress, actionId).minJoinAmount;
    }

    function verificationSchema(address tokenAddress, uint256 actionId)
        external
        view
        returns (string[] memory keys, string[] memory descriptions)
    {
        return _actionState(tokenAddress, actionId).verificationSchema();
    }

    function verificationInfosByRound(address tokenAddress, uint256 round, uint256 actionId, uint256 memberId)
        external
        view
        returns (string[] memory keys, string[] memory values)
    {
        _checkJoinRound(round);
        return _actionState(tokenAddress, actionId).verificationInfosByRound(round, memberId);
    }

    function currentJoinRound() external view returns (uint256 round) {
        return ActionRoundAxis.currentJoinRound(PHASE_ADDRESS);
    }

    function isGroupMember(uint256 groupId, uint256 memberId) external view returns (bool) {
        return _membership.membershipCountByGroupIdByMemberId[groupId][memberId] != 0;
    }

    function isJoined(address tokenAddress, uint256 actionId, uint256 memberId) external view returns (bool joined) {
        uint256 round = ActionRoundAxis.joinRound(PHASE_ADDRESS);
        return round != 0 && _membership.groupIdHistoryByMemberId[tokenAddress][actionId][memberId].value(round) != 0;
    }

    function ownAmountByMemberId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId
    ) external view returns (uint256 amount) {
        _checkJoinRound(round);
        if (groupId == 0 || _membership.groupIdHistoryByMemberId[tokenAddress][actionId][memberId].value(round) != groupId) {
            return 0;
        }
        return _ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].value(round);
    }

    function memberPosition(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256 groupId, uint256 indexPlusOne) {
        _checkJoinRound(round);
        groupId = _membership.groupIdHistoryByMemberId[tokenAddress][actionId][memberId].value(round);
        if (groupId == 0) return (0, 0);
        RoundHistoryUint256Set.Storage storage members =
            _membership.memberIdsByGroupId[tokenAddress][actionId][groupId];
        indexPlusOne = members.indexPlusOneHistory[memberId].value(round);
        if (indexPlusOne == 0 || members.slotHistory[indexPlusOne - 1].value(round) != memberId) return (0, 0);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function join(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 amount,
        uint256 providerId,
        string[] calldata verificationValues
    ) external nonReentrant onlyMemberOwner(memberId) {
        if (amount == 0) {
            revert ZeroParticipationAmount();
        }
        if (groupId == 0) {
            revert ZeroGroupId();
        }
        GroupJoinContext memory context = _groupJoinContext(tokenAddress, actionId, memberId);
        _checkJoinConstraints(context, groupId, providerId);
        bool firstMember = _prepareJoin(context, groupId, verificationValues);
        context.groupId = groupId;
        _increaseAmount(context, amount, providerId);
        // The callback identifies this deposit, including self-funding alongside a grant.
        context.providerId = providerId;
        IGroupMemberRelation relation = IGroupMemberRelation(GROUP_MEMBER_RELATION_ADDRESS);
        if (memberId != groupId && !relation.hasRelation(groupId, memberId)) {
            relation.setParent(groupId, memberId, providerId == 0 ? groupId : providerId);
        }
        if (providerId == 0) _pullJoinToken(tokenAddress, actionId, amount);
        _completeJoin(context, amount, firstMember, verificationValues);
    }

    function _completeJoin(
        GroupJoinContext memory context,
        uint256 amount,
        bool firstMember,
        string[] calldata verificationValues
    ) private {
        GroupJoinStorage.ActionState storage action = _actionState(context.tokenAddress, context.actionId);
        _checkJoinAmounts(action, context, amount);
        action.dispatchJoin(context, firstMember, verificationValues);
        if (!_isMemberOwner(context.memberId)) revert IActionExecutorErrors.NotMemberOwner(context.memberId);
        _checkGroupActive(context.tokenAddress, context.actionId, context.groupId);
        emit GroupActionJoined({
            tokenAddress: context.tokenAddress,
            actionId: context.actionId,
            memberId: context.memberId,
            round: context.round,
            groupId: context.groupId,
            providerId: context.providerId,
            amount: amount,
            verificationValues: verificationValues
        });
    }

    function _checkJoinAmounts(
        GroupJoinStorage.ActionState storage action,
        GroupJoinContext memory context,
        uint256 amount
    ) private view {
        // A positive balance already meets the fixed minimum for this source.
        uint256 sourceBefore = context.providerId == 0 ? context.ownAmountBefore : context.providerAmountBefore;
        if (sourceBefore == 0) {
            uint256 minimum = action.minJoinAmount;
            if (amount < minimum) revert BelowMinJoinAmount(amount, minimum);
        }

        uint256 total = context.ownAmountBefore + context.providerAmountBefore + amount;
        uint256 maximum = IGroupJoinExecutor(action.executor).maxJoinAmount(context.tokenAddress, context.actionId);
        if (total > maximum) revert ActionMaxJoinAmountExceeded(context.memberId, total, maximum);
    }

    function _prepareJoin(
        GroupJoinContext memory context,
        uint256 groupId,
        string[] calldata verificationValues
    ) private returns (bool firstMember) {
        if (context.groupId != 0) {
            if (verificationValues.length != 0) revert VerificationValuesNotAllowedOnAppend();
            return false;
        }
        GroupJoinStorage.ActionState storage action = _actionState(context.tokenAddress, context.actionId);
        action.recordVerificationInfo(context.round, context.memberId, verificationValues);
        return _membership.registerMembership(
            context.tokenAddress, context.round, context.actionId, groupId, context.memberId
        );
    }

    function updateVerificationInfo(
        address tokenAddress,
        uint256 actionId,
        uint256 memberId,
        string[] calldata verificationValues
    ) external nonReentrant onlyMemberOwner(memberId) {
        GroupJoinContext memory context = _groupJoinContext(tokenAddress, actionId, memberId);
        if (context.groupId == 0) revert NotJoined(tokenAddress, actionId, memberId);
        GroupJoinStorage.ActionState storage action = _actionState(tokenAddress, actionId);
        if (action.verificationKeys.length == 0) revert NoVerificationFields(tokenAddress, actionId);
        action.recordVerificationInfo(context.round, memberId, verificationValues);
        action.dispatchVerificationInfoUpdate(context, verificationValues);
        // A verification callback may transfer the NFT before returning.
        if (!_isMemberOwner(memberId)) revert IActionExecutorErrors.NotMemberOwner(memberId);
        emit GroupActionVerificationInfoUpdated({
            tokenAddress: tokenAddress,
            actionId: actionId,
            memberId: memberId,
            round: context.round,
            verificationValues: verificationValues
        });
    }

    function _checkGroupActive(address tokenAddress, uint256 actionId, uint256 groupId) private view {
        if (!IGroupManager(GROUP_MANAGER_ADDRESS).isGroupActive(tokenAddress, actionId, groupId)) {
            revert IGroupManagerErrors.GroupNotActive(groupId);
        }
    }

    function _pullJoinToken(
        address tokenAddress,
        uint256 actionId,
        uint256 amount
    ) internal {
        IERC20 joinToken = IERC20(_actionState(tokenAddress, actionId).joinTokenAddress);
        if (address(joinToken) == tokenAddress) {
            joinToken.safeTransferFrom(msg.sender, address(this), amount);
            return;
        }
        _pullToken(joinToken, amount);
    }

    function _pullToken(IERC20 token, uint256 amount) private {
        uint256 balanceBefore = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), amount);
        uint256 received = token.balanceOf(address(this)) - balanceBefore;
        if (received != amount) {
            revert InexactJoinTokenTransfer(amount, received);
        }
    }

    function _pushJoinToken(
        address tokenAddress,
        uint256 actionId,
        uint256 amount
    ) private {
        IERC20 joinToken = IERC20(_actionState(tokenAddress, actionId).joinTokenAddress);
        if (address(joinToken) == tokenAddress) {
            joinToken.safeTransfer(msg.sender, amount);
            return;
        }
        _pushToken(joinToken, amount);
    }

    function _pushToken(IERC20 token, uint256 amount) private {
        uint256 balanceBefore = token.balanceOf(msg.sender);
        token.safeTransfer(msg.sender, amount);
        uint256 received = token.balanceOf(msg.sender) - balanceBefore;
        if (received != amount) {
            revert InexactJoinTokenTransfer(amount, received);
        }
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function withdraw(
        address tokenAddress,
        uint256 actionId,
        uint256 memberId,
        uint256 amount
    ) external nonReentrant onlyMemberOwner(memberId) {
        if (amount == 0) {
            revert ZeroParticipationAmount();
        }

        GroupJoinContext memory context = _groupJoinContext(tokenAddress, actionId, memberId);
        if (context.round == 0) revert IActionExecutorErrors.RoundNotStarted(1, 0);
        if (amount > context.ownAmountBefore) revert WithdrawAmountExceeded(amount, context.ownAmountBefore);
        bool lastMember = _withdrawOwnAmount(context, amount);
        bool fullWithdrawal = amount == context.ownAmountBefore;
        _actionState(tokenAddress, actionId).dispatchWithdrawal(context, fullWithdrawal, lastMember);
        if (fullWithdrawal && context.providerAmountBefore == 0) _completeExit(context, lastMember);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function withdrawProviderQuotas(
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata memberIds,
        uint256[] calldata amounts
    ) external nonReentrant onlyMemberOwner(providerId) {
        if (groupId == 0) {
            revert ZeroGroupId();
        }
        _checkExistingGroup(groupId);
        if (memberIds.length != amounts.length) {
            revert QuotaArrayLengthMismatch(memberIds.length, amounts.length);
        }
        if (memberIds.length == 0) return;
        uint256[] memory quotaAmountsAfter = new uint256[](memberIds.length);
        uint256 totalRefundAmount = 0;
        // forge-lint: disable-next-item(require-revert-in-loop)
        for (uint256 i = 0; i < memberIds.length; ++i) {
            quotaAmountsAfter[i] = _withdrawProviderQuota(
                quotaTokenAddress, groupId, providerId, memberIds[i], amounts[i]
            );
            totalRefundAmount += amounts[i];
        }
        _pushToken(IERC20(quotaTokenAddress), totalRefundAmount);
        _notifyBoundProviderQuotaChanges(
            _providerQuotas[quotaTokenAddress][groupId][providerId], memberIds, amounts, quotaAmountsAfter, false
        );
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _withdrawProviderQuota(
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256 memberId,
        uint256 amount
    ) private returns (uint256 quotaAmountAfter) {
        if (amount == 0) revert ZeroQuotaAmount(memberId);
        ProviderQuotaState storage quota =
            _providerQuotas[quotaTokenAddress][groupId][providerId][memberId];
        uint256 available = quota.quotaAmount - _usedAmount(quota, memberId);
        if (amount > available) {
            revert InsufficientProviderQuota(providerId, memberId, amount, available);
        }
        quotaAmountAfter = quota.quotaAmount - amount;
        if (quotaAmountAfter == 0) {
            _deleteQuotaRecord(quotaTokenAddress, groupId, providerId, memberId);
        } else {
            quota.quotaAmount = quotaAmountAfter;
        }
        emit ProviderQuotaRemoved({
            quotaTokenAddress: quotaTokenAddress,
            groupId: groupId,
            memberId: memberId,
            providerId: providerId,
            amount: amount,
            quotaAmount: quotaAmountAfter
        });
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function exit(address tokenAddress, uint256 actionId, uint256 memberId)
        external
        nonReentrant
        onlyMemberOwner(memberId)
    {
        GroupJoinContext memory context = _groupJoinContext(tokenAddress, actionId, memberId);
        if (context.round == 0) revert IActionExecutorErrors.RoundNotStarted(1, 0);
        if (context.groupId == 0) revert NotJoined(tokenAddress, actionId, memberId);
        bool lastMember = false;
        if (context.ownAmountBefore != 0) {
            lastMember = _withdrawOwnAmount(context, context.ownAmountBefore);
        }
        if (context.providerAmountBefore != 0) {
            _restoreProviderQuota(context);
            lastMember = _clearMembership(context);
        }
        _completeExit(context, lastMember);
    }

    function _restoreProviderQuota(GroupJoinContext memory context) private {
        address tokenAddress = context.tokenAddress;
        uint256 actionId = context.actionId;
        address participationTokenAddress = _actionState(tokenAddress, actionId).joinTokenAddress;
        _clearProviderAmount(
            tokenAddress, context.round, actionId, context.groupId, context.memberId, context.providerAmountBefore
        );
        ProviderQuotaState storage quota =
            _providerQuotas[participationTokenAddress][context.groupId][context.providerId][context.memberId];
        quota.boundTokenAddress = address(0);
        quota.boundActionId = 0;
        emit ProviderQuotaRestored({
            quotaTokenAddress: participationTokenAddress,
            groupId: context.groupId,
            memberId: context.memberId,
            providerId: context.providerId,
            amount: context.providerAmountBefore
        });
    }

    function joinInfo(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (JoinInfo memory info) {
        _checkJoinRound(round);
        info.ownAmount = _ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].value(round);
        info.providerAmount = _providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].value(round);
        if (info.ownAmount + info.providerAmount == 0) {
            return info;
        }
        info.joinedRound = _membership.joinedRoundHistoryByMemberId[tokenAddress][actionId][memberId].value(round);
        info.groupId = _membership.groupIdHistoryByMemberId[tokenAddress][actionId][memberId].value(round);
        info.providerId = _providerIdHistoryByMemberId[tokenAddress][actionId][memberId].value(round);
    }

    function joinedAmountByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (uint256 amount) {
        _checkJoinRound(round);
        return _joinedAmountHistoryByGroupId[tokenAddress][actionId][groupId].value(round);
    }

    function joinedAmountByMemberId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (uint256 amount) {
        _checkJoinRound(round);
        return _joinedAmount(tokenAddress, round, actionId, memberId);
    }

    function _joinedAmount(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) private view returns (uint256) {
        return _ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].value(round)
            + _providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].value(round);
    }

    function joinedAmountByActionId(
        address tokenAddress,
        uint256 round,
        uint256 actionId
    ) external view returns (uint256 amount) {
        _checkJoinRound(round);
        return _joinedAmountHistoryByActionId[tokenAddress][actionId].value(round);
    }

    function groupIdsByActionId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        _checkJoinRound(round);
        return _membership.groupIdsByActionId[tokenAddress][actionId]
            .valuesByRound(round, offset, limit, reverse);
    }

    function actionIdsByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        _checkJoinRound(round);
        return _membership.actionIdsByGroupId[tokenAddress][groupId].valuesByRound(round, offset, limit, reverse);
    }

    function memberAmountsByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory memberIds, uint256[] memory amounts, uint256 totalCount) {
        (memberIds, totalCount) =
            memberIdsByGroupId(tokenAddress, round, actionId, groupId, offset, limit, reverse);
        amounts = new uint256[](memberIds.length);
        for (uint256 i = 0; i < memberIds.length; ++i) {
            amounts[i] = _joinedAmount(tokenAddress, round, actionId, memberIds[i]);
        }
    }

    function memberIdsByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) public view returns (uint256[] memory memberIds, uint256 totalCount) {
        _checkJoinRound(round);
        return _membership.memberIdsByGroupId[tokenAddress][actionId][groupId]
            .valuesByRound(round, offset, limit, reverse);
    }

    function currentActionIdsByMemberId(
        address tokenAddress,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory actionIds, uint256 totalCount) {
        return ParticipationIndexes.currentActionIdsByMemberId(
            _membership.participationIndexes, tokenAddress, memberId, offset, limit, reverse
        );
    }

    function memberIdsByActionId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory memberIds, uint256 totalCount) {
        _checkJoinRound(round);
        return ParticipationIndexes.memberIdsByActionId(
            _membership.participationIndexes, tokenAddress, round, actionId, offset, limit, reverse
        );
    }

    // forge-lint: disable-next-item(missing-events-access-control, require-revert-in-loop)
    function addProviderQuotas(
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata memberIds,
        uint256[] calldata amounts
    ) external nonReentrant onlyMemberOwner(providerId) {
        if (groupId == 0) {
            revert ZeroGroupId();
        }
        _checkExistingGroup(groupId);
        if (quotaTokenAddress == address(0)) {
            revert ZeroQuotaTokenAddress();
        }
        if (!_hasReadableTotalSupply(quotaTokenAddress)) {
            revert InvalidQuotaTokenAddress(quotaTokenAddress);
        }
        if (memberIds.length != amounts.length) {
            revert QuotaArrayLengthMismatch(memberIds.length, amounts.length);
        }
        if (memberIds.length == 0) {
            return;
        }

        uint256[] memory quotaAmountsAfter = new uint256[](memberIds.length);
        uint256 totalAmount = 0;
        for (uint256 i = 0; i < memberIds.length; i++) {
            uint256 memberId = memberIds[i];
            if (memberId == providerId) {
                revert QuotaMemberIsProvider(providerId);
            }
            if (memberId == groupId) {
                revert QuotaMemberIsGroupOwner(groupId);
            }
            if (amounts[i] == 0) {
                revert ZeroQuotaAmount(memberId);
            }
            IMemberNFT(MEMBER_NFT_ADDRESS).ownerOf(memberId);

            // Load-bearing: before a recipient can establish its first hop, a non-owner Provider
            // must already have a permanent hop in this group. This orders every edge's endpoints.
            IGroupMemberRelation relation = IGroupMemberRelation(GROUP_MEMBER_RELATION_ADDRESS);
            if (
                providerId != groupId && !relation.hasRelation(groupId, memberId)
                    && !relation.hasRelation(groupId, providerId)
            ) {
                revert ProviderNotInGroup(groupId, providerId, memberId);
            }

            quotaAmountsAfter[i] = _addProviderQuota(quotaTokenAddress, groupId, providerId, memberId, amounts[i]);
            totalAmount += amounts[i];
        }
        _pullToken(IERC20(quotaTokenAddress), totalAmount);
        _notifyBoundProviderQuotaChanges(
            _providerQuotas[quotaTokenAddress][groupId][providerId], memberIds, amounts, quotaAmountsAfter, true
        );
    }

    function _addProviderQuota(
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256 memberId,
        uint256 amount
    ) private returns (uint256 quotaAmountAfter) {
        ProviderQuotaState storage quota =
            _providerQuotas[quotaTokenAddress][groupId][providerId][memberId];
        if (quota.quotaAmount == 0) {
            GroupJoinStorage.indexQuota(_quotaIndexByMemberId[memberId], quotaTokenAddress, groupId, providerId);
            GroupJoinStorage.indexQuota(_quotaIndexByProviderId[providerId], quotaTokenAddress, groupId, memberId);
        }
        quotaAmountAfter = quota.quotaAmount + amount;
        quota.quotaAmount = quotaAmountAfter;
        emit ProviderQuotaAdded({
            quotaTokenAddress: quotaTokenAddress,
            groupId: groupId,
            memberId: memberId,
            providerId: providerId,
            amount: amount,
            quotaAmount: quotaAmountAfter
        });
    }

    function _deleteQuotaRecord(
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256 memberId
    ) private {
        delete _providerQuotas[quotaTokenAddress][groupId][providerId][memberId];
        GroupJoinStorage.unindexQuota(_quotaIndexByMemberId[memberId], quotaTokenAddress, groupId, providerId);
        GroupJoinStorage.unindexQuota(_quotaIndexByProviderId[providerId], quotaTokenAddress, groupId, memberId);
    }

    // forge-lint: disable-next-item(missing-events-access-control)
    function removeProviderQuotas(
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata memberIds
    ) external nonReentrant onlyMemberOwner(providerId) {
        if (groupId == 0) {
            revert ZeroGroupId();
        }
        _checkExistingGroup(groupId);
        if (memberIds.length == 0) {
            return;
        }

        QuotaRemoval[] memory removals = new QuotaRemoval[](memberIds.length);
        uint256 totalRefundAmount = 0;
        for (uint256 i = 0; i < memberIds.length; ++i) {
            removals[i] = _removeProviderQuota(quotaTokenAddress, groupId, providerId, memberIds[i]);
            totalRefundAmount += removals[i].refundAmount;
        }
        // Only the member who empties a group in input order gets the last-member flag.
        for (uint256 i = 0; i < memberIds.length; ++i) {
            GroupJoinContext memory context = removals[i].context;
            if (context.providerAmountBefore != 0 && context.ownAmountBefore == 0) {
                removals[i].lastMember = _clearMembership(context);
            }
        }
        _pushToken(IERC20(quotaTokenAddress), totalRefundAmount);
        _notifyQuotaRemovals(removals);
    }

    function _notifyQuotaRemovals(QuotaRemoval[] memory removals) private {
        GroupJoinCallbacks.Notification[] memory notifications =
            new GroupJoinCallbacks.Notification[](2 * removals.length);
        uint256 count = 0;
        for (uint256 i = 0; i < removals.length; ++i) {
            GroupJoinContext memory context = removals[i].context;
            if (context.providerAmountBefore == 0) continue;
            GroupJoinStorage.ActionState storage action = _actionState(context.tokenAddress, context.actionId);
            if (action.callbackFlags & GroupJoinCallbacks.PROVIDER_QUOTA != 0) {
                notifications[count++] = action.quotaNotification(context, removals[i].refundAmount, 0);
            }
            if (context.ownAmountBefore == 0) {
                _emitGroupActionExited(context);
                if (action.shouldNotifyExit(removals[i].lastMember)) {
                    notifications[count++] = action.exitNotification(context, removals[i].lastMember);
                }
            }
        }
        GroupJoinCallbacks.notifyBatch(notifications, count);
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _removeProviderQuota(
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256 memberId
    ) private returns (QuotaRemoval memory removal) {
        ProviderQuotaState storage quota =
            _providerQuotas[quotaTokenAddress][groupId][providerId][memberId];
        removal.refundAmount = quota.quotaAmount;
        if (removal.refundAmount == 0) {
            revert QuotaNotGranted(groupId, providerId, memberId);
        }
        if (quota.boundTokenAddress != address(0)) {
            address tokenAddress = quota.boundTokenAddress;
            uint256 actionId = quota.boundActionId;
            // Preserve the pre-removal amounts for notifications after the aggregate refund.
            GroupJoinContext memory context = _groupJoinContext(tokenAddress, actionId, memberId);
            removal.context = context;
            _clearProviderAmount(tokenAddress, context.round, actionId, groupId, memberId, context.providerAmountBefore);
            emit GroupActionWithdrawn({
                tokenAddress: tokenAddress,
                actionId: actionId,
                memberId: memberId,
                round: context.round,
                groupId: groupId,
                providerId: providerId,
                amount: context.providerAmountBefore
            });
        }
        _deleteQuotaRecord(quotaTokenAddress, groupId, providerId, memberId);
        emit ProviderQuotaRemoved({
            quotaTokenAddress: quotaTokenAddress,
            groupId: groupId,
            memberId: memberId,
            providerId: providerId,
            amount: removal.refundAmount,
            quotaAmount: 0
        });
    }

    // A member may occur more than once. Keep each item's amount while exposing the settled batch to callbacks.
    function _notifyBoundProviderQuotaChanges(
        mapping(uint256 => ProviderQuotaState) storage quotas,
        uint256[] calldata memberIds,
        uint256[] calldata amounts,
        uint256[] memory quotaAmountsAfter,
        bool added
    ) private {
        GroupJoinCallbacks.Notification[] memory notifications = new GroupJoinCallbacks.Notification[](memberIds.length);
        uint256 count = 0;
        for (uint256 i = 0; i < memberIds.length; ++i) {
            ProviderQuotaState storage quota = quotas[memberIds[i]];
            if (quota.boundTokenAddress == address(0)) continue;
            GroupJoinStorage.ActionState storage action = _actionState(quota.boundTokenAddress, quota.boundActionId);
            if (action.callbackFlags & GroupJoinCallbacks.PROVIDER_QUOTA == 0) continue;
            GroupJoinContext memory context = _groupJoinContext(quota.boundTokenAddress, quota.boundActionId, memberIds[i]);
            uint256 quotaAmountBefore = added ? quotaAmountsAfter[i] - amounts[i] : quotaAmountsAfter[i] + amounts[i];
            notifications[count++] = action.quotaNotification(context, quotaAmountBefore, quotaAmountsAfter[i]);
        }
        GroupJoinCallbacks.notifyBatch(notifications, count);
    }

    function _usedAmount(
        ProviderQuotaState storage quota,
        uint256 memberId
    ) private view returns (uint256) {
        if (quota.boundTokenAddress == address(0)) {
            return 0;
        }
        return _providerAmountHistoryByMemberId[quota.boundTokenAddress][quota.boundActionId][memberId]
            .latestValue();
    }

    function providerQuota(
        address quotaTokenAddress,
        uint256 groupId,
        uint256 providerId,
        uint256 memberId
    ) public view returns (ProviderQuotaInfo memory quota) {
        ProviderQuotaState storage quotaState =
            _providerQuotas[quotaTokenAddress][groupId][providerId][memberId];
        uint256 usedAmount = _usedAmount(quotaState, memberId);
        quota = ProviderQuotaInfo({
            memberId: memberId,
            groupId: groupId,
            providerId: providerId,
            quotaTokenAddress: quotaTokenAddress,
            quotaAmount: quotaState.quotaAmount,
            usedAmount: usedAmount,
            unusedAmount: quotaState.quotaAmount - usedAmount,
            boundTokenAddress: quotaState.boundTokenAddress,
            boundActionId: quotaState.boundActionId
        });
    }

    function quotaTokenAddressesByMemberId(
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (address[] memory quotaTokenAddresses, uint256 totalCount) {
        return _quotaIndexByMemberId[memberId].quotaTokenAddresses.values(offset, limit, reverse);
    }

    function quotaGroupIdsByMemberId(
        uint256 memberId,
        address quotaTokenAddress,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return _quotaIndexByMemberId[memberId].groupIdsByQuotaTokenAddress[quotaTokenAddress].values(offset, limit, reverse);
    }

    function providerQuotasByMemberId(
        uint256 memberId,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (ProviderQuotaInfo[] memory quotas, uint256 totalCount) {
        uint256[] memory providerIds;
        (providerIds, totalCount) =
            _quotaIndexByMemberId[memberId].counterpartyIdsByQuotaTokenAddressByGroupId[quotaTokenAddress][groupId]
                .values(offset, limit, reverse);
        quotas = new ProviderQuotaInfo[](providerIds.length);
        for (uint256 i = 0; i < providerIds.length; ++i) {
            quotas[i] = providerQuota(quotaTokenAddress, groupId, providerIds[i], memberId);
        }
    }

    function quotaTokenAddressesByProviderId(
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (address[] memory quotaTokenAddresses, uint256 totalCount) {
        return _quotaIndexByProviderId[providerId].quotaTokenAddresses.values(offset, limit, reverse);
    }

    function quotaGroupIdsByProviderId(
        uint256 providerId,
        address quotaTokenAddress,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return _quotaIndexByProviderId[providerId].groupIdsByQuotaTokenAddress[quotaTokenAddress].values(offset, limit, reverse);
    }

    function providerQuotasByProviderId(
        uint256 providerId,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (ProviderQuotaInfo[] memory quotas, uint256 totalCount) {
        uint256[] memory memberIds;
        (memberIds, totalCount) =
            _quotaIndexByProviderId[providerId].counterpartyIdsByQuotaTokenAddressByGroupId[quotaTokenAddress][groupId]
                .values(offset, limit, reverse);
        quotas = new ProviderQuotaInfo[](memberIds.length);
        for (uint256 i = 0; i < memberIds.length; ++i) {
            quotas[i] = providerQuota(quotaTokenAddress, groupId, providerId, memberIds[i]);
        }
    }

    function currentGroupIds(
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return _membership.currentGroupIds.values(offset, limit, reverse);
    }

    function currentGroupIdsByMemberId(
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        return _membership.currentGroupIdsByMemberId[memberId].values(offset, limit, reverse);
    }

    function currentTokenAddressesByGroupIdByMemberId(
        uint256 groupId,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (address[] memory tokenAddresses, uint256 totalCount) {
        return _membership.currentTokenAddressesByGroupIdByMemberId[groupId][memberId].values(offset, limit, reverse);
    }

    function currentMemberIds(
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory memberIds, uint256 totalCount) {
        return _membership.currentMemberIds.values(offset, limit, reverse);
    }

    function currentMemberIdsByGroupId(
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory memberIds, uint256 totalCount) {
        return _membership.currentMemberIdsByGroupId[groupId].values(offset, limit, reverse);
    }

    function _decreaseJoinedAmount(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 amount
    ) private {
        _joinedAmountHistoryByGroupId[tokenAddress][actionId][groupId].decrease(round, amount);
        _joinedAmountHistoryByActionId[tokenAddress][actionId].decrease(round, amount);
    }

    function _clearProviderAmount(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId,
        uint256 amount
    ) private {
        _providerIdHistoryByMemberId[tokenAddress][actionId][memberId].record(round, 0);
        _providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].record(round, 0);
        _decreaseJoinedAmount(tokenAddress, round, actionId, groupId, amount);
    }

    function _actionState(address tokenAddress, uint256 actionId)
        private
        view
        returns (GroupJoinStorage.ActionState storage)
    {
        return _actionStateByActionId[tokenAddress][actionId];
    }

    function _groupJoinContext(address tokenAddress, uint256 actionId, uint256 memberId)
        private
        view
        returns (GroupJoinContext memory context)
    {
        context.tokenAddress = tokenAddress;
        context.actionId = actionId;
        context.memberId = memberId;
        context.round = ActionRoundAxis.joinRound(PHASE_ADDRESS);
        context.groupId = _membership.groupIdHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();
        context.providerId = _providerIdHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();
        context.ownAmountBefore = _ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();
        context.providerAmountBefore = _providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].latestValue();
    }

    function _checkJoinConstraints(GroupJoinContext memory context, uint256 groupId, uint256 providerId) private view {
        address tokenAddress = context.tokenAddress;
        uint256 actionId = context.actionId;
        uint256 createdPhase = _actionState(tokenAddress, actionId).createdPhase;
        if (createdPhase == 0) revert IActionExecutorErrors.ActionNotCreated(tokenAddress, actionId);
        uint256 currentPhase = IPhase(PHASE_ADDRESS).currentPhase();
        if (currentPhase <= createdPhase) revert JoinNotOpen(tokenAddress, actionId, currentPhase, createdPhase);
        _checkExistingGroup(groupId);
        if (context.groupId != 0 && context.groupId != groupId) {
            revert AlreadyInOtherGroup(context.memberId, context.groupId, groupId);
        }
        _checkGroupActive(tokenAddress, actionId, groupId);
        if (context.memberId == groupId && providerId != 0) {
            revert GroupOwnerExternalQuotaRejected(groupId, providerId);
        }
    }

    function _increaseAmount(GroupJoinContext memory context, uint256 amount, uint256 providerId) internal {
        address tokenAddress = context.tokenAddress;
        uint256 actionId = context.actionId;
        uint256 memberId = context.memberId;
        if (providerId == 0) {
            _ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].record(
                context.round, context.ownAmountBefore + amount
            );
        } else {
            _useProviderQuota(context, providerId, amount);
            _providerAmountHistoryByMemberId[tokenAddress][actionId][memberId].record(
                context.round, context.providerAmountBefore + amount
            );
        }
        _joinedAmountHistoryByGroupId[tokenAddress][actionId][context.groupId].increase(context.round, amount);
        _joinedAmountHistoryByActionId[tokenAddress][actionId].increase(context.round, amount);
    }

    function _useProviderQuota(GroupJoinContext memory context, uint256 providerId, uint256 amount) private {
        if (context.providerId != 0 && context.providerId != providerId) {
            revert ProviderSourceConflict(context.memberId, context.providerId, providerId);
        }
        address participationTokenAddress = _actionState(context.tokenAddress, context.actionId).joinTokenAddress;
        ProviderQuotaState storage quota =
            _providerQuotas[participationTokenAddress][context.groupId][providerId][context.memberId];
        if (
            quota.boundTokenAddress != address(0)
                && (quota.boundTokenAddress != context.tokenAddress || quota.boundActionId != context.actionId)
        ) {
            revert ProviderQuotaInUse(providerId, quota.boundTokenAddress, quota.boundActionId);
        }
        uint256 available = quota.quotaAmount - context.providerAmountBefore;
        if (amount > available) revert InsufficientProviderQuota(providerId, context.memberId, amount, available);
        if (context.providerAmountBefore == 0) {
            quota.boundTokenAddress = context.tokenAddress;
            quota.boundActionId = context.actionId;
            _providerIdHistoryByMemberId[context.tokenAddress][context.actionId][context.memberId].record(
                context.round, providerId
            );
        }
    }

    function _withdrawOwnAmount(GroupJoinContext memory context, uint256 amount) private returns (bool lastMember) {
        address tokenAddress = context.tokenAddress;
        uint256 actionId = context.actionId;
        uint256 memberId = context.memberId;
        uint256 groupId = context.groupId;
        uint256 round = context.round;
        uint256 ownAmountAfter = context.ownAmountBefore - amount;
        if (ownAmountAfter != 0) {
            uint256 minimum = _actionState(tokenAddress, actionId).minJoinAmount;
            if (ownAmountAfter < minimum) revert WithdrawBelowMinJoinAmount(ownAmountAfter, minimum);
        }
        _ownAmountHistoryByMemberId[tokenAddress][actionId][memberId].record(round, ownAmountAfter);
        _decreaseJoinedAmount(tokenAddress, round, actionId, groupId, amount);

        // The refund token can read membership during transfer. Clear the last position first.
        if (ownAmountAfter == 0 && context.providerAmountBefore == 0) {
            lastMember = _clearMembership(context);
        }
        _pushJoinToken(tokenAddress, actionId, amount);

        emit GroupActionWithdrawn({
            tokenAddress: tokenAddress,
            actionId: actionId,
            memberId: memberId,
            round: round,
            groupId: groupId,
            providerId: 0,
            amount: amount
        });
    }

    function _clearMembership(GroupJoinContext memory context) private returns (bool lastMember) {
        return _membership.clearMembership(
            context.tokenAddress, context.round, context.actionId, context.groupId, context.memberId
        );
    }

    function _completeExit(GroupJoinContext memory context, bool lastMember) private {
        _actionState(context.tokenAddress, context.actionId).notifyExit(context, lastMember);
        _emitGroupActionExited(context);
    }

    function _emitGroupActionExited(GroupJoinContext memory context) private {
        emit GroupActionExited({
            tokenAddress: context.tokenAddress,
            actionId: context.actionId,
            memberId: context.memberId,
            round: context.round,
            groupId: context.groupId
        });
    }

    function _checkJoinRound(uint256 round) private view {
        uint256 joinRound = ActionRoundAxis.joinRound(PHASE_ADDRESS);
        if (round > joinRound) revert IActionExecutorErrors.RoundNotStarted(round, joinRound);
    }

    function _checkExistingGroup(uint256 groupId) private view {
        if (MemberOwner.ownerOrZero(MEMBER_NFT_ADDRESS, groupId) == address(0)) {
            revert IGroupManagerErrors.GroupNotExist(groupId);
        }
    }

    function _hasReadableTotalSupply(address tokenAddress) private view returns (bool) {
        return tokenAddress.code.length != 0
            && LowLevelCall.staticcallNoReturn(tokenAddress, abi.encodeCall(IERC20.totalSupply, ()))
            && LowLevelCall.returnDataSize() >= 32;
    }
}
