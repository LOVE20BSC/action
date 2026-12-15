// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IGroupManager, IGroupManagerErrors, IGroupManagerEvents} from "./interfaces/IGroupManager.sol";
import {IGroupManagerExecutor} from "./interfaces/IGroupManagerExecutor.sol";
import {ExecutorMode, ISubmit} from "@core/interfaces/ISubmit.sol";
import {IPhase} from "@core/interfaces/IPhase.sol";
import {IMemberNFT} from "@core/interfaces/IMemberNFT.sol";
import {AddressSet} from "@libs/AddressSet.sol";
import {Uint256Set} from "@libs/Uint256Set.sol";
import {RoundHistoryUint256} from "@libs/RoundHistoryUint256.sol";
import {RoundHistoryString} from "@libs/RoundHistoryString.sol";
import {ActionRoundAxis} from "./ActionRoundAxis.sol";
import {IActionExecutorErrors} from "./interfaces/IActionExecutor.sol";
import {IGroupManagerExecutorErrors} from "./interfaces/IGroupManagerExecutor.sol";
import {IMint} from "@core/interfaces/IMint.sol";
import {MemberOwner} from "./MemberOwner.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

contract GroupManager is IGroupManager, ReentrancyGuard {
    uint256 private constant ACTIVATION_CALLBACK_GAS = 2_500_000;
    uint256 private constant DEACTIVATION_CALLBACK_GAS = 500_000;
    uint256 private constant MAX_CALLBACK_ERROR_BYTES = 256;
    uint256 private constant MAX_DESCRIPTION_BYTES = 1024;

    using SafeERC20 for IERC20;
    using AddressSet for AddressSet.Storage;
    using Uint256Set for Uint256Set.Storage;
    using RoundHistoryUint256 for RoundHistoryUint256.History;
    using RoundHistoryString for RoundHistoryString.History;

    struct Activation {
        address executor;
        uint256 stakeAmount;
        uint256 activatedRound;
        uint256 deactivatedRound;
        bool active;
        string description;
    }

    struct ActivationContext {
        address tokenAddress;
        uint256 actionId;
        uint256 groupId;
        address executor;
        uint256 stakeAmount;
        uint256 round;
    }

    address public immutable override SUBMIT_ADDRESS;
    address public immutable override MEMBER_NFT_ADDRESS;
    address public immutable override PHASE_ADDRESS;

    mapping(address tokenAddress => mapping(uint256 actionId => mapping(uint256 groupId => Activation))) private
        _activations;
    mapping(address tokenAddress => uint256 amount) private _lockedStakeByToken;
    mapping(address tokenAddress => mapping(uint256 actionId => mapping(uint256 groupId => RoundHistoryString.History))) private _descriptionHistory;
    mapping(address tokenAddress => mapping(uint256 actionId => uint256 amount)) private _activationStakeByActionId;
    mapping(address tokenAddress => mapping(uint256 groupId => uint256 amount)) private _activationStakeByGroupId;
    mapping(address tokenAddress => RoundHistoryUint256.History) private _totalActivationStakeHistory;
    mapping(address tokenAddress => mapping(uint256 groupId => RoundHistoryUint256.History)) private
        _activationStakeHistoryByGroupId;
    mapping(address tokenAddress => mapping(uint256 actionId => Uint256Set.Storage)) private _activeGroupIdsByActionId;
    mapping(uint256 groupId => AddressSet.Storage) private _tokenAddressesByGroupId;
    mapping(address tokenAddress => mapping(uint256 groupId => Uint256Set.Storage)) private _actionIdsByGroupId;
    mapping(address tokenAddress => Uint256Set.Storage) private _activeActionIds;

    constructor(address mintAddress) {
        IMint mint = IMint(mintAddress);
        SUBMIT_ADDRESS = mint.SUBMIT_ADDRESS();
        MEMBER_NFT_ADDRESS = mint.MEMBER_NFT_ADDRESS();
        PHASE_ADDRESS = mint.PHASE_ADDRESS();
    }

    modifier onlyGroupOwner(uint256 groupId) {
        address owner = MemberOwner.ownerOrZero(MEMBER_NFT_ADDRESS, groupId);
        if (owner == address(0)) revert IGroupManagerErrors.GroupNotExist(groupId);
        if (owner != msg.sender) revert IGroupManagerErrors.NotGroupOwner(groupId);
        _;
    }

    function activateGroup(address tokenAddress, uint256 actionId, uint256 groupId, string calldata description)
        external
        override
        nonReentrant
        onlyGroupOwner(groupId)
    {
        ActivationContext memory activation = _prepareActivation(tokenAddress, actionId, groupId);
        _collectStake(tokenAddress, activation.stakeAmount);
        _recordActivation(activation, description);
        _notifyActivation(activation);
    }

    function _prepareActivation(address tokenAddress, uint256 actionId, uint256 groupId)
        private
        view
        returns (ActivationContext memory activation)
    {
        Activation storage record = _activations[tokenAddress][actionId][groupId];
        if (record.active) revert IGroupManagerErrors.GroupAlreadyActivated(groupId);

        (address executor, ExecutorMode executorMode) = ISubmit(SUBMIT_ADDRESS).proposalExecutor(tokenAddress, actionId);
        if (executorMode != ExecutorMode.Callback || executor.code.length == 0) {
            revert IGroupManagerErrors.InvalidProposalExecutor(tokenAddress, actionId);
        }

        activation.tokenAddress = tokenAddress;
        activation.actionId = actionId;
        activation.groupId = groupId;
        activation.executor = executor;
        activation.stakeAmount =
            IGroupManagerExecutor(executor).requiredGroupActivationStakeAmount(tokenAddress, actionId);
        if (!IGroupManagerExecutor(executor).isGroupActionCreated(tokenAddress, actionId)) {
            revert IGroupManagerExecutorErrors.GroupNotCreated(tokenAddress, actionId);
        }
        activation.round = IPhase(PHASE_ADDRESS).currentPhase();
    }

    function _recordActivation(ActivationContext memory activation, string memory description) private {
        _checkDescription(description);
        _activations[activation.tokenAddress][activation.actionId][activation.groupId] = Activation({
            executor: activation.executor,
            stakeAmount: activation.stakeAmount,
            activatedRound: activation.round,
            deactivatedRound: 0,
            active: true,
            description: description
        });
        _lockedStakeByToken[activation.tokenAddress] += activation.stakeAmount;
        _activationStakeByActionId[activation.tokenAddress][activation.actionId] += activation.stakeAmount;
        _activationStakeByGroupId[activation.tokenAddress][activation.groupId] += activation.stakeAmount;
        _activeGroupIdsByActionId[activation.tokenAddress][activation.actionId].add(activation.groupId);
        if (_actionIdsByGroupId[activation.tokenAddress][activation.groupId].add(activation.actionId)) {
            _tokenAddressesByGroupId[activation.groupId].add(activation.tokenAddress);
        }
        _activeActionIds[activation.tokenAddress].add(activation.actionId);
        _recordStakeSnapshot(activation.tokenAddress, activation.groupId, activation.round);
        _descriptionHistory[activation.tokenAddress][activation.actionId][activation.groupId].record(activation.round, description);
        emit IGroupManagerEvents.GroupActivated({
            tokenAddress: activation.tokenAddress,
            actionId: activation.actionId,
            round: activation.round,
            groupId: activation.groupId,
            stakeAmount: activation.stakeAmount,
            description: description
        });
    }

    function _notifyActivation(ActivationContext memory activation) private {
        IGroupManagerExecutor(activation.executor).onGroupActivated{gas: ACTIVATION_CALLBACK_GAS}(
            activation.tokenAddress,
            activation.round,
            activation.actionId,
            activation.groupId,
            activation.stakeAmount
        );
    }

    function _checkDescription(string memory description) private pure {
        uint256 length = bytes(description).length;
        if (length > MAX_DESCRIPTION_BYTES) revert IGroupManagerErrors.DescriptionTooLong(length, MAX_DESCRIPTION_BYTES);
    }

    function deactivateGroup(address tokenAddress, uint256 actionId, uint256 groupId)
        external
        override
        nonReentrant
        onlyGroupOwner(groupId)
    {
        Activation storage record = _activations[tokenAddress][actionId][groupId];
        if (!record.active) revert IGroupManagerErrors.GroupNotActive(groupId);

        uint256 round = IPhase(PHASE_ADDRESS).currentPhase();
        if (round == record.activatedRound) {
            revert IGroupManagerErrors.DeactivationLockedInActivatedRound(groupId, round);
        }

        address recipient = IMemberNFT(MEMBER_NFT_ADDRESS).ownerOf(groupId);
        address executor = record.executor;
        uint256 stakeAmount = record.stakeAmount;
        record.active = false;
        record.deactivatedRound = round;
        _lockedStakeByToken[tokenAddress] -= stakeAmount;
        _activationStakeByActionId[tokenAddress][actionId] -= stakeAmount;
        _activationStakeByGroupId[tokenAddress][groupId] -= stakeAmount;
        _activeGroupIdsByActionId[tokenAddress][actionId].remove(groupId);
        if (
            _actionIdsByGroupId[tokenAddress][groupId].remove(actionId)
                && _actionIdsByGroupId[tokenAddress][groupId].count() == 0
        ) {
            _tokenAddressesByGroupId[groupId].remove(tokenAddress);
        }
        if (_activeGroupIdsByActionId[tokenAddress][actionId].count() == 0) {
            _activeActionIds[tokenAddress].remove(actionId);
        }
        _recordStakeSnapshot(tokenAddress, groupId, round);

        (bool callbackSucceeded, bytes memory reason) =
            _callDeactivationCallback(executor, tokenAddress, round, actionId, groupId, stakeAmount);
        if (!callbackSucceeded) {
            emit GroupDeactivationCallbackFailed({
                tokenAddress: tokenAddress,
                actionId: actionId,
                groupId: groupId,
                executor: executor,
                reason: reason
            });
        }

        _refundStake(tokenAddress, recipient, stakeAmount);
        emit IGroupManagerEvents.GroupDeactivated({
            tokenAddress: tokenAddress,
            actionId: actionId,
            round: round,
            groupId: groupId,
            stakeAmount: stakeAmount
        });
    }

    function setGroupDescription(address tokenAddress, uint256 actionId, uint256 groupId, string calldata description)
        external override nonReentrant onlyGroupOwner(groupId)
    {
        Activation storage record = _activations[tokenAddress][actionId][groupId];
        if (!record.active) revert IGroupManagerErrors.GroupNotActive(groupId);
        _checkDescription(description);
        string memory previous = record.description;
        record.description = description;
        uint256 round = IPhase(PHASE_ADDRESS).currentPhase();
        _descriptionHistory[tokenAddress][actionId][groupId].record(round, description);
        emit IGroupManagerEvents.GroupDescriptionChanged({
            tokenAddress: tokenAddress,
            actionId: actionId,
            round: round,
            groupId: groupId,
            description: description,
            prevDescription: previous
        });
    }

    function groupDescription(address tokenAddress, uint256 actionId, uint256 groupId)
        external view override returns (string memory)
    {
        return _activations[tokenAddress][actionId][groupId].description;
    }

    function groupDescriptionByRound(address tokenAddress, uint256 actionId, uint256 groupId, uint256 round)
        external view override returns (string memory)
    {
        return _descriptionHistory[tokenAddress][actionId][groupId].value(round);
    }

    function activationStakeByActionId(address tokenAddress, uint256 actionId)
        external
        view
        override
        returns (uint256)
    {
        return _activationStakeByActionId[tokenAddress][actionId];
    }

    function totalActivationStake(address tokenAddress) external view override returns (uint256) {
        return _lockedStakeByToken[tokenAddress];
    }

    function activationStakeByGroupId(address tokenAddress, uint256 groupId) external view override returns (uint256) {
        return _activationStakeByGroupId[tokenAddress][groupId];
    }

    function totalActivationStakeByRound(address tokenAddress, uint256 round) external view override returns (uint256) {
        _checkJoinRound(round);
        return _totalActivationStakeHistory[tokenAddress].value(round);
    }

    function activationStakeByGroupIdByRound(address tokenAddress, uint256 round, uint256 groupId)
        external
        view
        override
        returns (uint256)
    {
        _checkJoinRound(round);
        return _activationStakeHistoryByGroupId[tokenAddress][groupId].value(round);
    }

    function _checkJoinRound(uint256 round) private view {
        uint256 currentJoinRound = ActionRoundAxis.joinRound(PHASE_ADDRESS);
        if (round > currentJoinRound) {
            revert IActionExecutorErrors.RoundNotStarted(round, currentJoinRound);
        }
    }

    function activeGroupIds(address tokenAddress, uint256 actionId, uint256 offset, uint256 limit, bool reverse)
        external
        view
        override
        returns (uint256[] memory groupIds, uint256 totalCount)
    {
        return _activeGroupIdsByActionId[tokenAddress][actionId].values(offset, limit, reverse);
    }

    function tokenAddressesByGroupId(uint256 groupId, uint256 offset, uint256 limit, bool reverse)
        external
        view
        override
        returns (address[] memory tokenAddresses, uint256 totalCount)
    {
        return _tokenAddressesByGroupId[groupId].values(offset, limit, reverse);
    }

    function actionIdsByGroupId(address tokenAddress, uint256 groupId, uint256 offset, uint256 limit, bool reverse)
        external
        view
        override
        returns (uint256[] memory actionIds, uint256 totalCount)
    {
        return _actionIdsByGroupId[tokenAddress][groupId].values(offset, limit, reverse);
    }

    function actionIdsWithActiveGroups(address tokenAddress, uint256 offset, uint256 limit, bool reverse)
        external
        view
        override
        returns (uint256[] memory actionIds, uint256 totalCount)
    {
        return _activeActionIds[tokenAddress].values(offset, limit, reverse);
    }

    function hasActiveGroups(address tokenAddress, uint256 groupId) external view override returns (bool) {
        return _actionIdsByGroupId[tokenAddress][groupId].count() != 0;
    }

    function isGroupActive(address tokenAddress, uint256 actionId, uint256 groupId)
        external
        view
        override
        returns (bool)
    {
        return _activations[tokenAddress][actionId][groupId].active;
    }

    function groupActivation(address tokenAddress, uint256 actionId, uint256 groupId)
        external
        view
        override
        returns (bool active, uint256 activatedRound, uint256 deactivatedRound, address executor)
    {
        Activation storage record = _activations[tokenAddress][actionId][groupId];
        return (record.active, record.activatedRound, record.deactivatedRound, record.executor);
    }

    function _collectStake(address tokenAddress, uint256 stakeAmount) private {
        if (stakeAmount == 0) return;
        IERC20 token = IERC20(tokenAddress);
        uint256 balanceBefore = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), stakeAmount);
        uint256 received = token.balanceOf(address(this)) - balanceBefore;
        if (received != stakeAmount) revert IGroupManagerErrors.InexactStakeTransfer(stakeAmount, received);
    }

    function _refundStake(address tokenAddress, address recipient, uint256 stakeAmount) private {
        if (stakeAmount == 0) return;
        IERC20 token = IERC20(tokenAddress);
        uint256 balanceBefore = token.balanceOf(address(this));
        uint256 requiredReserve = _lockedStakeByToken[tokenAddress] + stakeAmount;
        if (balanceBefore < requiredReserve) {
            revert IGroupManagerErrors.InsufficientStakeReserve(tokenAddress, requiredReserve, balanceBefore);
        }
        uint256 recipientBalanceBefore = token.balanceOf(recipient);
        token.safeTransfer(recipient, stakeAmount);
        uint256 balanceAfter = token.balanceOf(address(this));
        uint256 recipientBalanceAfter = token.balanceOf(recipient);
        uint256 senderLoss = balanceBefore - balanceAfter;
        uint256 recipientGain = recipientBalanceAfter - recipientBalanceBefore;
        if (senderLoss != stakeAmount) revert IGroupManagerErrors.InexactStakeTransfer(stakeAmount, senderLoss);
        if (recipientGain != stakeAmount) revert IGroupManagerErrors.InexactStakeTransfer(stakeAmount, recipientGain);
    }

    function _recordStakeSnapshot(address tokenAddress, uint256 groupId, uint256 phase) private {
        uint256 joinRound = ActionRoundAxis.joinRoundAtPhase(phase);
        _totalActivationStakeHistory[tokenAddress].record(joinRound, _lockedStakeByToken[tokenAddress]);
        _activationStakeHistoryByGroupId[tokenAddress][groupId].record(
            joinRound, _activationStakeByGroupId[tokenAddress][groupId]
        );
    }

    function _callDeactivationCallback(
        address executor,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 stakeAmount
    ) private returns (bool success, bytes memory reason) {
        bytes memory callData = abi.encodeCall(
            IGroupManagerExecutor.onGroupDeactivated, (tokenAddress, round, actionId, groupId, stakeAmount)
        );
        uint256 returnDataSize;
        assembly {
            success := call(DEACTIVATION_CALLBACK_GAS, executor, 0, add(callData, 0x20), mload(callData), 0, 0)
            returnDataSize := returndatasize()
        }
        if (!success) {
            uint256 reasonLength = returnDataSize > MAX_CALLBACK_ERROR_BYTES ? MAX_CALLBACK_ERROR_BYTES : returnDataSize;
            reason = new bytes(reasonLength);
            assembly {
                returndatacopy(add(reason, 0x20), 0, reasonLength)
            }
        }
    }
}
