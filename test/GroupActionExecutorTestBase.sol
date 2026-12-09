// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupActionExecutor} from "../src/GroupActionExecutor.sol";
import {GroupManager} from "../src/GroupManager.sol";
import {GroupMemberRelation} from "../src/GroupMemberRelation.sol";
import {IMemberRewardExecutor} from "../src/interfaces/IMemberRewardExecutor.sol";
import {GroupActionCreationParams} from "../src/interfaces/IGroupActionExecutor.sol";
import {GroupConfig} from "../src/interfaces/IGroupActionManager.sol";
import {
    MockGroupActionExecutorStake,
    MockGroupActionToken,
    MockGroupActionVote
} from "./mocks/GroupActionExecutorMocks.sol";
import {MockGroupActionMemberNFT, MockGroupActionPhase} from "./mocks/GroupActionMocks.sol";
import {MockMint} from "./mocks/MockMint.sol";
import {MockStakeLocator} from "./mocks/StakeLocator.sol";
import {ProposalRewardStatus} from "@core/interfaces/IMint.sol";

interface GroupActionExecutorVm {
    struct Log {
        bytes32[] topics;
        bytes data;
        address emitter;
    }

    function prank(address sender) external;
    function expectRevert(bytes calldata data) external;
    function expectRevert() external;
    function expectCall(address callee, bytes calldata data) external;
    function roll(uint256 blockNumber) external;
    function expectEmit(bool checkTopic1, bool checkTopic2, bool checkTopic3, bool checkData) external;
    function expectEmit(bool checkTopic1, bool checkTopic2, bool checkTopic3, bool checkData, address emitter) external;
    function recordLogs() external;
    function getRecordedLogs() external returns (Log[] memory logs);
    function mockCallRevert(address callee, bytes calldata data, bytes calldata revertData) external;
    function clearMockedCalls() external;
}

/// @dev Executor-level suite: deploys the real Executor with thin mocks for the
///      Stake/Vote/Mint periphery, drives the full round chain
///      (create -> apply/vote -> activate -> join -> verify -> settle) through
///      the real entry points and asserts the settle split against finalScore.
abstract contract GroupActionExecutorTestBase {
    GroupActionExecutorVm internal constant vm =
        GroupActionExecutorVm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 internal constant PRECISION = 1e18;
    uint256 internal constant ACTION_ID = 21;
    uint256 internal constant GROUP_ID = 5;
    uint256 internal constant GROUP_B_ID = 7;
    uint256 internal constant CREATION_PHASE = 2;
    uint256 internal constant PHASE_BLOCKS = 1000;
    uint256 internal constant PROPOSAL_REWARD = 1000e18;
    uint256 internal constant ACTIVATION_STAKE = 100e18;
    uint256 internal constant VERIFIER_STAKE = 40e18;
    uint256 internal constant PROVIDER_QUOTA = 150e18;

    uint256 internal constant MEMBER1_ID = 1;
    uint256 internal constant MEMBER2_ID = 2;
    uint256 internal constant PROVIDER_ID = 4;
    uint256 internal constant GROUP_OWNER_ID = 5;
    uint256 internal constant VERIFIER_ID = 6;

    address internal constant MEMBER1 = address(0x1001);
    address internal constant MEMBER2 = address(0x1002);
    address internal constant PROVIDER = address(0x1004);
    address internal constant GROUP_OWNER = address(0x1005);
    address internal constant VERIFIER = address(0x1006);

    GroupActionExecutor internal executor;
    GroupManager internal groupManager;
    GroupMemberRelation internal groupMemberRelation;
    MockGroupActionPhase internal phase;
    MockGroupActionExecutorStake internal stake;
    MockGroupActionMemberNFT internal memberNFT;
    MockGroupActionVote internal vote;
    MockMint internal mint;
    MockStakeLocator internal submit;
    MockGroupActionToken internal token;
    MockGroupActionToken internal joinToken;

    function setUp() public virtual {
        _deployMocks();
        _deployActionInfrastructure();
        _configurePhase();
        _createAction(ACTION_ID);
        _fundTokenFor(VERIFIER, VERIFIER_STAKE);
    }

    function _deployActionInfrastructure() internal {
        groupManager = new GroupManager(address(mint));
        groupMemberRelation = new GroupMemberRelation(address(groupManager));
        executor = new GroupActionExecutor(address(mint), address(groupManager), address(groupMemberRelation));
    }

    function _deployFreshExecutor() internal {
        groupManager = new GroupManager(address(mint));
        groupMemberRelation = new GroupMemberRelation(address(groupManager));
        executor = new GroupActionExecutor(address(mint), address(groupManager), address(groupMemberRelation));
        submit.setProposalExecutor(address(token), ACTION_ID, address(executor));
        vm.prank(VERIFIER);
        token.approve(address(executor), type(uint256).max);
    }

    function _deployMocks() internal {
        phase = new MockGroupActionPhase();
        stake = new MockGroupActionExecutorStake();
        memberNFT = new MockGroupActionMemberNFT();
        vote = new MockGroupActionVote();
        mint = new MockMint();
        submit = new MockStakeLocator(address(stake));
        token = new MockGroupActionToken();
        joinToken = new MockGroupActionToken();

        memberNFT.setOwner(MEMBER1_ID, MEMBER1);
        memberNFT.setOwner(MEMBER2_ID, MEMBER2);
        memberNFT.setOwner(PROVIDER_ID, PROVIDER);
        memberNFT.setOwner(GROUP_OWNER_ID, GROUP_OWNER);
        memberNFT.setOwner(VERIFIER_ID, VERIFIER);

        stake.setMemberNFTAddress(address(memberNFT));
        stake.setPhaseAddress(address(phase));
        stake.setVoteAddress(address(vote));
        vote.setStakeAddress(address(stake));
        mint.setMemberNFTAddress(address(memberNFT));
        mint.setPhaseAddress(address(phase));
        mint.setSubmitAddress(address(submit));
        mint.setVoteAddress(address(vote));
        stake.setTotalGovPower(address(token), 1000e18);
        stake.setGovPower(address(token), MEMBER1_ID, 100e18);
        stake.setGovPower(address(token), VERIFIER_ID, 100e18);

        vote.setVotesNum(address(token), CREATION_PHASE, 1000e18);
        vote.setVotesNumByProposalId(address(token), CREATION_PHASE, ACTION_ID, 1000e18);
    }

    function _configurePhase() internal {
        for (uint256 i = 1; i <= 12; i++) {
            phase.setPhaseInfo(i, i * PHASE_BLOCKS, PHASE_BLOCKS);
        }
        phase.setCurrentPhase(CREATION_PHASE);
        vm.roll(CREATION_PHASE * PHASE_BLOCKS);
    }

    function _atPhase(uint256 currentPhase) internal {
        phase.setCurrentPhase(currentPhase);
        vm.roll(currentPhase * PHASE_BLOCKS);
    }

    function _targetData() internal view returns (bytes memory) {
        return abi.encode(_groupCreationParams());
    }

    function _targetDataWithTraceDepth(uint256 providerTraceDepth) internal view returns (bytes memory) {
        GroupActionCreationParams memory params = _groupCreationParams();
        params.providerTraceDepth = providerTraceDepth;
        return abi.encode(params);
    }

    function _groupCreationParams() internal view returns (GroupActionCreationParams memory) {
        return GroupActionCreationParams({
            joinTokenAddress: address(joinToken),
            activationStakeAmount: ACTIVATION_STAKE,
            maxJoinAmountRatio: PRECISION,
            activationMinGovRatio: 0,
            verifierStakeAmount: VERIFIER_STAKE,
            verifierPunishmentRatio: 9e17,
            providerTraceDepth: 2,
            verificationKeys: new string[](0),
            verificationDescriptions: new string[](0)
        });
    }

    function _targetDataWith(
        address joinTokenAddress,
        uint256 stakeAmount,
        uint256 ratio,
        uint256 minGovRatio,
        uint256 verifierStake
    ) internal pure returns (bytes memory) {
        return abi.encode(GroupActionCreationParams({
            joinTokenAddress: joinTokenAddress,
            activationStakeAmount: stakeAmount,
            maxJoinAmountRatio: ratio,
            activationMinGovRatio: minGovRatio,
            verifierStakeAmount: verifierStake,
            verifierPunishmentRatio: 9e17,
            providerTraceDepth: 2,
            verificationKeys: new string[](0),
            verificationDescriptions: new string[](0)
        }));
    }

    function _createAction(uint256 actionId) internal {
        submit.setProposalExecutor(address(token), actionId, address(executor));
        vm.prank(address(submit));
        executor.onProposalCreated(address(token), actionId, _targetData());
    }

    function _targetDataWithSchema(
        string[] memory keys,
        string[] memory descriptions
    ) internal view returns (bytes memory) {
        GroupActionCreationParams memory params = _groupCreationParams();
        params.verificationKeys = keys;
        params.verificationDescriptions = descriptions;
        return abi.encode(params);
    }

    function _createActionWith(uint256 actionId, bytes memory targetData) internal {
        _createActionOn(address(token), actionId, targetData);
    }

    function _createActionOn(address tokenAddress, uint256 actionId, bytes memory targetData) internal {
        submit.setProposalExecutor(tokenAddress, actionId, address(executor));
        vm.prank(address(submit));
        executor.onProposalCreated(tokenAddress, actionId, targetData);
    }

    function _joinVerifierCandidate() internal {
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID, "verifier");
    }

    function _castVerifierVotes() internal {
        _castVotesFor(VERIFIER_ID, 100e18);
    }

    function _castVotesFor(uint256 verifierId, uint256 votes) internal {
        _castVotesFromAt(MEMBER1_ID, verifierId, votes, CREATION_PHASE);
    }

    function _castVotesForAt(uint256 verifierId, uint256 votes, uint256 round) internal {
        _castVotesFromAt(MEMBER1_ID, verifierId, votes, round);
    }

    function _castVotesFrom(uint256 voterId, uint256 verifierId, uint256 votes) internal {
        _castVotesFromAt(voterId, verifierId, votes, CREATION_PHASE);
    }

    function _castVotesFromAt(uint256 voterId, uint256 verifierId, uint256 votes, uint256 round) internal {
        vm.prank(address(vote));
        executor.onProposalVoted(address(token), round, ACTION_ID, voterId, votes, abi.encode(verifierId));
    }

    function _castVotesForActionAt(
        uint256 actionId,
        uint256 voterId,
        uint256 verifierId,
        uint256 votes,
        uint256 round
    ) internal {
        vm.prank(address(vote));
        executor.onProposalVoted(address(token), round, actionId, voterId, votes, abi.encode(verifierId));
    }

    function _activateGroup() internal {
        _activateGroupWith(GROUP_ID, _defaultConfig());
    }

    function _activateGroupWith(uint256 groupId, GroupConfig memory config) internal {
        vm.prank(GROUP_OWNER);
        groupManager.activateGroup(address(token), ACTION_ID, groupId, abi.encode(config));
    }

    function _defaultConfig() internal pure returns (GroupConfig memory) {
        return GroupConfig({description: "group", maxCapacity: 0, minJoinAmount: 1e18, maxJoinAmount: 0, maxAccounts: 0});
    }

    function _deactivateGroup(uint256 groupId) internal {
        vm.prank(GROUP_OWNER);
        groupManager.deactivateGroup(address(token), ACTION_ID, groupId);
    }

    function _activateGroupOn(address tokenAddress, uint256 actionId, uint256 groupId) internal {
        submit.setProposalExecutor(tokenAddress, actionId, address(executor));
        address groupOwner = memberNFT.ownerOf(groupId);
        vm.prank(groupOwner);
        MockGroupActionToken(tokenAddress).approve(address(groupManager), type(uint256).max);
        vm.prank(groupOwner);
        groupManager.activateGroup(tokenAddress, actionId, groupId, abi.encode(_defaultConfig()));
    }

    function _joinOn(address tokenAddress, uint256 actionId, uint256 groupId, uint256 memberId, uint256 amount)
        internal
    {
        vm.prank(_memberAddress(memberId));
        executor.join(tokenAddress, actionId, groupId, memberId, amount, 0, new string[](0));
    }

    function _exitOn(address tokenAddress, uint256 actionId, uint256 memberId) internal {
        vm.prank(_memberAddress(memberId));
        executor.exit(tokenAddress, actionId, memberId);
    }

    function _fundTokenFor(address account, uint256 amount) internal {
        token.mint(account, amount);
        vm.prank(account);
        token.approve(address(executor), type(uint256).max);
        vm.prank(account);
        token.approve(address(groupManager), type(uint256).max);
    }

    function _fundJoinTokenFor(address account, uint256 amount) internal {
        joinToken.mint(account, amount);
        vm.prank(account);
        joinToken.approve(address(executor), type(uint256).max);
    }

    function _fundVerifierStakeFor(address account) internal {
        _fundTokenFor(account, VERIFIER_STAKE);
    }

    // Give ledger-only fixtures a permanent first hop without adding a member to their scored roster.
    function _establishProvider(uint256 groupId, uint256 providerId) internal {
        address owner = memberNFT.ownerOf(providerId);
        _fundJoinTokenFor(owner, 1e18);
        vm.prank(owner);
        executor.join(address(token), ACTION_ID, groupId, providerId, 1e18, 0, new string[](0));
        vm.prank(owner);
        executor.exit(address(token), ACTION_ID, providerId);
        vm.prank(owner);
        joinToken.transfer(address(this), 1e18);
    }

    function _grantQuota(uint256 providerId, uint256 memberId, uint256 amount) internal {
        uint256[] memory memberIds = new uint256[](1);
        memberIds[0] = memberId;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = amount;
        vm.prank(_memberAddress(providerId));
        executor.addProviderQuota(address(token), ACTION_ID, GROUP_ID, providerId, memberIds, amounts);
    }

    function _join(uint256 memberId, uint256 amount, uint256 providerId) internal {
        _joinAt(GROUP_ID, memberId, amount, providerId);
    }

    function _joinAt(uint256 groupId, uint256 memberId, uint256 amount, uint256 providerId) internal {
        vm.prank(_memberAddress(memberId));
        executor.join(address(token), ACTION_ID, groupId, memberId, amount, providerId, new string[](0));
    }

    function _withdraw(uint256 memberId, uint256 amount) internal {
        vm.prank(_memberAddress(memberId));
        executor.withdraw(address(token), ACTION_ID, memberId, amount);
    }

    function _exit(uint256 memberId) internal {
        vm.prank(_memberAddress(memberId));
        executor.exit(address(token), ACTION_ID, memberId);
    }

    function _quotaRemove(uint256 providerId, uint256 memberId) internal {
        vm.prank(_memberAddress(providerId));
        executor.removeProviderQuota(address(token), ACTION_ID, GROUP_ID, providerId, _ids(memberId));
    }

    function _ids(uint256 a) internal pure returns (uint256[] memory out) {
        out = new uint256[](1);
        out[0] = a;
    }

    function _submitScores(uint256[] memory scores) internal {
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), ACTION_ID, VERIFIER_ID, GROUP_ID, 0, scores);
    }

    function _settle(uint256 round, uint256 memberId) internal returns (uint256 mintAmount) {
        vm.prank(_memberAddress(memberId));
        return IMemberRewardExecutor(address(executor)).mintMemberReward(address(token), round, ACTION_ID, memberId);
    }

    function _fundExecutor(uint256 amount) internal {
        token.mint(address(executor), amount);
    }

    function _setProposalReward(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 amount
    ) internal {
        mint.setProposalReward(
            tokenAddress, round, actionId, amount, ProposalRewardStatus.Unsettled
        );
    }

    /// @dev Drives creation-phase voting plus the join phase up to two members
    ///      (one own-amount join, one provider-quota join); ends at phase 3.
    function _prepareRound() internal {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, PROVIDER_QUOTA);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, PROVIDER_QUOTA);
        _join(MEMBER1_ID, 100e18, 0);
        _join(MEMBER2_ID, PROVIDER_QUOTA, PROVIDER_ID);
    }

    /// @dev Creation-phase application and votes, then the join phase with the
    ///      group active; ends at phase 3.
    function _openJoinPhase() internal {
        _joinVerifierCandidate();
        _castVerifierVotes();
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE * 5);
        _activateGroup();
    }

    // The per-key read lives on the round-aware entry now: the latest record is the one at the
    // current join round, so matching the key over that page is the same value.
    function _verificationValue(
        address tokenAddress,
        uint256 actionId,
        uint256 memberId,
        string memory key
    ) internal view returns (string memory) {
        (string[] memory keys, string[] memory values) =
            executor.verificationInfosByRound(tokenAddress, executor.currentJoinRound(), actionId, memberId);
        for (uint256 i; i < keys.length; i++) {
            if (keccak256(bytes(keys[i])) == keccak256(bytes(key))) return values[i];
        }
        return "";
    }

    function _memberAddress(uint256 memberId) internal pure returns (address) {
        if (memberId == MEMBER1_ID) return MEMBER1;
        if (memberId == MEMBER2_ID) return MEMBER2;
        if (memberId == PROVIDER_ID) return PROVIDER;
        if (memberId == GROUP_OWNER_ID) return GROUP_OWNER;
        return VERIFIER;
    }
}
