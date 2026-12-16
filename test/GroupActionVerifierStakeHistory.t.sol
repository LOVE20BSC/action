// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {IGroupManagerErrors} from "../src/interfaces/IGroupManager.sol";
import {
    IGroupActionVerifyErrors,
    VerifierStakeWithdrawalStatus
} from "../src/interfaces/IGroupActionVerify.sol";
import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";
import {MockGroupActionToken} from "./mocks/GroupActionExecutorMocks.sol";
import {MockGroupServiceLaunch} from "./mocks/GroupServiceMocks.sol";
import {MockUniswapV2Pair} from "./mocks/UniswapV2Mocks.sol";

/// @dev Source GroupAction stake snapshots: verifier deposits and withdrawals
///      across rounds, cross-action totals, and refund-failure rollback.
contract GroupActionVerifierStakeHistoryTest is GroupActionExecutorTestBase {
    error RefundTransferFailed();

    uint256 private constant SECOND_SOURCE_ACTION_ID = 22;

    MockGroupServiceLaunch private launch;
    MockUniswapV2Pair private lpToken;

    function setUp() public override {
        _deployMocks();
        _deployActionInfrastructure();
        _configurePhase();
        _atPhase(1);

        launch = new MockGroupServiceLaunch();
        stake.setLaunchAddress(address(launch));
        lpToken = new MockUniswapV2Pair(address(token), address(joinToken));
        _createActionWith(ACTION_ID, _targetDataWith(address(lpToken), ACTIVATION_STAKE, PRECISION, VERIFIER_STAKE));
        _fundVerifierStakeFor(VERIFIER);
    }

    function testVerifierDepositCountsBeforeAnyVotes() external {
        _assertStakeSnapshot(0, 0, VERIFIER_ID, 0);
        _joinVerifierCandidate();
        _assertStakeSnapshot(0, VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);

        _atPhase(2);
        _assertStakeSnapshot(1, VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);
        vm.prank(VERIFIER);
        executor.exitVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID);
        vm.prank(VERIFIER);
        executor.withdrawVerifierStake(address(token), ACTION_ID, VERIFIER_ID);
        _assertStakeSnapshot(1, 0, VERIFIER_ID, 0);
        _assertStakeSnapshot(0, VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);
    }

    function testExitedNonleaderStakeCountsUntilWithdrawalEvenForTheGroupOwner() external {
        _joinVerifierCandidate();
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE + VERIFIER_STAKE);
        stake.setGovPower(address(token), GROUP_ID, 100e18);
        _activateGroup();
        vm.prank(GROUP_OWNER);
        executor.joinVerifierCandidate(address(token), ACTION_ID, GROUP_ID, "group owner verifies too");
        _castVotesForAt(VERIFIER_ID, 100, 1);
        _castVotesForAt(GROUP_ID, 90, 1);
        (uint256 electedId,,) = executor.verifierElectionByRound(address(token), 1, ACTION_ID);
        require(electedId == VERIFIER_ID, "owner is a nonleader");
        _assertStakeSnapshot(0, ACTIVATION_STAKE + 2 * VERIFIER_STAKE, GROUP_ID, ACTIVATION_STAKE + VERIFIER_STAKE);

        vm.prank(GROUP_OWNER);
        executor.exitVerifierCandidate(address(token), ACTION_ID, GROUP_ID);
        _assertStakeSnapshot(0, ACTIVATION_STAKE + 2 * VERIFIER_STAKE, GROUP_ID, ACTIVATION_STAKE + VERIFIER_STAKE);

        vm.prank(GROUP_OWNER);
        executor.withdrawVerifierStake(address(token), ACTION_ID, GROUP_ID);
        (bool listed,) = executor.verifierCandidateByRound(address(token), 1, ACTION_ID, GROUP_ID);
        require(!listed, "the settled stake leaves the candidate off the roster");
        require(token.balanceOf(GROUP_OWNER) == VERIFIER_STAKE, "nonleader received the full deposit");
        _assertStakeSnapshot(0, ACTIVATION_STAKE + VERIFIER_STAKE, GROUP_ID, ACTIVATION_STAKE);
        _assertStakeSnapshot(0, ACTIVATION_STAKE + VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);
    }

    function testOverdueWinnerKeepsTheFullDepositUntilBurnAndRefundComplete() external {
        _atPhase(2);
        _joinVerifierCandidate();
        _castVerifierVotes();
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        _activateGroup();
        _joinWithLpTokens(250e18);

        require(executor.joinTokenAddress(address(token), ACTION_ID) == address(lpToken), "source action uses LP token for joins");
        require(executor.joinedAmountByActionId(address(token), 2, ACTION_ID) == 250e18, "LP participation in source action");
        _assertStakeSnapshot(2, ACTIVATION_STAKE + VERIFIER_STAKE, MEMBER1_ID, 0);

        _atPhase(4);
        vm.prank(VERIFIER);
        executor.exitVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID);
        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(
            IGroupActionVerifyErrors.VerifierDutiesPending.selector, VERIFIER_ID, 2
        ));
        executor.withdrawVerifierStake(address(token), ACTION_ID, VERIFIER_ID);
        _assertWinnerDepositStillLocked(3, 0);

        _atPhase(5);
        uint256 penalty = 12e18;
        uint256 refund = 28e18;
        _assertWinnerDepositStillLocked(4, penalty);
        vm.mockCallRevert(
            address(token), abi.encodeCall(token.transfer, (VERIFIER, refund)), abi.encodeWithSelector(RefundTransferFailed.selector)
        );
        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(RefundTransferFailed.selector));
        executor.withdrawVerifierStake(address(token), ACTION_ID, VERIFIER_ID);
        vm.clearMockedCalls();
        _assertWinnerDepositStillLocked(4, penalty);

        vm.prank(VERIFIER);
        executor.withdrawVerifierStake(address(token), ACTION_ID, VERIFIER_ID);
        require(token.totalSupply() == ACTIVATION_STAKE + VERIFIER_STAKE - penalty, "burn happened upon withdrawal");
        require(token.balanceOf(VERIFIER) == refund, "verifier received the remainder");
        require(token.balanceOf(address(groupManager)) == ACTIVATION_STAKE, "activation deposit remains in manager escrow");
        require(executor.verifierStake(address(token), ACTION_ID, VERIFIER_ID) == 0, "verifier deposit cleared");
        require(executor.totalVerifierStakeByRound(address(token), 4) == 0, "community snapshot cleared");
        require(executor.totalVerifierStakeByRoundByVerifierId(address(token), 4, VERIFIER_ID) == 0, "verifier snapshot cleared");
        _assertStakeSnapshot(4, ACTIVATION_STAKE, VERIFIER_ID, 0);
        _assertStakeSnapshot(3, ACTIVATION_STAKE + VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);
        _assertStakeSnapshot(2, ACTIVATION_STAKE + VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);
        _assertStakeSnapshot(1, VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);
        _assertStakeSnapshot(0, 0, VERIFIER_ID, 0);
    }

    function testDepositsAcrossActionsAddWithinTheSourceCommunity() external {
        uint256 secondDeposit = 17e18;
        _createActionWith(
            SECOND_SOURCE_ACTION_ID, _targetDataWith(address(lpToken), ACTIVATION_STAKE, PRECISION, secondDeposit)
        );
        _fundTokenFor(VERIFIER, secondDeposit);
        _joinVerifierCandidate();
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), SECOND_SOURCE_ACTION_ID, VERIFIER_ID, "candidate on the second action");

        vm.prank(VERIFIER);
        executor.updateVerifierCandidateNextRound(address(token), ACTION_ID, VERIFIER_ID, "edited");
        _assertStakeSnapshot(0, VERIFIER_STAKE + secondDeposit, VERIFIER_ID, VERIFIER_STAKE + secondDeposit);

        MockGroupActionToken childToken = new MockGroupActionToken();
        launch.setParentToken(address(childToken), address(token));
        uint256 childDeposit = 70e18;
        _createActionOn(address(childToken), ACTION_ID, _targetDataWith(address(lpToken), 0, PRECISION, childDeposit));
        stake.setGovPower(address(childToken), VERIFIER_ID, 100e18);
        childToken.mint(VERIFIER, childDeposit);
        vm.prank(VERIFIER);
        childToken.approve(address(executor), childDeposit);
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(childToken), ACTION_ID, VERIFIER_ID, "candidate in the child community");

        vm.prank(VERIFIER);
        executor.exitVerifierCandidate(address(token), SECOND_SOURCE_ACTION_ID, VERIFIER_ID);
        vm.prank(VERIFIER);
        executor.withdrawVerifierStake(address(token), SECOND_SOURCE_ACTION_ID, VERIFIER_ID);
        _assertStakeSnapshot(0, VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);
        require(
            executor.totalVerifierStakeByRound(address(childToken), 0) == childDeposit,
            "child community total includes only deposits in the child community"
        );
        require(
            executor.totalVerifierStakeByRoundByVerifierId(address(childToken), 0, VERIFIER_ID) == childDeposit,
            "child community verifier snapshot includes only deposits in the child community"
        );
    }

    function testDepositRevertLeavesNoStake() external {
        vm.prank(VERIFIER);
        token.approve(address(executor), 0);
        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSignature("Panic(uint256)", 0x11));
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID, "no allowance");
        _assertStakeSnapshot(0, 0, VERIFIER_ID, 0);
        require(token.balanceOf(VERIFIER) == VERIFIER_STAKE, "failed deposit leaves the applicant balance");
    }

    function testStakeReadsUseJoinRoundAndPhaseBoundsEvenForMissingRecords() external {
        _assertFutureJoinRoundReverts(1, 0);
        _assertFuturePhaseReverts(2, 1);
        _assertStakeSnapshot(0, 0, VERIFIER_ID, 0);

        _atPhase(0);
        _assertFutureJoinRoundReverts(1, 0);
        _assertFuturePhaseReverts(1, 0);
        require(executor.totalVerifierStakeByRound(address(0), 0) == 0, "join round zero verifier total");
        require(
            executor.totalVerifierStakeByRoundByVerifierId(address(0), 0, VERIFIER_ID) == 0,
            "join round zero verifier member"
        );
        require(groupManager.totalActivationStakeByPhase(address(0), 0) == 0, "phase zero activation total");
        require(
            groupManager.activationStakeByPhaseByGroupId(address(0), 0, GROUP_ID) == 0,
            "phase zero activation member"
        );
        require(
            bytes(groupManager.groupDescriptionByPhase(address(0), ACTION_ID, GROUP_ID, 0)).length == 0,
            "phase zero description"
        );

        _atPhase(3);
        _assertFutureJoinRoundReverts(3, 2);
        _assertFuturePhaseReverts(4, 3);
        _assertStakeSnapshot(2, 0, VERIFIER_ID, 0);
    }

    function _assertStakeSnapshot(
        uint256 round,
        uint256 totalAmount,
        uint256 memberId,
        uint256 memberAmount
    ) private view {
        uint256 phase = _phaseForJoinRound(round);
        require(
            groupManager.totalActivationStakeByPhase(address(token), phase)
                + executor.totalVerifierStakeByRound(address(token), round) == totalAmount,
            "stake total snapshot"
        );
        require(
            groupManager.activationStakeByPhaseByGroupId(address(token), phase, memberId)
                + executor.totalVerifierStakeByRoundByVerifierId(address(token), round, memberId) == memberAmount,
            "stake member snapshot"
        );
    }

    function _assertWinnerDepositStillLocked(
        uint256 round,
        uint256 expectedPenalty
    ) private view {
        VerifierStakeWithdrawalStatus memory status =
            executor.verifierStakeWithdrawalStatus(address(token), ACTION_ID, VERIFIER_ID);
        require(status.punishmentAmount == expectedPenalty, "penalty before withdrawal");
        require(status.stakeStartRound == 2, "the same stake is still outstanding");
        require(token.totalSupply() == ACTIVATION_STAKE + VERIFIER_STAKE, "no burn");
        require(
            token.balanceOf(address(executor)) == VERIFIER_STAKE
                && token.balanceOf(address(groupManager)) == ACTIVATION_STAKE,
            "activation and verifier deposits remain in their escrows"
        );
        require(token.balanceOf(VERIFIER) == 0, "no refund");
        require(groupManager.totalActivationStakeByPhase(address(token), _phaseForJoinRound(round)) == ACTIVATION_STAKE,
            "source group activation deposit");
        require(executor.totalVerifierStakeByRound(address(token), round) == VERIFIER_STAKE, "source community deposit");
        require(executor.totalVerifierStakeByRoundByVerifierId(address(token), round, VERIFIER_ID) == VERIFIER_STAKE, "source verifier deposit");
        _assertStakeSnapshot(round, ACTIVATION_STAKE + VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);
    }

    function _phaseForJoinRound(uint256 joinRound) private pure returns (uint256) {
        return joinRound + 1;
    }

    function _assertFutureJoinRoundReverts(
        uint256 requestedRound,
        uint256 joinRound
    ) private {
        uint256 unknownMemberId = 999;
        bytes memory revertData = abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, requestedRound, joinRound);
        vm.expectRevert(revertData);
        executor.totalVerifierStakeByRound(address(0), requestedRound);
        vm.expectRevert(revertData);
        executor.totalVerifierStakeByRoundByVerifierId(address(0), requestedRound, unknownMemberId);
    }

    function _assertFuturePhaseReverts(
        uint256 requestedPhase,
        uint256 currentPhase
    ) private {
        uint256 unknownId = 999;
        bytes memory revertData =
            abi.encodeWithSelector(IGroupManagerErrors.PhaseNotStarted.selector, requestedPhase, currentPhase);
        vm.expectRevert(revertData);
        groupManager.totalActivationStakeByPhase(address(0), requestedPhase);
        vm.expectRevert(revertData);
        groupManager.activationStakeByPhaseByGroupId(address(0), requestedPhase, unknownId);
        vm.expectRevert(revertData);
        groupManager.groupDescriptionByPhase(address(0), unknownId, unknownId, requestedPhase);
    }

    function _joinWithLpTokens(uint256 amount) private {
        lpToken.mintTo(MEMBER1, amount);
        vm.prank(MEMBER1);
        lpToken.approve(address(executor), amount);
        _join(MEMBER1_ID, amount, 0);
    }

}
