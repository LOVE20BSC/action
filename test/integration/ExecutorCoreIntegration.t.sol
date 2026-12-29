// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {Vm} from "@forge-std/Vm.sol";

import {GroupActionExecutor} from "../../src/GroupActionExecutor.sol";
import {GroupManager} from "../../src/GroupManager.sol";
import {GroupMemberRelation} from "../../src/GroupMemberRelation.sol";
import {GroupJoin} from "../../src/GroupJoin.sol";
import {GroupServiceExecutor} from "../../src/GroupServiceExecutor.sol";
import {IActionExecutorErrors} from "../../src/interfaces/IActionExecutor.sol";
import {GroupActionCreationParams, IGroupActionExecutor} from "../../src/interfaces/IGroupActionExecutor.sol";
import {IGroupJoinErrors, JoinInfo} from "../../src/interfaces/IGroupJoin.sol";
import {IGroupExitCallback} from "../../src/interfaces/IGroupJoinExecutor.sol";
import {IGroupManagerExecutor} from "../../src/interfaces/IGroupManagerExecutor.sol";
import {IGroupActionVerifyErrors, VerifierElectionStatus} from "../../src/interfaces/IGroupActionVerify.sol";
import {GroupServiceCreationParams, ServiceActionInfo} from "../../src/interfaces/IGroupServiceExecutor.sol";
import {MemberRewardStatus} from "../../src/interfaces/IMemberRewardExecutor.sol";
import {MockProposalExecutor} from "../mocks/ProposalExecutorMocks.sol";
import {MockUniswapV2Factory, MockUniswapV2Router} from "../mocks/UniswapV2Mocks.sol";

import {Launch} from "@core/Launch.sol";
import {LOVE20Token} from "@core/LOVE20Token.sol";
import {MemberNFT} from "@core/MemberNFT.sol";
import {Mint} from "@core/Mint.sol";
import {Phase} from "@core/Phase.sol";
import {Stake} from "@core/Stake.sol";
import {Submit} from "@core/Submit.sol";
import {Vote} from "@core/Vote.sol";
import {DistributorMode, LaunchInitParams} from "@core/interfaces/ILaunch.sol";
import {IMintErrors, ProposalRewardStatus} from "@core/interfaces/IMint.sol";
import {ExecutorMode, ProposalBody} from "@core/interfaces/ISubmit.sol";
import {DexConfig} from "@core/interfaces/IStake.sol";

abstract contract ExecutorCoreIntegrationFixture {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 internal constant PHASE_ORIGIN = 100;
    uint256 internal constant BLOCKS_PER_PHASE = 1000;
    uint256 internal constant ROLL_PAST_ROUND0 = 200;
    uint256 internal constant STAKE_AMOUNT = 5000;
    uint256 internal constant BOOST_AMOUNT = 100;
    uint256 internal constant PROMISED_WAITING_PHASES = 1;
    uint256 internal constant TOKEN_TRANSFER_AMOUNT = 10_000;

    Phase internal phase;
    MemberNFT internal memberNFT;
    Mint internal mint;
    Vote internal vote;
    Submit internal submit;
    Stake internal stake;
    Launch internal launch;
    MockProposalExecutor internal executor;
    MockUniswapV2Factory internal factory;
    MockUniswapV2Router internal router;
    LOVE20Token internal rootToken;
    LOVE20Token internal token;
    GroupManager internal groupManager;
    GroupMemberRelation internal groupMemberRelation;
    GroupJoin internal groupJoin;

    function _newGroupActionExecutor() internal returns (GroupActionExecutor group) {
        groupManager = new GroupManager(address(mint));
        groupJoin = new GroupJoin(address(groupManager));
        groupMemberRelation = GroupMemberRelation(groupJoin.GROUP_MEMBER_RELATION_ADDRESS());
        group = new GroupActionExecutor(address(mint), address(groupJoin));
    }

    address internal owner = address(this);
    address internal distributor = address(0x9001);
    address internal member1 = address(0x1001);
    address internal member2 = address(0x1002);

    function _setUpProtocol(uint256 submitMinRatio, uint256 proposalMinVoteRatio) internal {
        _setUpProtocol(submitMinRatio, proposalMinVoteRatio, 50_000, 1_000_000);
    }

    function _setUpProtocol(
        uint256 submitMinRatio,
        uint256 proposalMinVoteRatio,
        uint256 launchAmount,
        uint256 maxSupply
    ) internal {
        phase = new Phase(PHASE_ORIGIN, BLOCKS_PER_PHASE, 3600, 10, 50);
        factory = new MockUniswapV2Factory();
        router = new MockUniswapV2Router();
        rootToken = new LOVE20Token(
            "RootCommunity", "ROOT", 1_000_000, 100_000_000, owner, owner, address(this)
        );

        uint256 nonce = vm.getNonce(address(this));
        address predictedMemberNFT = vm.computeCreateAddress(address(this), nonce + 1);
        address predictedVote = vm.computeCreateAddress(address(this), nonce + 4);
        address predictedMint = vm.computeCreateAddress(address(this), nonce + 5);

        launch = new Launch(
            LaunchInitParams({
                mintAddress: predictedMint,
                memberNFTAddress: predictedMemberNFT,
                rootParentTokenAddress: address(rootToken),
                pairFactoryAddress: address(factory),
                distributor: distributor,
                launchCountThresholdRatio: 1e16,
                maxLaunchCount: 1000,
                tokenSymbolLength: 4,
                launchAmount: launchAmount,
                maxSupply: maxSupply,
                name: "TestCommunity",
                symbol: "TEST"
            })
        );
        token = LOVE20Token(launch.FIRST_TOKEN_ADDRESS());

        memberNFT = new MemberNFT(1e18, 4, 2, 20, address(token));
        stake = new Stake(
            address(phase),
            address(memberNFT),
            predictedVote,
            address(launch),
            DexConfig({
                router: address(router),
                pairFactory: address(factory),
                swapFeeForLpRatio: 3_000_000_000_000_000,
                swapFeeForProtocolRatio: 0
            }),
            1,
            100,
            3e15,
            2,
            5
        );
        submit = new Submit(address(phase), address(stake), address(memberNFT), submitMinRatio);
        vote = new Vote(address(phase), address(stake), address(submit), address(memberNFT), predictedMint);
        mint = new Mint(
            address(phase),
            address(vote),
            address(submit),
            address(launch),
            address(memberNFT),
            proposalMinVoteRatio,
            1e17,
            1e17
        );
        executor = new MockProposalExecutor(address(mint));

        vm.roll(block.number + ROLL_PAST_ROUND0);
        _setUpMembers();
    }

    function _setUpMembers() internal {
        vm.prank(distributor);
        token.transfer(member1, TOKEN_TRANSFER_AMOUNT);
        vm.prank(distributor);
        token.transfer(member2, TOKEN_TRANSFER_AMOUNT);
        vm.prank(owner);
        rootToken.transfer(member1, TOKEN_TRANSFER_AMOUNT);
        vm.prank(owner);
        rootToken.transfer(member2, TOKEN_TRANSFER_AMOUNT);

        vm.startPrank(member1);
        memberNFT.mint("Alice");
        token.approve(address(stake), type(uint256).max);
        rootToken.approve(address(stake), type(uint256).max);
        stake.stakeLiquidity(
            address(token),
            STAKE_AMOUNT,
            STAKE_AMOUNT,
            PROMISED_WAITING_PHASES,
            1,
            type(uint256).max
        );
        stake.stakeBoost(
            address(token),
            BOOST_AMOUNT,
            PROMISED_WAITING_PHASES,
            1,
            type(uint256).max
        );
        vm.stopPrank();

        vm.startPrank(member2);
        memberNFT.mint("Bob");
        token.approve(address(stake), type(uint256).max);
        rootToken.approve(address(stake), type(uint256).max);
        stake.stakeLiquidity(
            address(token),
            STAKE_AMOUNT,
            STAKE_AMOUNT,
            PROMISED_WAITING_PHASES,
            2,
            type(uint256).max
        );
        stake.stakeBoost(
            address(token),
            BOOST_AMOUNT,
            PROMISED_WAITING_PHASES,
            2,
            type(uint256).max
        );
        vm.stopPrank();
    }

    function _createActionProposal(uint256 memberId) internal returns (uint256 proposalId) {
        return _submitActionProposal(memberId, "Action proposal", address(executor), "");
    }

    function _submitActionProposal(
        uint256 memberId,
        string memory title,
        address proposalExecutor,
        bytes memory creationData
    ) internal returns (uint256 proposalId) {
        address proposer = memberNFT.ownerOf(memberId);
        uint256 round = phase.currentPhase();
        vm.prank(proposer);
        proposalId = submit.submitNewProposal(
            address(token),
            memberId,
            ProposalBody({
                title: title,
                details: "details",
                executor: proposalExecutor,
                executorMode: ExecutorMode.Callback,
                creationData: creationData
            }),
            "",
            round
        );
    }

    function _voteOne(
        uint256 memberId,
        uint256 proposalId,
        uint256 votes,
        bytes memory proposalVoteData
    ) internal {
        uint256[] memory proposalIds = new uint256[](1);
        proposalIds[0] = proposalId;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = votes;
        bytes[] memory voteData = new bytes[](1);
        voteData[0] = proposalVoteData;
        uint256 round = phase.currentPhase();
        vm.prank(memberNFT.ownerOf(memberId));
        vote.vote(address(token), memberId, proposalIds, amounts, voteData, round);
    }

    function _submitActionProposalExpectRevert(
        uint256 memberId,
        string memory title,
        address proposalExecutor,
        bytes memory creationData,
        bytes4 expectedError
    ) internal {
        address proposer = memberNFT.ownerOf(memberId);
        uint256 round = phase.currentPhase();
        vm.prank(proposer);
        vm.expectRevert(expectedError);
        submit.submitNewProposal(
            address(token),
            memberId,
            ProposalBody({
                title: title,
                details: "details",
                executor: proposalExecutor,
                executorMode: ExecutorMode.Callback,
                creationData: creationData
            }),
            "",
            round
        );
    }

    function _voteOneExpectRevert(
        uint256 memberId,
        uint256 proposalId,
        uint256 votes,
        bytes memory proposalVoteData,
        bytes memory expectedError
    ) internal {
        uint256[] memory proposalIds = new uint256[](1);
        proposalIds[0] = proposalId;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = votes;
        bytes[] memory voteData = new bytes[](1);
        voteData[0] = proposalVoteData;
        uint256 round = phase.currentPhase();
        vm.prank(memberNFT.ownerOf(memberId));
        vm.expectRevert(expectedError);
        vote.vote(address(token), memberId, proposalIds, amounts, voteData, round);
    }

    function _proposalReward(
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    ) internal view returns (uint256 amount, bool minted) {
        ProposalRewardStatus status;
        (amount, status) =
            mint.proposalRewardSettlement(tokenAddress, round, proposalId);
        if (status == ProposalRewardStatus.Cancelled) return (0, false);
        return (amount, status == ProposalRewardStatus.Minted);
    }

    function _advancePhase() internal virtual {
        vm.roll(block.number + BLOCKS_PER_PHASE);
    }
}

contract ExecutorCoreIntegrationTest is ExecutorCoreIntegrationFixture {
    struct CancellationLedgerSnapshot {
        uint256 serviceReserved;
        uint256 sourceReserved;
        uint256 serviceCancelled;
        uint256 sourceCancelled;
    }

    struct RepeatCancellationSnapshot {
        uint256 reservedAvailable;
        uint256 totalReserved;
        uint256 totalCancelled;
    }

    function setUp() public {
        _setUpProtocol(5e16, 5e16);
    }

    function testLiveCoreCallbacksAndSingleMint() external {
        bytes memory creationData = hex"1234";
        uint256 proposalId =
            _submitActionProposal(1, "Callback action", address(executor), creationData);

        (address configuredExecutor, ExecutorMode mode) =
            submit.proposalExecutor(address(token), proposalId);
        require(configuredExecutor == address(executor), "executor stored");
        require(mode == ExecutorMode.Callback, "callback mode stored");
        require(executor.createdCalls() == 1, "created callback");
        require(executor.submittedCalls() == 1, "submitted callback");
        require(executor.lastCreationDataHash() == keccak256(creationData), "creation data forwarded");

        bytes memory businessVoteData = abi.encode(uint256(42));
        _voteOne(1, proposalId, 100, businessVoteData);
        require(executor.votedCalls() == 1, "vote callback");
        require(executor.lastVoteDataHash() == keccak256(businessVoteData), "vote data forwarded");

        uint256 round = phase.currentPhase();
        _advancePhase();
        require(vote.isRoundEnded(round), "vote round ended");

        (uint256 quoted, ProposalRewardStatus status) =
            mint.proposalRewardSettlement(address(token), round, proposalId);
        require(quoted > 0 && status == ProposalRewardStatus.Unsettled, "reserved before mint");

        uint256 amount = executor.mintActionBudget(address(token), round, proposalId);
        require(amount == quoted, "minted quoted amount");
        require(token.balanceOf(address(executor)) == amount, "executor is recipient");
        require(executor.mintCalls() == 1, "one live Mint call");
        require(
            executor.mintActionBudget(address(token), round, proposalId) == amount,
            "minted settlement is reused"
        );
        require(executor.mintCalls() == 1, "no double settlement");

        (uint256 recorded, ProposalRewardStatus mintedStatus) =
            mint.proposalRewardSettlement(address(token), round, proposalId);
        require(recorded == amount && mintedStatus == ProposalRewardStatus.Minted, "Mint ledger updated");
    }

    function testCallbackFailuresRollBackCoreAndVoteState() external {
        executor.setRevertCreated(true);
        _submitActionProposalExpectRevert(
            1,
            "Rejected creation",
            address(executor),
            "",
            MockProposalExecutor.CreatedCallbackReverted.selector
        );
        (uint256[] memory proposals, uint256 proposalCount) =
            submit.proposalIds(address(token), 0, 10, false);
        require(proposalCount == 0 && proposals.length == 0, "creation rolled back");

        executor.setRevertCreated(false);
        executor.setRevertSubmitted(true);
        _submitActionProposalExpectRevert(
            1,
            "Rejected submission",
            address(executor),
            "",
            MockProposalExecutor.SubmittedCallbackReverted.selector
        );
        (proposals, proposalCount) = submit.proposalIds(address(token), 0, 10, false);
        require(proposalCount == 0 && proposals.length == 0, "submission rolled back");

        executor.setRevertSubmitted(false);
        uint256 proposalId = _createActionProposal(1);
        uint256 round = phase.currentPhase();
        _voteOne(1, proposalId, 100, "");
        uint256 voteBefore =
            vote.voteAmountByProposalId(address(token), round, proposalId);
        uint256 callbacksBefore = executor.votedCalls();

        executor.setRevertVoted(true);
        _voteOneExpectRevert(
            2,
            proposalId,
            100,
            "",
            abi.encodeWithSelector(MockProposalExecutor.VotedCallbackReverted.selector)
        );
        require(
            vote.voteAmountByProposalId(address(token), round, proposalId) == voteBefore,
            "failed vote rolled back"
        );
        require(executor.votedCalls() == callbacksBefore, "failed callback counter rolled back");
    }

    function testOnlyConfiguredExecutorCanMintProposalReward() external {
        uint256 proposalId = _createActionProposal(1);
        uint256 round = phase.currentPhase();
        _voteOne(1, proposalId, 100, "");
        _advancePhase();

        vm.expectRevert(
            abi.encodeWithSelector(
                IMintErrors.NotProposalExecutor.selector,
                address(this),
                address(executor)
            )
        );
        mint.mintProposalReward(address(token), round, proposalId, address(this));
    }

    function testJoinRegistrationFailureRollsBackProposalAndManagerRegistration() external {
        GroupActionExecutor group = _newGroupActionExecutor();
        GroupActionCreationParams memory params = _groupActionParams(address(0));
        params.activationStakeAmount = 100;
        _submitActionProposalExpectRevert(
            1, "Group action", address(group), abi.encode(params), IGroupJoinErrors.ZeroJoinTokenAddress.selector
        );
        (, uint256 proposalCount) = submit.proposalIds(address(token), 0, 0, false);
        require(proposalCount == 0, "proposal rolled back");
        require(groupManager.actionExecutor(address(token), 1) == address(0), "manager registration rolled back");
        require(groupManager.requiredGroupActivationStakeAmount(address(token), 1) == 0, "stake rolled back");
        require(groupJoin.joinTokenAddress(address(token), 1) == address(0), "join registration rolled back");

        params.joinTokenAddress = address(token);
        uint256 actionId = _submitActionProposal(1, "Group action", address(group), abi.encode(params));
        require(actionId == 1, "first proposal ID reused");
        require(groupManager.actionExecutor(address(token), actionId) == address(group), "manager registered");
        require(groupManager.requiredGroupActivationStakeAmount(address(token), actionId) == 100, "stake registered");
        require(groupJoin.joinTokenAddress(address(token), actionId) == address(token), "join registered");
    }

    function testGroupActionJoinOpensAfterCreationPhaseThroughCore() external {
        GroupActionExecutor group = _newGroupActionExecutor();
        uint256 createdRound = phase.currentPhase();
        GroupActionCreationParams memory params = GroupActionCreationParams({
            joinTokenAddress: address(token),
            activationStakeAmount: 0,
            minJoinAmount: 1,
            maxJoinAmountRatio: 1e18,
            verifierStakeAmount: 0,
            verifierPunishmentRatio: 9e17,
            providerTraceDepth: 2,
            verificationKeys: new string[](0),
            verificationDescriptions: new string[](0)
        });
        uint256 sourceActionId =
            _submitActionProposal(1, "Group join timing", address(group), abi.encode(params));

        vm.startPrank(member1);
        token.approve(address(group), type(uint256).max);
        token.approve(address(groupJoin), type(uint256).max);
        token.approve(address(groupManager), type(uint256).max);
        groupManager.activateGroup(
            address(token),
            sourceActionId,
            1,
            "Alice group"
        );
        vm.expectRevert(
            abi.encodeWithSelector(
                IGroupJoinErrors.JoinNotOpen.selector,
                address(token),
                sourceActionId,
                createdRound,
                createdRound
            )
        );
        groupJoin.join(
            address(token),
            sourceActionId,
            1,
            1,
            100,
            0,
            new string[](0)
        );
        vm.stopPrank();

        _voteOne(2, sourceActionId, 100, "");
        _advancePhase();

        vm.prank(member1);
        groupJoin.join(
            address(token),
            sourceActionId,
            1,
            1,
            100,
            0,
            new string[](0)
        );
        JoinInfo memory info =
            groupJoin.joinInfo(address(token), createdRound, sourceActionId, 1);
        require(
            info.joinedRound == createdRound
                && info.groupId == 1
                && info.ownAmount == 100
                && info.providerAmount == 0,
            "join opens in the next phase"
        );
        require(group.isGroupMember(1, 1), "joined member is indexed");
    }

    function testGroupActionCandidateCanResumeVotingThroughCore() external {
        GroupActionExecutor group = _newGroupActionExecutor();
        uint256 round = phase.currentPhase();
        uint256 candidateStake = 40;
        uint256 actionId = _submitActionProposal(
            1,
            "Group action election",
            address(group),
            abi.encode(GroupActionCreationParams({
                joinTokenAddress: address(token),
                activationStakeAmount: 0,
                minJoinAmount: 1,
                maxJoinAmountRatio: 1e18,
                verifierStakeAmount: candidateStake,
                verifierPunishmentRatio: 9e17,
                providerTraceDepth: 0,
                verificationKeys: new string[](0),
                verificationDescriptions: new string[](0)
            }))
        );

        vm.startPrank(member1);
        token.approve(address(group), candidateStake);
        group.joinVerifierCandidate(address(token), actionId, 1, "Alice");
        vm.stopPrank();
        vm.startPrank(member2);
        token.approve(address(group), type(uint256).max);
        token.approve(address(groupJoin), type(uint256).max);
        group.joinVerifierCandidate(address(token), actionId, 2, "Bob");
        vm.stopPrank();
        _voteOne(1, actionId, 70, abi.encode(uint256(2)));
        _voteOne(1, actionId, 90, abi.encode(uint256(1)));

        vm.prank(member2);
        group.exitVerifierCandidate(address(token), actionId, 2);
        _voteOneExpectRevert(
            1, actionId, 21, abi.encode(uint256(2)), abi.encodeWithSelector(IGroupActionVerifyErrors.VerifierNotCandidate.selector, 2)
        );
        require(vote.voteAmountByProposalId(address(token), round, actionId) == 160, "Core rolls back the rejected vote");

        vm.startPrank(member2);
        group.withdrawVerifierStake(address(token), actionId, 2);
        group.resumeVerifierCandidate(address(token), actionId, 2);
        vm.stopPrank();
        _voteOne(1, actionId, 21, abi.encode(uint256(2)));

        (uint256 verifierId, uint256 voteAmount, VerifierElectionStatus election) =
            group.verifierElectionByRound(address(token), round, actionId);
        require(verifierId == 2 && voteAmount == 91 && election == VerifierElectionStatus.Voting, "the old and new votes agree on the lead");
        require(vote.voteAmountByProposalId(address(token), round, actionId) == 181, "Core records only accepted votes");
        require(group.verifierStake(address(token), actionId, 2) == candidateStake, "the resumed candidate has a fresh stake");
    }

    function _createGroupAndServiceProposals(GroupActionExecutor group, GroupServiceExecutor service)
        private
        returns (uint256 sourceActionId, uint256 serviceActionId)
    {
        sourceActionId = _submitActionProposal(
            1, "Source group action", address(group), abi.encode(_groupActionParams(address(token)))
        );
        serviceActionId = _submitActionProposal(
            2,
            "Service action",
            address(service),
            abi.encode(GroupServiceCreationParams(address(token), 0, 5e17, new uint256[](0)))
        );

        vm.prank(member2);
        group.joinVerifierCandidate(address(token), sourceActionId, 2, "verifier");
        _voteOne(1, sourceActionId, 100, abi.encode(uint256(2)));
        _voteOne(2, serviceActionId, 100, "");
    }

    function testServiceSettlementUsesFrozenRosterAfterFailedNotifications() external {
        GroupActionExecutor group = _newGroupActionExecutor();
        GroupServiceExecutor service = new GroupServiceExecutor(address(group));
        uint256 round = phase.currentPhase();
        (uint256 sourceActionId, uint256 serviceActionId) = _createGroupAndServiceProposals(group, service);
        vm.prank(member1);
        groupManager.activateGroup(address(token), sourceActionId, 1, "Alice group");
        _advancePhase();

        // The first group stays listed with its member, the second stays listed empty.
        vm.mockCallRevert(address(group), abi.encodePacked(IGroupManagerExecutor.onGroupDeactivated.selector), hex"01");
        vm.mockCallRevert(address(group), abi.encodePacked(IGroupExitCallback.onGroupActionExited.selector), hex"02");
        vm.startPrank(member1);
        token.approve(address(groupJoin), 100);
        groupJoin.join(address(token), sourceActionId, 1, 1, 100, 0, new string[](0));
        groupManager.deactivateGroup(address(token), sourceActionId, 1);
        vm.stopPrank();
        vm.startPrank(member2);
        groupManager.activateGroup(address(token), sourceActionId, 2, "Bob group");
        token.approve(address(groupJoin), 100);
        groupJoin.join(address(token), sourceActionId, 2, 2, 100, 0, new string[](0));
        groupJoin.exit(address(token), sourceActionId, 2);
        vm.stopPrank();
        vm.clearMockedCalls();

        _advancePhase();
        _submitScore(group, address(token), sourceActionId, 2, 1, 100, round);
        require(group.generatedActionReward(address(token), round, sourceActionId) == 0, "empty group still pending");
        vm.prank(member2);
        group.submitOriginScores(address(token), sourceActionId, 2, 2, 0, new uint256[](0), round);
        _advancePhase();

        uint256 sourceReward = _unsettledShare(address(token), round, sourceActionId);
        require(group.generatedActionRewardByGroupId(address(token), round, sourceActionId, 1) == sourceReward);
        require(group.generatedActionRewardByGroupId(address(token), round, sourceActionId, 2) == 0);
        uint256 half = _unsettledShare(address(token), round, serviceActionId) / 2;
        (uint256 emptyBudget,) = service.groupOwnerRewardBudget(address(token), round, serviceActionId, 2);
        require(emptyBudget == 0 && half > 0, "empty group receives no budget");
        vm.prank(member1);
        require(service.mintGroupOwnerReward(address(token), round, serviceActionId, 1) == half, "sole contributing group");
        vm.prank(member2);
        require(service.mintVerifierReward(address(token), round, serviceActionId, 2) == half, "verifier share");
    }

    function testGroupActionVerificationDefersMintUntilFirstClaim() external {
        GroupActionExecutor group = _newGroupActionExecutor();
        GroupServiceExecutor service = new GroupServiceExecutor(address(group));
        uint256 round = phase.currentPhase();
        (uint256 sourceActionId, uint256 serviceActionId) = _createGroupAndServiceProposals(group, service);
        _advancePhase();
        _activateAndJoin(group, address(token), sourceActionId);
        _advancePhase();
        _submitScore(group, address(token), sourceActionId, 2, 1, 100, round);
        _advancePhase();
        (uint256 sourceReward, ProposalRewardStatus sourceStatus) =
            mint.proposalRewardSettlement(address(token), round, sourceActionId);
        require(sourceReward > 0, "verified reward is positive");
        require(sourceStatus == ProposalRewardStatus.Unsettled, "verification does not mint");
        require(
            group.generatedActionReward(address(token), round, sourceActionId) == sourceReward,
            "generated amount recorded"
        );

        (uint256 servicePending, uint256 servicePaid, MemberRewardStatus serviceState) =
            service.memberReward(address(token), round, serviceActionId, 1);
        require(
            servicePending > 0 && servicePaid == 0 && serviceState == MemberRewardStatus.Pending,
            "GroupService sees verified source before Mint settlement"
        );
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.ProposalRewardStillClaimable.selector,
                address(token),
                round,
                sourceActionId
            )
        );
        vm.prank(address(0xBEEF));
        group.cancelProposalReward(address(token), round, sourceActionId);
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.ProposalRewardStillClaimable.selector,
                address(token),
                round,
                serviceActionId
            )
        );
        vm.prank(address(0xBEEF));
        service.cancelProposalReward(address(token), round, serviceActionId);

        vm.prank(member1);
        require(
            service.mintMemberReward(address(token), round, serviceActionId, 1) > 0,
            "service claim creates its own Mint settlement"
        );
        (, sourceStatus) =
            mint.proposalRewardSettlement(address(token), round, sourceActionId);
        require(sourceStatus == ProposalRewardStatus.Unsettled, "service claim leaves source lazy");

        _advancePhase();
        uint256 balanceBefore = token.balanceOf(member1);
        vm.prank(member1);
        uint256 sourcePaid =
            group.mintMemberReward(address(token), round, sourceActionId, 1);
        require(sourcePaid > 0 && token.balanceOf(member1) - balanceBefore == sourcePaid, "source claimed");
        (, sourceStatus) =
            mint.proposalRewardSettlement(address(token), round, sourceActionId);
        require(sourceStatus == ProposalRewardStatus.Minted, "first source claim mints");
    }

    function testGroupActionCancellationWaitsForItsMintWindow() external {
        GroupActionExecutor group = _newGroupActionExecutor();
        uint256 round = phase.currentPhase();
        uint256 actionId = _submitActionProposal(
            1,
            "Cancellable group action",
            address(group),
            abi.encode(_groupActionParams(address(token)))
        );
        _voteOne(1, actionId, 100, "");

        _advancePhase();
        _advancePhase();
        uint256 expectedShare = _unsettledShare(address(token), round, actionId);
        vm.expectRevert(
            abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, 1, 0)
        );
        group.cancelProposalReward(address(token), round, actionId);

        _advancePhase();
        vm.prank(address(0xBEEF));
        group.cancelProposalReward(address(token), round, actionId);
        _requireCancelledShare(address(token), round, actionId, expectedShare);
        require(mint.totalRewardCancelled(address(token)) == expectedShare, "Core released the group share");

        RepeatCancellationSnapshot memory snapshot =
            _captureRepeatCancellationSnapshot(address(token));
        vm.prank(address(0xCAFE));
        group.cancelProposalReward(address(token), round, actionId);
        _requireCancelledShare(address(token), round, actionId, expectedShare);
        _assertRepeatCancellationUnchanged(address(token), snapshot);
    }

    function testGroupServiceCancellationWaitsForSourceVerificationWindow() external {
        GroupActionExecutor group = _newGroupActionExecutor();
        GroupServiceExecutor service = new GroupServiceExecutor(address(group));
        uint256 round = phase.currentPhase();
        uint256 sourceActionId = _submitActionProposal(
            1,
            "Empty source action",
            address(group),
            abi.encode(_groupActionParams(address(token)))
        );
        uint256 serviceActionId = _submitActionProposal(
            2,
            "Cancellable service action",
            address(service),
            abi.encode(GroupServiceCreationParams(address(token), 0, 5e17, new uint256[](0)))
        );
        _voteOne(1, sourceActionId, 100, "");
        _voteOne(2, serviceActionId, 100, "");

        _advancePhase();
        _advancePhase();
        uint256 serviceShare = _unsettledShare(address(token), round, serviceActionId);
        vm.expectRevert(
            abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, 1, 0)
        );
        service.cancelProposalReward(address(token), round, serviceActionId);

        _advancePhase();
        require(
            IGroupActionExecutor(address(group)).totalGeneratedActionReward(address(token), round) == 0,
            "source verification window closed without a generated reward"
        );
        vm.prank(address(0xBEEF));
        service.cancelProposalReward(address(token), round, serviceActionId);
        _requireCancelledShare(address(token), round, serviceActionId, serviceShare);
        _requireProposalStatus(
            address(token), round, sourceActionId, ProposalRewardStatus.Unsettled
        );

        RepeatCancellationSnapshot memory snapshot =
            _captureRepeatCancellationSnapshot(address(token));
        vm.prank(address(0xCAFE));
        service.cancelProposalReward(address(token), round, serviceActionId);
        _requireCancelledShare(address(token), round, serviceActionId, serviceShare);
        _assertRepeatCancellationUnchanged(address(token), snapshot);
    }

    function testGroupServiceCancellationKeepsServiceShareWhenOnlySourceCommunityHasReward() external {
        GroupActionExecutor group = _newGroupActionExecutor();
        GroupServiceExecutor service = new GroupServiceExecutor(address(group));
        address sourceToken = address(token);
        address serviceToken = _launchCommunityForStaking();
        uint256 round = phase.currentPhase();

        uint256 sourceActionId = _submitActionProposalOn(
            sourceToken,
            1,
            "Source reward",
            address(group),
            abi.encode(_groupActionParams(sourceToken))
        );
        uint256 serviceActionId = _submitActionProposalOn(
            serviceToken,
            2,
            "Cross community service",
            address(service),
            abi.encode(GroupServiceCreationParams(sourceToken, 0, 5e17, new uint256[](0)))
        );

        vm.prank(member2);
        group.joinVerifierCandidate(sourceToken, sourceActionId, 2, "source verifier");
        _voteOneOn(sourceToken, 1, sourceActionId, 100, abi.encode(uint256(2)));
        _voteOneOn(serviceToken, 2, serviceActionId, 100, "");

        _advancePhase();
        _activateAndJoin(group, sourceToken, sourceActionId);
        _advancePhase();
        _submitScore(group, sourceToken, sourceActionId, 2, 1, 100, round);
        _advancePhase();

        require(
            group.totalGeneratedActionReward(sourceToken, round) > 0,
            "source community registered a positive reward"
        );
        require(
            group.totalGeneratedActionReward(serviceToken, round) == 0,
            "service proposal community has no generated reward"
        );
        uint256 serviceShare = _unsettledShare(serviceToken, round, serviceActionId);

        vm.prank(address(0xBEEF));
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.ProposalRewardStillClaimable.selector,
                serviceToken,
                round,
                serviceActionId
            )
        );
        service.cancelProposalReward(serviceToken, round, serviceActionId);

        _requireUnsettledShare(serviceToken, round, serviceActionId, serviceShare);
        require(mint.totalRewardCancelled(serviceToken) == 0, "rejected cancellation releases nothing");
        _requirePendingMemberReward(
            service, serviceToken, round, serviceActionId, 1
        );
        vm.prank(member1);
        require(
            service.mintMemberReward(serviceToken, round, serviceActionId, 1) > 0,
            "service reward remains settleable"
        );
        _requireProposalStatus(
            serviceToken, round, serviceActionId, ProposalRewardStatus.Minted
        );
    }

    function testGroupServiceCancellationReleasesOnlyProposalShareWhenOnlyProposalCommunityHasReward()
        external
    {
        GroupActionExecutor group = _newGroupActionExecutor();
        GroupServiceExecutor service = new GroupServiceExecutor(address(group));
        address sourceToken = address(token);
        address serviceToken = _launchCommunityForStaking();
        uint256 round = phase.currentPhase();

        uint256 localActionId = _submitActionProposalOn(
            serviceToken,
            1,
            "Successful proposal-community action",
            address(group),
            abi.encode(_groupActionParams(serviceToken))
        );
        uint256 serviceActionId = _submitActionProposalOn(
            serviceToken,
            2,
            "Cross community service",
            address(service),
            abi.encode(GroupServiceCreationParams(sourceToken, 0, 5e17, new uint256[](0)))
        );
        uint256 sourceActionId = _submitActionProposalOn(
            sourceToken,
            1,
            "Unverified source action",
            address(group),
            abi.encode(_groupActionParams(sourceToken))
        );

        vm.prank(member2);
        group.joinVerifierCandidate(serviceToken, localActionId, 2, "local verifier");
        _voteOneOn(serviceToken, 1, localActionId, 100, abi.encode(uint256(2)));
        _voteOneOn(serviceToken, 2, serviceActionId, 100, "");
        _voteOneOn(sourceToken, 1, sourceActionId, 100, "");

        _advancePhase();
        _activateAndJoin(group, serviceToken, localActionId);
        _advancePhase();
        _submitScore(group, serviceToken, localActionId, 2, 1, 100, round);
        _advancePhase();

        require(
            group.totalGeneratedActionReward(serviceToken, round) > 0,
            "proposal community registered a positive reward"
        );
        require(
            group.totalGeneratedActionReward(sourceToken, round) == 0,
            "source community has no generated reward"
        );
        uint256 serviceShare =
            _unsettledShare(serviceToken, round, serviceActionId);
        uint256 localShare =
            _unsettledShare(serviceToken, round, localActionId);
        CancellationLedgerSnapshot memory ledgerBefore =
            _captureCancellationLedger(serviceToken, sourceToken);

        vm.prank(address(0xBEEF));
        service.cancelProposalReward(serviceToken, round, serviceActionId);

        _requireCancelledShare(serviceToken, round, serviceActionId, serviceShare);
        _assertOnlyServiceCommunityCancelled(
            serviceToken, sourceToken, serviceShare, ledgerBefore
        );
        _requireUnsettledShare(serviceToken, round, localActionId, localShare);

        vm.prank(member1);
        require(
            group.mintMemberReward(serviceToken, round, localActionId, 1) > 0,
            "positive proposal-community action still settles"
        );
    }

    function testNoVoteLeavesProposalWithoutReward() external {
        GroupActionExecutor group = _newGroupActionExecutor();
        GroupActionCreationParams memory params = GroupActionCreationParams({
            joinTokenAddress: address(token),
            activationStakeAmount: 0,
            minJoinAmount: 1,
            maxJoinAmountRatio: 1e18,
            verifierStakeAmount: 0,
            verifierPunishmentRatio: 9e17,
            providerTraceDepth: 2,
            verificationKeys: new string[](0),
            verificationDescriptions: new string[](0)
        });
        uint256 proposalId =
            _submitActionProposal(1, "Unvoted group action", address(group), abi.encode(params));
        uint256 round = phase.currentPhase();

        (uint256 amount, ProposalRewardStatus status) =
            mint.proposalRewardSettlement(address(token), round, proposalId);
        require(amount == 0 && status == ProposalRewardStatus.Unsettled, "no-vote settlement is zero");
        require(
            IGroupActionExecutor(address(group)).generatedActionReward(
                address(token), round, proposalId
            ) == 0,
            "no generated reward"
        );
    }

    function testServiceVoteIndexTracksThresholdCancellationAndNextRound() external {
        GroupServiceExecutor service = new GroupServiceExecutor(address(_newGroupActionExecutor()));
        vm.prank(address(mint));
        launch.addLaunchCount(address(token), 1, 1);
        vm.prank(member1);
        address actionToken = launch.launchToken("ACTN", address(token), 1, member1, DistributorMode.NoCallback, "");
        bytes memory serviceData = abi.encode(GroupServiceCreationParams(actionToken, 0, 5e17, new uint256[](0)));
        uint256 firstId = _submitActionProposal(1, "Service A", address(service), serviceData);
        uint256 secondId = _submitActionProposal(2, "Service B", address(service), serviceData);
        uint256 round = phase.currentPhase();

        _voteOne(1, firstId, 1, "");
        _voteOne(2, secondId, 19, "");
        (uint256 firstQuote,) = _proposalReward(address(token), round, firstId);
        (uint256 secondQuote,) = _proposalReward(address(token), round, secondId);
        (ServiceActionInfo[] memory infos, uint256 count) =
            service.votedServiceActionInfosByActionTokenAddress(actionToken, round, 0, 10, false);
        require(count == 2 && infos.length == 2 && firstQuote > 0, "1/20 lists both proposals");
        require(infos[0].serviceTokenAddress == address(token), "budget belongs to the proposing community");
        require(infos[0].serviceActionId == firstId && infos[0].rewardAmount == firstQuote, "first quote");
        require(infos[1].serviceActionId == secondId && infos[1].rewardAmount == secondQuote, "second quote");

        _voteOne(1, secondId, 1, "");
        (firstQuote,) = _proposalReward(address(token), round, firstId);
        (secondQuote,) = _proposalReward(address(token), round, secondId);
        (infos, count) = service.votedServiceActionInfosByActionTokenAddress(actionToken, round, 0, 10, false);
        require(count == 2 && infos.length == 2, "another voter keeps the same index entry");
        require(firstQuote == 0 && infos[0].rewardAmount == 0, "1/21 keeps a zero-quote entry");
        require(infos[1].rewardAmount == secondQuote, "second quote tracks the live split");

        _advancePhase();
        mint.cancelProposalReward(address(token), round, firstId);
        (uint256 released, ProposalRewardStatus status) = mint.proposalRewardSettlement(address(token), round, firstId);
        (infos, count) = service.votedServiceActionInfosByActionTokenAddress(actionToken, round, 0, 10, false);
        require(status == ProposalRewardStatus.Cancelled && released > 0, "Core reports the released reservation");
        require(count == 2 && infos[0].rewardAmount == 0, "cancellation keeps a zero amount");

        uint256 nextRound = phase.currentPhase();
        vm.prank(member1);
        submit.submit(address(token), 1, firstId, "", nextRound);
        (infos, count) = service.votedServiceActionInfosByActionTokenAddress(actionToken, nextRound, 0, 10, false);
        require(count == 0, "re-submission alone is not indexed");
        _voteOne(1, firstId, 1, "");
        (firstQuote,) = _proposalReward(address(token), nextRound, firstId);
        (infos, count) = service.votedServiceActionInfosByActionTokenAddress(actionToken, nextRound, 0, 10, false);
        require(
            count == 1 && infos[0].serviceActionId == firstId && firstQuote > 0
                && infos[0].rewardAmount == firstQuote,
            "next-round vote indexed separately"
        );
        (infos, count) = service.votedServiceActionInfosByActionTokenAddress(actionToken, round, 0, 10, false);
        require(count == 2 && infos[0].rewardAmount == 0 && infos[1].rewardAmount == secondQuote, "past round");
    }

    function _launchCommunityForStaking() private returns (address communityToken) {
        vm.prank(address(mint));
        launch.addLaunchCount(address(token), 1, 1);
        vm.prank(member1);
        communityToken = launch.launchToken(
            "SERV", address(token), 1, member1, DistributorMode.NoCallback, ""
        );

        LOVE20Token community = LOVE20Token(communityToken);
        vm.startPrank(member1);
        community.transfer(member2, 1000);
        community.approve(address(stake), type(uint256).max);
        stake.stakeLiquidity(
            communityToken, 500, 500, PROMISED_WAITING_PHASES, 1, type(uint256).max
        );
        vm.stopPrank();

        vm.startPrank(member2);
        community.approve(address(stake), type(uint256).max);
        stake.stakeLiquidity(
            communityToken, 500, 500, PROMISED_WAITING_PHASES, 2, type(uint256).max
        );
        vm.stopPrank();
    }

    function _groupActionParams(address joinTokenAddress)
        private
        pure
        returns (GroupActionCreationParams memory)
    {
        return GroupActionCreationParams({
            joinTokenAddress: joinTokenAddress,
            activationStakeAmount: 0,
            minJoinAmount: 1,
            maxJoinAmountRatio: 1e18,
            verifierStakeAmount: 0,
            verifierPunishmentRatio: 9e17,
            providerTraceDepth: 2,
            verificationKeys: new string[](0),
            verificationDescriptions: new string[](0)
        });
    }

    function _submitActionProposalOn(
        address communityToken,
        uint256 memberId,
        string memory title,
        address proposalExecutor,
        bytes memory creationData
    ) private returns (uint256 proposalId) {
        address proposer = memberNFT.ownerOf(memberId);
        uint256 round = phase.currentPhase();
        vm.prank(proposer);
        proposalId = submit.submitNewProposal(
            communityToken,
            memberId,
            ProposalBody({
                title: title,
                details: "details",
                executor: proposalExecutor,
                executorMode: ExecutorMode.Callback,
                creationData: creationData
            }),
            "",
            round
        );
    }

    function _voteOneOn(
        address communityToken,
        uint256 memberId,
        uint256 proposalId,
        uint256 votes,
        bytes memory proposalVoteData
    ) private {
        uint256[] memory proposalIds = new uint256[](1);
        proposalIds[0] = proposalId;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = votes;
        bytes[] memory voteData = new bytes[](1);
        voteData[0] = proposalVoteData;
        uint256 round = phase.currentPhase();
        vm.prank(memberNFT.ownerOf(memberId));
        vote.vote(communityToken, memberId, proposalIds, amounts, voteData, round);
    }

    function _activateAndJoin(
        GroupActionExecutor group,
        address communityToken,
        uint256 actionId
    ) private {
        LOVE20Token community = LOVE20Token(communityToken);
        vm.startPrank(member1);
        community.approve(address(group), type(uint256).max);
        community.approve(address(groupJoin), type(uint256).max);
        community.approve(address(groupManager), type(uint256).max);
        groupManager.activateGroup(communityToken, actionId, 1, "Alice group");
        groupJoin.join(communityToken, actionId, 1, 1, 100, 0, new string[](0));
        vm.stopPrank();
    }

    function _submitScore(
        GroupActionExecutor group,
        address communityToken,
        uint256 actionId,
        uint256 verifierId,
        uint256 groupId,
        uint256 score,
        uint256 round
    ) private {
        uint256[] memory scores = new uint256[](1);
        scores[0] = score;
        vm.prank(member2);
        group.submitOriginScores(communityToken, actionId, verifierId, groupId, 0, scores, round);
    }

    function _unsettledShare(
        address communityToken,
        uint256 round,
        uint256 actionId
    ) private view returns (uint256 share) {
        ProposalRewardStatus status;
        (share, status) = mint.proposalRewardSettlement(communityToken, round, actionId);
        require(
            share > 0 && status == ProposalRewardStatus.Unsettled,
            "proposal reward starts reserved"
        );
    }

    function _requireUnsettledShare(
        address communityToken,
        uint256 round,
        uint256 actionId,
        uint256 expectedShare
    ) private view {
        (uint256 share, ProposalRewardStatus status) =
            mint.proposalRewardSettlement(communityToken, round, actionId);
        require(
            share == expectedShare && status == ProposalRewardStatus.Unsettled,
            "proposal reward stays claimable"
        );
    }

    function _requireCancelledShare(
        address communityToken,
        uint256 round,
        uint256 actionId,
        uint256 expectedShare
    ) private view {
        (uint256 share, ProposalRewardStatus status) =
            mint.proposalRewardSettlement(communityToken, round, actionId);
        require(
            share == expectedShare && status == ProposalRewardStatus.Cancelled,
            "proposal reward was cancelled"
        );
    }

    function _captureCancellationLedger(address serviceToken, address sourceToken)
        private
        view
        returns (CancellationLedgerSnapshot memory ledger)
    {
        ledger.serviceReserved = mint.reservedAvailable(serviceToken);
        ledger.sourceReserved = mint.reservedAvailable(sourceToken);
        ledger.serviceCancelled = mint.totalRewardCancelled(serviceToken);
        ledger.sourceCancelled = mint.totalRewardCancelled(sourceToken);
    }

    function _assertOnlyServiceCommunityCancelled(
        address serviceToken,
        address sourceToken,
        uint256 serviceShare,
        CancellationLedgerSnapshot memory ledgerBefore
    ) private view {
        require(
            mint.totalRewardCancelled(serviceToken) == ledgerBefore.serviceCancelled + serviceShare,
            "only the proposal community released the service share"
        );
        require(
            mint.totalRewardCancelled(sourceToken) == ledgerBefore.sourceCancelled,
            "source community ledger untouched"
        );
        require(
            mint.reservedAvailable(serviceToken) == ledgerBefore.serviceReserved - serviceShare,
            "proposal community releases exactly the service share"
        );
        require(
            mint.reservedAvailable(sourceToken) == ledgerBefore.sourceReserved,
            "source community reservation unchanged"
        );
    }

    function _requireProposalStatus(
        address communityToken,
        uint256 round,
        uint256 actionId,
        ProposalRewardStatus expectedStatus
    ) private view {
        (, ProposalRewardStatus status) =
            mint.proposalRewardSettlement(communityToken, round, actionId);
        require(status == expectedStatus, "unexpected proposal reward status");
    }

    function _requirePendingMemberReward(
        GroupServiceExecutor service,
        address communityToken,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) private view {
        (uint256 pending,, MemberRewardStatus status) =
            service.memberReward(communityToken, round, actionId, memberId);
        require(
            pending > 0 && status == MemberRewardStatus.Pending,
            "member keeps a live service reward"
        );
    }

    function _captureRepeatCancellationSnapshot(address communityToken)
        private
        view
        returns (RepeatCancellationSnapshot memory snapshot)
    {
        snapshot.reservedAvailable = mint.reservedAvailable(communityToken);
        snapshot.totalReserved = mint.totalRewardReserved(communityToken);
        snapshot.totalCancelled = mint.totalRewardCancelled(communityToken);
    }

    function _assertRepeatCancellationUnchanged(
        address communityToken,
        RepeatCancellationSnapshot memory snapshot
    ) private view {
        require(
            mint.reservedAvailable(communityToken) == snapshot.reservedAvailable,
            "reserved stays unchanged"
        );
        require(
            mint.totalRewardReserved(communityToken) == snapshot.totalReserved,
            "total reserved stays unchanged"
        );
        require(
            mint.totalRewardCancelled(communityToken) == snapshot.totalCancelled,
            "cumulative cancelled stays unchanged"
        );
    }
}
