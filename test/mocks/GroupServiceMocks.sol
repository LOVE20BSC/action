// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {MAX_PROVIDER_LAYERS} from "../../src/ProviderIncentives.sol";
import {RoundHistoryUint256} from "@libs/RoundHistoryUint256.sol";
import {Uint256Set} from "@libs/Uint256Set.sol";
import {Pagination} from "@libs/Pagination.sol";

import {IPhase} from "@core/interfaces/IPhase.sol";

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

/// @notice Phase mock: GroupService only reads `currentPhase`.
contract MockGroupServicePhase {
    uint256 internal _currentPhase;

    function setCurrentPhase(uint256 currentPhase_) external {
        _currentPhase = currentPhase_;
    }

    function currentPhase() external view returns (uint256) {
        return _currentPhase;
    }
}

/// @notice MemberNFT mock: reverts on nonexistent ids, like the real one.
contract MockGroupServiceMemberNFT {
    mapping(uint256 => address) internal _owners;

    function setOwner(uint256 memberId, address owner) external {
        _owners[memberId] = owner;
    }

    function ownerOf(uint256 memberId) external view returns (address) {
        address owner = _owners[memberId];
        if (owner == address(0)) {
            revert IERC721Errors.ERC721NonexistentToken(memberId);
        }
        return owner;
    }
}

/// @notice Stake mock: exposes the three addresses GroupService derives plus the
///         governance vote reads used by the owner cap.
contract MockGroupServiceStake {
    using RoundHistoryUint256 for RoundHistoryUint256.History;
    address public memberNFTAddress;
    address public phaseAddress;
    address public launchAddress;

    // tokenAddress => total valid gov govPowerAmount
    mapping(address => RoundHistoryUint256.History) internal _totalGovPower;
    // tokenAddress => memberId => valid gov govPowerAmount
    mapping(address => mapping(uint256 => RoundHistoryUint256.History)) internal _govPower;
    // tokenAddress => whether governance power reads must revert
    mapping(address => bool) internal _govPowerReadsBlocked;

    function setMemberNFTAddress(address memberNFTAddress_) external {
        memberNFTAddress = memberNFTAddress_;
    }

    function setPhaseAddress(address phaseAddress_) external {
        phaseAddress = phaseAddress_;
    }

    function setLaunchAddress(address launchAddress_) external {
        launchAddress = launchAddress_;
    }

    function MEMBER_NFT_ADDRESS() external view returns (address) {
        return memberNFTAddress;
    }

    function PHASE_ADDRESS() external view returns (address) {
        return phaseAddress;
    }

    function LAUNCH_ADDRESS() external view returns (address) {
        return launchAddress;
    }

    function setTotalGovPower(address tokenAddress, uint256 govPowerAmount) external {
        _totalGovPower[tokenAddress].record(IPhase(phaseAddress).currentPhase(), govPowerAmount);
    }

    function setGovPower(address tokenAddress, uint256 memberId, uint256 govPowerAmount) external {
        _govPower[tokenAddress][memberId].record(IPhase(phaseAddress).currentPhase(), govPowerAmount);
    }

    function setTotalGovPower(address tokenAddress, uint256 round, uint256 govPowerAmount) external {
        _totalGovPower[tokenAddress].record(round, govPowerAmount);
    }

    function setGovPower(address tokenAddress, uint256 round, uint256 memberId, uint256 govPowerAmount) external {
        _govPower[tokenAddress][memberId].record(round, govPowerAmount);
    }

    function setGovPowerReadsBlocked(address tokenAddress, bool blocked) external {
        _govPowerReadsBlocked[tokenAddress] = blocked;
    }

    function totalGovPower(address tokenAddress, uint256 round) external view returns (uint256) {
        require(!_govPowerReadsBlocked[tokenAddress], "unexpected governance power read");
        return _totalGovPower[tokenAddress].value(round);
    }

    function govPower(
        address tokenAddress,
        uint256 round,
        uint256 memberId
    ) external view returns (uint256) {
        require(!_govPowerReadsBlocked[tokenAddress], "unexpected governance power read");
        return _govPower[tokenAddress][memberId].value(round);
    }
}

/// @notice Launch mock: only LOVE20 token registration is programmable.
contract MockGroupServiceLaunch {
    mapping(address => bool) internal _isLOVE20Token;

    function setLOVE20Token(address tokenAddress, bool registered) external {
        _isLOVE20Token[tokenAddress] = registered;
    }

    function isLOVE20Token(address tokenAddress) external view returns (bool) {
        return _isLOVE20Token[tokenAddress];
    }
}

/// @notice GroupActionExecutor mock: programmable per-round group ledger — the
///         served community data GroupService aggregates.
contract MockGroupServiceGroupActionExecutor {
    using Uint256Set for Uint256Set.Storage;

    struct VerifiedAction {
        uint256 reward;
        uint256 totalScore;
        uint256 verifierId;
        uint256[] groupIds;
        mapping(uint256 => uint256) scoreByGroupId;
    }

    address public MINT_ADDRESS;
    address private _groupManagerAddress;

    // tokenAddress => memberId => the member owns an active group
    mapping(address => mapping(uint256 => bool)) internal _activeGroups;
    // first round in which the application stands
    mapping(address => mapping(uint256 => uint256)) internal _applicationSinceRound;
    mapping(address => mapping(uint256 => mapping(uint256 => VerifiedAction))) internal _verifiedAction;
    mapping(address => mapping(uint256 => uint256)) internal _providerTraceDepthByActionId;
    mapping(address => mapping(uint256 => uint256)) internal _roundReward;
    mapping(address => mapping(uint256 => mapping(uint256 => uint256))) internal _verifierWeight;
    mapping(address => mapping(uint256 => mapping(uint256 => Uint256Set.Storage))) internal _joinedActions;
    bool internal _groupSliceReadsBlocked;
    struct MarketScores {
        mapping(uint256 => uint256) totalAssignedScoreByLayer;
        mapping(uint256 => mapping(uint256 => uint256)) scoreByLayerByProviderId;
    }

    mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => MarketScores)))) internal _markets;
    mapping(address => mapping(uint256 => mapping(uint256 => uint256[]))) internal _providerGroupIds;
    mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => uint256[])))) internal _providerActionIds;
    // tokenAddress => total staked
    mapping(address => mapping(uint256 => uint256)) internal _totalStaked;
    // tokenAddress => memberId => total staked
    mapping(address => mapping(uint256 => mapping(uint256 => uint256))) internal _stakedByMemberId;

    // tokenAddress => actionId => join token address (zero = action never created)
    mapping(address => mapping(uint256 => address)) internal _joinTokenAddress;

    function setHasActiveGroups(address tokenAddress, uint256 memberId, bool active) external {
        _activeGroups[tokenAddress][memberId] = active;
    }

    function setMintAddress(address mintAddress) external {
        MINT_ADDRESS = mintAddress;
    }

    function setGroupManagerAddress(address groupManagerAddress) external {
        _groupManagerAddress = groupManagerAddress;
    }

    function setJoinTokenAddress(address tokenAddress, uint256 actionId, address joinTokenAddressValue) external {
        _joinTokenAddress[tokenAddress][actionId] = joinTokenAddressValue;
    }

    function setProviderTraceDepth(address tokenAddress, uint256 actionId, uint256 depth) external {
        _providerTraceDepthByActionId[tokenAddress][actionId] = depth;
    }

    function providerTraceDepth(address tokenAddress, uint256 actionId) external view returns (uint256) {
        return _providerTraceDepthByActionId[tokenAddress][actionId];
    }

    function joinTokenAddress(address tokenAddress, uint256 actionId) external view returns (address) {
        return _joinTokenAddress[tokenAddress][actionId];
    }

    function setVerifierApplication(
        address tokenAddress,
        uint256 verifierId,
        uint256 sinceRound
    ) external {
        _applicationSinceRound[tokenAddress][verifierId] = sinceRound;
    }

    function setGroupLedger(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256[] calldata groupIds,
        uint256[] calldata scores,
        uint256 verifierId
    ) external {
        VerifiedAction storage action = _verifiedAction[tokenAddress][actionId][round];
        for (uint256 i = 0; i < action.groupIds.length; i++) {
            uint256 groupId = action.groupIds[i];
            delete action.scoreByGroupId[groupId];
            _joinedActions[tokenAddress][round][groupId].remove(actionId);
        }
        action.groupIds = groupIds;
        uint256 totalScore;
        for (uint256 i = 0; i < groupIds.length; i++) {
            uint256 groupId = groupIds[i];
            _joinedActions[tokenAddress][round][groupId].add(actionId);
            action.scoreByGroupId[groupId] = scores[i];
            totalScore += scores[i];
        }
        action.totalScore = totalScore;
        _setActionReward(action, tokenAddress, round, totalScore, verifierId);
    }

    function setActionReward(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 reward
    ) external {
        VerifiedAction storage action = _verifiedAction[tokenAddress][actionId][round];
        _setActionReward(action, tokenAddress, round, reward, action.verifierId);
    }

    function _setActionReward(
        VerifiedAction storage action,
        address tokenAddress,
        uint256 round,
        uint256 reward,
        uint256 verifierId
    ) private {
        _roundReward[tokenAddress][round] = _roundReward[tokenAddress][round] - action.reward + reward;
        _verifierWeight[tokenAddress][round][action.verifierId] -= action.reward;
        _verifierWeight[tokenAddress][round][verifierId] += reward;
        action.reward = reward;
        action.verifierId = verifierId;
    }

    function setGroupSliceReadsBlocked(bool blocked) external {
        _groupSliceReadsBlocked = blocked;
    }

    function setMarketScores(
        address tokenAddress, uint256 round, uint256 actionId, uint256 groupId,
        uint256 externalScore, uint256 providerId, uint256 individualScore
    ) external {
        MarketScores storage scores = _markets[tokenAddress][actionId][round][groupId];
        _providerTraceDepthByActionId[tokenAddress][actionId] = 1;
        scores.totalAssignedScoreByLayer[0] = externalScore;
        scores.scoreByLayerByProviderId[0][providerId] = individualScore;
        if (providerId != groupId && individualScore != 0) {
            _recordProviderSource(tokenAddress, round, actionId, groupId, providerId);
        }
    }

    function setMarketScoresAtLayer(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 layer,
        uint256 providerId,
        uint256 individualScore
    ) external {
        MarketScores storage scores = _markets[tokenAddress][actionId][round][groupId];
        scores.scoreByLayerByProviderId[layer][providerId] = individualScore;
        scores.totalAssignedScoreByLayer[layer] += individualScore;
        if (providerId != groupId && individualScore != 0) {
            _recordProviderSource(tokenAddress, round, actionId, groupId, providerId);
        }
    }

    function _recordProviderSource(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId
    ) private {
        uint256[] storage actionIds = _providerActionIds[tokenAddress][round][providerId][groupId];
        if (actionIds.length == 0) _providerGroupIds[tokenAddress][round][providerId].push(groupId);
        for (uint256 i = 0; i < actionIds.length; ++i) {
            if (actionIds[i] == actionId) return;
        }
        actionIds.push(actionId);
    }

    function providerScoreAtLayer(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 score, uint256 groupFinalScore) {
        uint256 depth = _providerTraceDepthByActionId[tokenAddress][actionId];
        groupFinalScore = _verifiedAction[tokenAddress][actionId][round].scoreByGroupId[groupId];
        if (layer >= MAX_PROVIDER_LAYERS) return (0, groupFinalScore);
        if (layer >= depth) return (providerId == groupId ? groupFinalScore : 0, groupFinalScore);
        MarketScores storage scores = _markets[tokenAddress][actionId][round][groupId];
        score = providerId == groupId
            ? groupFinalScore - scores.totalAssignedScoreByLayer[layer]
            : scores.scoreByLayerByProviderId[layer][providerId];
    }

    function _providerRewardAtLayer(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 layer
    ) private view returns (uint256) {
        VerifiedAction storage action = _verifiedAction[tokenAddress][actionId][round];
        if (action.reward == 0 || action.totalScore == 0) return 0;
        MarketScores storage scores = _markets[tokenAddress][actionId][round][groupId];
        uint256 groupScore = action.scoreByGroupId[groupId];
        if (layer >= MAX_PROVIDER_LAYERS) return 0;
        if (layer >= _providerTraceDepthByActionId[tokenAddress][actionId]) {
            return providerId == groupId ? Math.mulDiv(action.reward, groupScore, action.totalScore) : 0;
        }
        uint256 score = providerId == groupId
            ? groupScore - scores.totalAssignedScoreByLayer[layer]
            : scores.scoreByLayerByProviderId[layer][providerId];
        return Math.mulDiv(action.reward, score, action.totalScore);
    }

    function groupIdsWithProviderRewardByProviderId(
        address tokenAddress,
        uint256 round,
        uint256 providerId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory groupIds, uint256 totalCount) {
        uint256[] storage all = _providerGroupIds[tokenAddress][round][providerId];
        totalCount = all.length;
        uint256[] memory indices = Pagination.paginateIndices(totalCount, offset, limit, reverse);
        groupIds = new uint256[](indices.length);
        for (uint256 i; i < indices.length; ++i) groupIds[i] = all[indices[i]];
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
        uint256[] storage all = _providerActionIds[tokenAddress][round][providerId][groupId];
        totalCount = all.length;
        uint256[] memory indices = Pagination.paginateIndices(totalCount, offset, limit, reverse);
        actionIds = new uint256[](indices.length);
        for (uint256 i; i < indices.length; ++i) actionIds[i] = all[indices[i]];
    }

    function setTotalStaked(address tokenAddress, uint256 phase, uint256 amount) external {
        _totalStaked[tokenAddress][phase] = amount;
    }

    function setStakedByMemberId(address tokenAddress, uint256 phase, uint256 memberId, uint256 amount) external {
        _stakedByMemberId[tokenAddress][phase][memberId] = amount;
    }

    function hasActiveGroups(address tokenAddress, uint256 memberId) external view returns (bool) {
        return _activeGroups[tokenAddress][memberId];
    }

    function hasVerifierApplicationByRound(address tokenAddress, uint256 round, uint256 verifierId)
        external view returns (bool)
    {
        uint256 sinceRound = _applicationSinceRound[tokenAddress][verifierId];
        return sinceRound != 0 && round >= sinceRound;
    }

    function generatedActionReward(address tokenAddress, uint256 round, uint256 actionId) external view returns (uint256) {
        return _verifiedAction[tokenAddress][actionId][round].reward;
    }

    function generatedActionRewardByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    )
        public
        view
        returns (uint256)
    {
        require(!_groupSliceReadsBlocked, "unexpected group slice read");
        VerifiedAction storage action = _verifiedAction[tokenAddress][actionId][round];
        uint256 score = action.scoreByGroupId[groupId];
        return score == 0 ? 0 : Math.mulDiv(action.reward, score, action.totalScore);
    }

    function providerGeneratedActionRewardByGroupIdByLayer(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256) {
        return _providerRewardAtLayer(tokenAddress, round, actionId, groupId, providerId, layer);
    }

    function providerGeneratedActionRewardsByGroupIdByLayers(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata layers
    ) external view returns (uint256[] memory rewardAmounts) {
        rewardAmounts = new uint256[](layers.length);
        for (uint256 i; i < layers.length; ++i) {
            rewardAmounts[i] = _providerRewardAtLayer(tokenAddress, round, actionId, groupId, providerId, layers[i]);
        }
    }

    function totalGeneratedActionRewardByGroupId(
        address tokenAddress,
        uint256 round,
        uint256 groupId
    ) external view returns (uint256 rewardAmount) {
        uint256[] storage actionIds = _joinedActions[tokenAddress][round][groupId].items;
        for (uint256 i; i < actionIds.length; ++i) {
            rewardAmount += generatedActionRewardByGroupId(tokenAddress, round, actionIds[i], groupId);
        }
    }

    function totalProviderGeneratedActionRewardByGroupIdByLayer(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256 layer
    ) external view returns (uint256 rewardAmount) {
        uint256[] storage actionIds = _joinedActions[tokenAddress][round][groupId].items;
        for (uint256 i; i < actionIds.length; ++i) {
            rewardAmount += _providerRewardAtLayer(tokenAddress, round, actionIds[i], groupId, providerId, layer);
        }
    }

    function totalProviderGeneratedActionRewardsByGroupIdByLayers(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 providerId,
        uint256[] calldata layers
    ) external view returns (uint256[] memory rewardAmounts) {
        rewardAmounts = new uint256[](layers.length);
        uint256[] storage actionIds = _joinedActions[tokenAddress][round][groupId].items;
        for (uint256 i; i < actionIds.length; ++i) {
            for (uint256 j; j < layers.length; ++j) {
                rewardAmounts[j] += _providerRewardAtLayer(
                    tokenAddress, round, actionIds[i], groupId, providerId, layers[j]
                );
            }
        }
    }

    function totalGeneratedActionReward(
        address tokenAddress,
        uint256 round
    ) external view returns (uint256) {
        return _roundReward[tokenAddress][round];
    }

    function totalGeneratedActionRewardByVerifierId(address tokenAddress, uint256 round, uint256 verifierId)
        external view returns (uint256)
    {
        return _verifierWeight[tokenAddress][round][verifierId];
    }

    function totalActivationStakeByPhase(address tokenAddress, uint256 phase) external view returns (uint256) {
        return _totalStaked[tokenAddress][phase];
    }

    function GROUP_MANAGER_ADDRESS() external view returns (address) {
        return _groupManagerAddress;
    }

    function activationStakeByPhaseByGroupId(address tokenAddress, uint256 phase, uint256 groupId)
        external
        view
        returns (uint256)
    {
        return _stakedByMemberId[tokenAddress][phase][groupId];
    }

    function totalVerifierStakeByRound(
        address,
        uint256
    ) external pure returns (uint256 amount) {
        return 0;
    }

    function totalVerifierStakeByRoundByVerifierId(
        address,
        uint256,
        uint256
    ) external pure returns (uint256 amount) {
        return 0;
    }
}

/// @notice Service token mock: ERC20 surface plus the LOVE20 `burn` the executor
///         calls on the owner overflow. `burn` always burns the caller's balance,
///         matching `LOVE20Token.burn`.
contract MockGroupServiceToken {
    event Transfer(
        address indexed from,
        address indexed to,
        uint256 value
    );
    event TokenBurned(
        address indexed from,
        uint256 amount
    );

    uint256 internal _totalSupply;
    uint256 public burnedTotal;
    mapping(address => uint256) internal _balanceOf;

    function mint(address to, uint256 amount) external {
        _totalSupply += amount;
        _balanceOf[to] += amount;
        emit Transfer({
            from: address(0),
            to: to,
            value: amount
        });
    }

    function burn(uint256 amount) external {
        _balanceOf[msg.sender] -= amount;
        _totalSupply -= amount;
        burnedTotal += amount;
        emit TokenBurned({
            from: msg.sender,
            amount: amount
        });
    }

    function balanceOf(address account) external view returns (uint256) {
        return _balanceOf[account];
    }

    function totalSupply() external view returns (uint256) {
        return _totalSupply;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _balanceOf[msg.sender] -= amount;
        _balanceOf[to] += amount;
        emit Transfer({
            from: msg.sender,
            to: to,
            value: amount
        });
        return true;
    }
}
