// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {LpExecutor} from "../../src/LpExecutor.sol";
import {IActionExecutorErrors} from "../../src/interfaces/IActionExecutor.sol";
import {MemberRewardStatus} from "../../src/interfaces/IMemberRewardExecutor.sol";
import {ILpExecutorErrors, LpCreationParams} from "../../src/interfaces/ILpExecutor.sol";
import {MockERC20} from "../mocks/LpExecutorMocks.sol";
import {MockUniswapV2Factory, MockUniswapV2Pair, MockUniswapV2Router} from "../mocks/UniswapV2Mocks.sol";
import {Phase} from "@core/Phase.sol";
import {MemberNFT} from "@core/MemberNFT.sol";
import {Mint} from "@core/Mint.sol";
import {ProposalRewardStatus} from "@core/interfaces/IMint.sol";
import {Vote} from "@core/Vote.sol";
import {Submit} from "@core/Submit.sol";
import {Stake} from "@core/Stake.sol";
import {DexConfig} from "@core/interfaces/IStake.sol";
import {Launch} from "@core/Launch.sol";
import {LOVE20Token} from "@core/LOVE20Token.sol";
import {LaunchInitParams} from "@core/interfaces/ILaunch.sol";
import {ExecutorMode, ProposalBody} from "@core/interfaces/ISubmit.sol";

interface LpExecutorIntegrationVm {
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
    function expectRevert(bytes calldata data) external;
    function roll(uint256 blockNumber) external;
    function getNonce(address account) external view returns (uint64);
    function computeCreateAddress(address deployer, uint256 nonce) external view returns (address);
}

contract LpExecutorRealIntegrationTest {
    LpExecutorIntegrationVm internal constant vm =
        LpExecutorIntegrationVm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 internal constant PHASE_ORIGIN = 100;
    uint256 internal constant BLOCKS_PER_PHASE = 1000;
    uint256 internal constant ROLL_PAST_ROUND0 = 200;
    uint256 internal constant STAKE_AMOUNT = 5000;
    uint256 internal constant BOOST_AMOUNT = 100;
    uint256 internal constant MEMBER1_VOTES = 100;
    uint256 internal constant PROMISED_WAITING_PHASES = 1;
    uint256 internal constant TOKEN_TRANSFER_AMOUNT = 10000;
    uint256 internal constant LP_JOIN_AMOUNT = 1000;
    uint256 internal constant GOV_RATIO_MULTIPLIER = 1e18;
    uint256 internal constant PRECISION = 1e18;

    Phase internal phase;
    MemberNFT internal memberNFT;
    Mint internal mint;
    Vote internal vote;
    Submit internal submit;
    Stake internal stake;
    Launch internal launch;
    LpExecutor internal lpExecutor;
    MockUniswapV2Factory internal factory;
    MockUniswapV2Router internal router;
    MockERC20 internal otherToken;
    MockUniswapV2Pair internal lpPair;
    LOVE20Token internal rootToken;
    LOVE20Token internal token;

    address internal owner = address(this);
    address internal distributor = address(0x9001);
    address internal member1 = address(0x1001);
    address internal member2 = address(0x1002);

    function setUp() public {
        phase = new Phase(PHASE_ORIGIN, BLOCKS_PER_PHASE, 3600, 10, 50);
        factory = new MockUniswapV2Factory();
        router = new MockUniswapV2Router();
        rootToken = new LOVE20Token("RootCommunity", "ROOT", 1000000, 100000000, owner, owner, address(this));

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
                launchAmount: 50000,
                maxSupply: 1000000,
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
                swapFeeForLpRatio: 3000000000000000,
                swapFeeForProtocolRatio: 0
            }),
            1,
            100,
            3e15, // fee settlement ratio from the integration profile (0.3%)
            2,
            5
        );
        submit = new Submit(address(phase), address(stake), address(memberNFT), 5e16);
        vote = new Vote(address(phase), address(stake), address(submit), address(memberNFT), predictedMint);
        mint = new Mint(address(phase), address(vote), address(submit), address(launch), address(memberNFT), 5e16, 1e17, 1e17);

        lpExecutor = new LpExecutor(address(mint));

        otherToken = new MockERC20();
        lpPair = MockUniswapV2Pair(factory.createPair(address(token), address(otherToken)));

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
        stake.stakeLiquidity(address(token), STAKE_AMOUNT, STAKE_AMOUNT, PROMISED_WAITING_PHASES, 1, type(uint256).max);
        stake.stakeBoost(address(token), BOOST_AMOUNT, PROMISED_WAITING_PHASES, 1, type(uint256).max);
        vm.stopPrank();

        vm.startPrank(member2);
        memberNFT.mint("Bob");
        token.approve(address(stake), type(uint256).max);
        rootToken.approve(address(stake), type(uint256).max);
        stake.stakeLiquidity(address(token), STAKE_AMOUNT, STAKE_AMOUNT, PROMISED_WAITING_PHASES, 2, type(uint256).max);
        stake.stakeBoost(address(token), BOOST_AMOUNT, PROMISED_WAITING_PHASES, 2, type(uint256).max);
        vm.stopPrank();
    }

    function _lpTargetData(address pair) internal pure returns (bytes memory) {
        return abi.encode(LpCreationParams(pair, GOV_RATIO_MULTIPLIER));
    }

    function _createLpProposal(address proposer, uint256 memberId) internal returns (uint256 proposalId) {
        uint256 round = phase.currentPhase();
        vm.prank(proposer);
        proposalId = submit.submitNewProposal(
            address(token),
            memberId,
            ProposalBody({
                title: "LP action",
                details: "details",
                executor: address(lpExecutor),
                executorMode: ExecutorMode.Callback,
                creationData: _lpTargetData(address(lpPair))
            }),
            "",
            round
        );
    }

    function _voteOne(address voter, uint256 memberId, uint256 proposalId, uint256 votes) internal {
        uint256[] memory proposalIds = new uint256[](1);
        proposalIds[0] = proposalId;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = votes;
        uint256 round = phase.currentPhase();
        vm.prank(voter);
        vote.vote(address(token), memberId, proposalIds, amounts, new bytes[](0), round);
    }

    function _advanceToPhaseStart(uint256 targetPhase) internal {
        (uint256 startBlock,) = phase.phaseInfo(targetPhase);
        vm.roll(startBlock);
        require(phase.currentPhase() == targetPhase, "phase advanced as expected");
    }

    function _fundMemberLp(address member, uint256 amount) internal {
        lpPair.mintTo(member, amount);
        vm.prank(member);
        lpPair.approve(address(lpExecutor), type(uint256).max);
    }

    function testRealIntegration_LpLifecycle() external {
        uint256 round = phase.currentPhase();
        uint256 proposalId = _createLpProposal(member1, 1);
        require(
            lpExecutor.joinTokenAddress(address(token), proposalId) == address(lpPair),
            "join token configured"
        );
        require(
            lpExecutor.govRatioMultiplier(address(token), proposalId) == GOV_RATIO_MULTIPLIER,
            "multiplier configured"
        );

        _voteOne(member1, 1, proposalId, MEMBER1_VOTES);

        _advanceToPhaseStart(round + 1);
        require(lpExecutor.currentJoinRound() == round, "join round is the creation round");

        _fundMemberLp(member1, LP_JOIN_AMOUNT);
        vm.prank(member1);
        lpExecutor.join(address(token), proposalId, 1, LP_JOIN_AMOUNT);
        _assertJoinLedger(round, proposalId);

        vm.prank(member1);
        stake.increasePromisedWaitingPhases(address(token), 1, PROMISED_WAITING_PHASES * 3);

        _advanceToPhaseStart(round + 2);
        (uint256 cappedMint, uint256 cappedBurn, MemberRewardStatus status) =
            lpExecutor.rewardDetail(address(token), round, proposalId, 1);
        require(status == MemberRewardStatus.Pending && cappedBurn != 0, "reward has pending overflow");
        vm.prank(member2);
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.ProposalRewardStillClaimable.selector,
                address(token),
                round,
                proposalId
            )
        );
        lpExecutor.cancelProposalReward(address(token), round, proposalId);
        require(
            stake.govPower(address(token), round, 1) < stake.govPower(address(token), round + 1, 1),
            "join-phase governance raises the snapshot"
        );
        uint256 snapshotMemberGovPower = stake.govPower(address(token), round + 1, 1);
        uint256 snapshotTotalGovPower = stake.totalGovPower(address(token), round + 1);
        uint256 snapshotGovRatio = snapshotMemberGovPower * PRECISION / snapshotTotalGovPower;
        vm.prank(member2);
        stake.increasePromisedWaitingPhases(address(token), 2, PROMISED_WAITING_PHASES * 3);
        uint256 currentPhase = phase.currentPhase();
        uint256 liveGovRatio = stake.govPower(address(token), currentPhase, 1) * PRECISION
            / stake.totalGovPower(address(token), currentPhase);
        require(liveGovRatio < snapshotGovRatio, "live governance ratio falls after the snapshot");
        require(
            stake.govPower(address(token), round + 1, 1) == snapshotMemberGovPower
                && stake.totalGovPower(address(token), round + 1) == snapshotTotalGovPower,
            "historical snapshot stays unchanged"
        );
        (uint256 afterMint, uint256 afterBurn,) = lpExecutor.rewardDetail(address(token), round, proposalId, 1);
        require(afterMint == cappedMint && afterBurn == cappedBurn, "later governance changes do not rewrite the snapshot");
        _assertSettlement(round, proposalId);
        _expectRewardAlreadyMinted(round, proposalId);
    }

    function _assertJoinLedger(
        uint256 round,
        uint256 proposalId
    ) internal view {
        require(
            lpExecutor.joinedAmountByMemberId(address(token), round, proposalId, 1) == LP_JOIN_AMOUNT,
            "member joined"
        );
        require(lpExecutor.joinedAmountByActionId(address(token), round, proposalId) == LP_JOIN_AMOUNT, "join ledger");
        (uint256 deduction,,) = lpExecutor.deduction(address(token), round, proposalId, 1);
        require(deduction == 0, "joined at the phase start");
        require(lpPair.balanceOf(address(lpExecutor)) == LP_JOIN_AMOUNT, "lp escrowed");
    }

    function _assertSettlement(
        uint256 round,
        uint256 proposalId
    ) internal {
        require(lpExecutor.currentMintRound() == round, "mint round reached");
        (uint256 expectedReward,) = mint.proposalRewardSettlement(address(token), round, proposalId);
        require(expectedReward > 0, "reward available");
        (uint256 expectedMint, uint256 expectedBurn) = _expectedSplit(round, expectedReward);

        uint256 memberBefore = token.balanceOf(member1);
        vm.prank(member1);
        uint256 mintAmount = lpExecutor.mintMemberReward(address(token), round, proposalId, 1);
        require(mintAmount == expectedMint, "payment follows the cap");
        require(token.balanceOf(member1) - memberBefore == expectedMint, "member received the mint");
        require(token.balanceOf(address(lpExecutor)) == 0, "executor keeps no reward");
        require(mint.totalRewardMinted(address(token)) == expectedReward, "mint ledger matches the action reward");

        {
            (uint256 recordedMint, uint256 recordedBurn, MemberRewardStatus status) =
                lpExecutor.rewardDetail(address(token), round, proposalId, 1);
            require(status == MemberRewardStatus.Settled, "settlement complete");
            require(recordedMint == mintAmount && recordedBurn == expectedBurn, "settlement recorded");
        }
        (uint256 ratio, bool ratioMinted) = lpExecutor.govRatio(address(token), round, proposalId, 1);
        require(
            ratioMinted
                && ratio
                    == stake.govPower(address(token), round + 1, 1) * PRECISION
                        / stake.totalGovPower(address(token), round + 1),
            "join-end gov ratio recorded"
        );
        require(lpPair.balanceOf(address(lpExecutor)) == LP_JOIN_AMOUNT, "principal untouched");
    }

    function _expectRewardAlreadyMinted(
        uint256 round,
        uint256 proposalId
    ) internal {
        vm.prank(member1);
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.RewardAlreadyMinted.selector, address(token), proposalId, 1, round
            )
        );
        lpExecutor.mintMemberReward(address(token), round, proposalId, 1);
    }

    function _expectedSplit(
        uint256 round,
        uint256 proposalReward
    ) internal view returns (uint256 mintAmount, uint256 burnAmount) {
        uint256 snapshotPhase = round + 1;
        uint256 totalGovPower = stake.totalGovPower(address(token), snapshotPhase);
        if (totalGovPower == 0) {
            return (0, proposalReward);
        }
        uint256 govRatio = stake.govPower(address(token), snapshotPhase, 1) * PRECISION / totalGovPower;
        uint256 capped = govRatio < PRECISION ? govRatio : PRECISION;
        mintAmount = proposalReward * capped / PRECISION;
        burnAmount = proposalReward - mintAmount;
    }

    function testRealIntegration_UnallocatedRoundCanBeCancelledAfterMintWindow() external {
        uint256 round = phase.currentPhase();
        uint256 proposalId = _createLpProposal(member1, 1);
        _voteOne(member1, 1, proposalId, MEMBER1_VOTES);

        _advanceToPhaseStart(round + 1);
        vm.expectRevert(
            abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, 1, 0)
        );
        lpExecutor.cancelProposalReward(address(token), round, proposalId);

        _advanceToPhaseStart(round + 2);
        require(lpExecutor.currentMintRound() == round, "mint round reached");

        // Nobody joined the round. The mint window is now open and no join can be recorded for
        // this round, so anyone may ask the executor to release the reserved share.
        (uint256 expectedShare, ProposalRewardStatus status) =
            mint.proposalRewardSettlement(address(token), round, proposalId);
        require(expectedShare > 0 && status == ProposalRewardStatus.Unsettled, "share starts reserved");

        vm.prank(member2);
        lpExecutor.cancelProposalReward(address(token), round, proposalId);
        (uint256 cancelledAmount, ProposalRewardStatus cancelledStatus) =
            mint.proposalRewardSettlement(address(token), round, proposalId);
        require(
            cancelledAmount == expectedShare && cancelledStatus == ProposalRewardStatus.Cancelled,
            "empty round share cancelled"
        );
        require(mint.totalRewardCancelled(address(token)) == expectedShare, "Core released the executor share");

        uint256 reservedAfterCancel = mint.reservedAvailable(address(token));
        uint256 totalReservedAfterCancel = mint.totalRewardReserved(address(token));
        uint256 totalCancelledAfterCancel = mint.totalRewardCancelled(address(token));
        vm.prank(address(0xCAFE));
        lpExecutor.cancelProposalReward(address(token), round, proposalId);
        (uint256 repeatedAmount, ProposalRewardStatus repeatedStatus) =
            mint.proposalRewardSettlement(address(token), round, proposalId);
        require(
            repeatedAmount == expectedShare && repeatedStatus == ProposalRewardStatus.Cancelled,
            "repeated LP cancellation keeps the terminal state"
        );
        require(mint.reservedAvailable(address(token)) == reservedAfterCancel, "reserved stays unchanged");
        require(
            mint.totalRewardReserved(address(token)) == totalReservedAfterCancel,
            "total reserved stays unchanged"
        );
        require(
            mint.totalRewardCancelled(address(token)) == totalCancelledAfterCancel,
            "cumulative cancelled stays unchanged"
        );

        vm.prank(member1);
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.MemberRewardPoolEmpty.selector, address(token), round
            )
        );
        lpExecutor.mintMemberReward(address(token), round, proposalId, 1);

        (, status) = mint.proposalRewardSettlement(address(token), round, proposalId);
        require(status == ProposalRewardStatus.Cancelled, "failed claim leaves the share cancelled");
    }


    function testRealIntegration_WithdrawAndExit() external {
        uint256 round = phase.currentPhase();
        uint256 proposalId = _createLpProposal(member1, 1);
        _voteOne(member1, 1, proposalId, MEMBER1_VOTES);
        _advanceToPhaseStart(round + 1);

        _fundMemberLp(member1, LP_JOIN_AMOUNT);
        vm.prank(member1);
        lpExecutor.join(address(token), proposalId, 1, LP_JOIN_AMOUNT);

        uint256 memberBefore = lpPair.balanceOf(member1);
        vm.prank(member1);
        lpExecutor.withdraw(address(token), proposalId, 1, LP_JOIN_AMOUNT / 4);
        require(lpPair.balanceOf(member1) - memberBefore == LP_JOIN_AMOUNT / 4, "partial withdraw returned");
        require(
            lpExecutor.joinedAmountByMemberId(address(token), round, proposalId, 1) == LP_JOIN_AMOUNT - LP_JOIN_AMOUNT / 4,
            "partial withdraw keeps the join state"
        );
        require(
            lpExecutor.joinedAmountByActionId(address(token), round, proposalId) == LP_JOIN_AMOUNT - LP_JOIN_AMOUNT / 4,
            "balance reduced"
        );

        vm.prank(member1);
        lpExecutor.withdraw(address(token), proposalId, 1, LP_JOIN_AMOUNT - LP_JOIN_AMOUNT / 4);
        require(
            lpExecutor.joinedAmountByMemberId(address(token), round, proposalId, 1) == 0,
            "full withdraw auto exits"
        );
        require(lpExecutor.joinedAmountByActionId(address(token), round, proposalId) == 0, "ledger cleared");

        vm.prank(member1);
        lpExecutor.join(address(token), proposalId, 1, LP_JOIN_AMOUNT / 2);
        vm.prank(member1);
        lpExecutor.exit(address(token), proposalId, 1);
        require(
            lpExecutor.joinedAmountByMemberId(address(token), round, proposalId, 1) == 0,
            "member ledger cleared"
        );

        vm.prank(member1);
        lpExecutor.join(address(token), proposalId, 1, LP_JOIN_AMOUNT / 2);
        vm.prank(member1);
        memberNFT.transferFrom(member1, member2, 1);
        vm.prank(member1);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, 1));
        lpExecutor.exit(address(token), proposalId, 1);
        vm.prank(member2);
        lpExecutor.exit(address(token), proposalId, 1);
    }

    function testRealIntegration_JoinBeforeWindowRollsBack() external {
        _advanceToPhaseStart(3);
        uint256 round = phase.currentPhase();
        uint256 proposalId = _createLpProposal(member1, 1);
        _voteOne(member1, 1, proposalId, MEMBER1_VOTES);

        _fundMemberLp(member1, LP_JOIN_AMOUNT);
        uint256 lpBefore = lpPair.balanceOf(member1);
        vm.prank(member1);
        vm.expectRevert(
            abi.encodeWithSelector(
                ILpExecutorErrors.JoinNotOpen.selector, address(token), proposalId, round, round
            )
        );
        lpExecutor.join(address(token), proposalId, 1, LP_JOIN_AMOUNT);

        require(lpPair.balanceOf(member1) == lpBefore, "lp not moved");
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, round, round - 1));
        lpExecutor.joinedAmountByActionId(address(token), round, proposalId);
        _advanceToPhaseStart(round + 1);
        require(lpExecutor.joinedAmountByActionId(address(token), round, proposalId) == 0, "join ledger rolled back");
        require(lpExecutor.deductionByRound(address(token), round, proposalId) == 0, "deduction rolled back");
    }

    function testRealIntegration_AdmissionRules() external {
        address unregisteredPair = address(new MockUniswapV2Pair(address(token), address(otherToken)));
        _createProposalExpecting(
            member1,
            1,
            _lpTargetData(unregisteredPair),
            abi.encodeWithSelector(
                ILpExecutorErrors.InvalidJoinTokenFactory.selector, unregisteredPair, address(factory)
            )
        );

        _createProposalExpecting(
            member1,
            1,
            _lpTargetData(address(0)),
            abi.encodeWithSelector(ILpExecutorErrors.ZeroJoinTokenAddress.selector)
        );

        uint256 round = phase.currentPhase();
        vm.prank(member1);
        uint256 proposalId = submit.submitNewProposal(
            address(token),
            1,
            ProposalBody({
                title: "LP action",
                details: "details",
                executor: address(lpExecutor),
                executorMode: ExecutorMode.Callback,
                creationData: _lpTargetData(address(lpPair))
            }),
            "",
            round
        );
        _voteOne(member1, 1, proposalId, MEMBER1_VOTES);
        _advanceToPhaseStart(round + 1);
        _fundMemberLp(member2, LP_JOIN_AMOUNT);
        uint256 member2GovRatio = stake.govPower(address(token), phase.currentPhase(), 2) * PRECISION
            / stake.totalGovPower(address(token), phase.currentPhase());
        vm.prank(member2);
        lpExecutor.join(address(token), proposalId, 2, LP_JOIN_AMOUNT);
        require(member2GovRatio < PRECISION, "member gov ratio is below precision");
        require(
            lpExecutor.joinedAmountByMemberId(address(token), round, proposalId, 2) == LP_JOIN_AMOUNT,
            "low gov ratio member joined"
        );
    }

    function _createProposalExpecting(
        address proposer,
        uint256 memberId,
        bytes memory creationData,
        bytes memory expectedRevert
    ) internal {
        uint256 round = phase.currentPhase();
        vm.prank(proposer);
        vm.expectRevert(expectedRevert);
        submit.submitNewProposal(
            address(token),
            memberId,
            ProposalBody({
                title: "LP action",
                details: "details",
                executor: address(lpExecutor),
                executorMode: ExecutorMode.Callback,
                creationData: creationData
            }),
            "",
            round
        );
    }
}
