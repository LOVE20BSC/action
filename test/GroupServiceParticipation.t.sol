// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupActionExecutor} from "../src/GroupActionExecutor.sol";
import {GroupServiceExecutor} from "../src/GroupServiceExecutor.sol";
import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {IActionParticipationView} from "../src/interfaces/IActionParticipation.sol";
import {
    IGroupActionVerifyErrors,
    VerifierStakeWithdrawalStatus
} from "../src/interfaces/IGroupActionVerify.sol";
import {GroupServiceCreationParams} from "../src/interfaces/IGroupServiceExecutor.sol";
import {IGroupManager} from "../src/interfaces/IGroupManager.sol";
import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";
import {MockGroupActionToken} from "./mocks/GroupActionExecutorMocks.sol";
import {MockGroupServiceLaunch} from "./mocks/GroupServiceMocks.sol";
import {MockUniswapV2Pair} from "./mocks/UniswapV2Mocks.sol";

contract GroupServiceParticipationTest is GroupActionExecutorTestBase {
    error RefundTransferFailed();

    uint256 private constant SERVICE_ACTION_ID = 101;
    uint256 private constant SECOND_SERVICE_ACTION_ID = 102;
    uint256 private constant SECOND_SOURCE_ACTION_ID = 22;

    GroupServiceExecutor private service;
    IGroupManager private sourceGroupManager;
    MockGroupServiceLaunch private launch;
    MockUniswapV2Pair private lpToken;

    function setUp() public override {
        _deployMocks();
        _deployActionInfrastructure();
        _configurePhase();
        _atPhase(1);

        launch = new MockGroupServiceLaunch();
        stake.setLaunchAddress(address(launch));
        service = new GroupServiceExecutor(address(executor));
        sourceGroupManager = IGroupManager(address(groupManager));
        lpToken = new MockUniswapV2Pair(address(token), address(joinToken));
        _createActionWith(ACTION_ID, _targetDataWith(address(lpToken), ACTIVATION_STAKE, PRECISION, 0, VERIFIER_STAKE));
        _createServiceAction(SERVICE_ACTION_ID, address(token));
        _fundVerifierStakeFor(VERIFIER);
    }

    function testVerifierDepositCountsBeforeAnyVotes() external {
        _assertServiceStake(0, 0, VERIFIER_ID, 0);
        _joinVerifierCandidate();
        _assertServiceStake(0, VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);

        _atPhase(2);
        _assertServiceStake(1, VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);
        vm.prank(VERIFIER);
        executor.exitVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID);
        vm.prank(VERIFIER);
        executor.withdrawVerifierStake(address(token), ACTION_ID, VERIFIER_ID);
        _assertServiceStake(1, 0, VERIFIER_ID, 0);
        _assertServiceStake(0, VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);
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
        _assertServiceStake(0, ACTIVATION_STAKE + 2 * VERIFIER_STAKE, GROUP_ID, ACTIVATION_STAKE + VERIFIER_STAKE);

        vm.prank(GROUP_OWNER);
        executor.exitVerifierCandidate(address(token), ACTION_ID, GROUP_ID);
        _assertServiceStake(0, ACTIVATION_STAKE + 2 * VERIFIER_STAKE, GROUP_ID, ACTIVATION_STAKE + VERIFIER_STAKE);

        vm.prank(GROUP_OWNER);
        executor.withdrawVerifierStake(address(token), ACTION_ID, GROUP_ID);
        (bool listed,) = executor.verifierCandidateByRound(address(token), 1, ACTION_ID, GROUP_ID);
        require(!listed, "the settled stake leaves the candidate off the roster");
        require(token.balanceOf(GROUP_OWNER) == VERIFIER_STAKE, "nonleader received the full deposit");
        _assertServiceStake(0, ACTIVATION_STAKE + VERIFIER_STAKE, GROUP_ID, ACTIVATION_STAKE);
        _assertServiceStake(0, ACTIVATION_STAKE + VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);
    }

    function testOverdueWinnerKeepsTheFullDepositUntilBurnAndRefundComplete() external {
        _atPhase(2);
        _joinVerifierCandidate();
        _castVerifierVotes();
        _atPhase(3);
        _fundTokenFor(GROUP_OWNER, ACTIVATION_STAKE);
        _activateGroup();
        _joinWithLpTokens(250e18);

        require(service.joinTokenAddress(address(token), SERVICE_ACTION_ID) == address(token), "service uses community token");
        require(executor.joinTokenAddress(address(token), ACTION_ID) == address(lpToken), "source action uses LP token for joins");
        require(executor.joinedAmountByActionId(address(token), 2, ACTION_ID) == 250e18, "LP participation in source action");
        _assertServiceStake(2, ACTIVATION_STAKE + VERIFIER_STAKE, MEMBER1_ID, 0);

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
        _assertServiceStake(4, ACTIVATION_STAKE, VERIFIER_ID, 0);
        _assertServiceStake(3, ACTIVATION_STAKE + VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);
        _assertServiceStake(2, ACTIVATION_STAKE + VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);
        _assertServiceStake(1, VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);
        _assertServiceStake(0, 0, VERIFIER_ID, 0);
    }

    function testDepositsAcrossActionsAddWithinTheSourceCommunity() external {
        uint256 secondDeposit = 17e18;
        _createActionWith(
            SECOND_SOURCE_ACTION_ID, _targetDataWith(address(lpToken), ACTIVATION_STAKE, PRECISION, 0, secondDeposit)
        );
        _fundTokenFor(VERIFIER, secondDeposit);
        _joinVerifierCandidate();
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), SECOND_SOURCE_ACTION_ID, VERIFIER_ID, "candidate on the second action");

        vm.prank(VERIFIER);
        executor.updateVerifierCandidateNextRound(address(token), ACTION_ID, VERIFIER_ID, "edited");
        _assertServiceStake(0, VERIFIER_STAKE + secondDeposit, VERIFIER_ID, VERIFIER_STAKE + secondDeposit);

        MockGroupActionToken childToken = new MockGroupActionToken();
        launch.setParentToken(address(childToken), address(token));
        _createServiceAction(SECOND_SERVICE_ACTION_ID, address(childToken));
        uint256 childDeposit = 70e18;
        _createActionOn(address(childToken), ACTION_ID, _targetDataWith(address(lpToken), 0, PRECISION, 0, childDeposit));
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
        _assertServiceStake(0, VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);
        require(service.joinTokenAddress(address(token), SECOND_SERVICE_ACTION_ID) == address(childToken), "child denomination");
        require(
            service.joinedAmountByActionId(address(token), 0, SECOND_SERVICE_ACTION_ID) == childDeposit,
            "child service total includes only deposits in the child community"
        );
        require(
            service.joinedAmountByMemberId(address(token), 0, SECOND_SERVICE_ACTION_ID, VERIFIER_ID) == childDeposit,
            "child service member amount includes only deposits in the child community"
        );
    }

    function testDepositRevertLeavesNoParticipation() external {
        vm.prank(VERIFIER);
        token.approve(address(executor), 0);
        vm.prank(VERIFIER);
        vm.expectRevert(abi.encodeWithSignature("Panic(uint256)", 0x11));
        executor.joinVerifierCandidate(address(token), ACTION_ID, VERIFIER_ID, "no allowance");
        _assertServiceStake(0, 0, VERIFIER_ID, 0);
        require(token.balanceOf(VERIFIER) == VERIFIER_STAKE, "failed deposit leaves the applicant balance");
    }

    function testStakeReadsUseTheSourceJoinRoundBoundsEvenForMissingRecords() external {
        _assertFutureRoundReverts(1, 0);
        _atPhase(0);
        _assertFutureRoundReverts(1, 0);
        _assertServiceStake(0, 0, VERIFIER_ID, 0);
        _atPhase(3);
        _assertFutureRoundReverts(3, 2);
        _assertServiceStake(2, 0, VERIFIER_ID, 0);
    }

    function _assertServiceStake(
        uint256 round,
        uint256 totalAmount,
        uint256 memberId,
        uint256 memberAmount
    ) private view {
        IActionParticipationView participation = service;
        require(
            participation.joinedAmountByActionId(address(token), round, SERVICE_ACTION_ID) == totalAmount,
            "service community stake"
        );
        require(
            participation.joinedAmountByMemberId(address(token), round, SERVICE_ACTION_ID, memberId) == memberAmount,
            "service member stake"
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
        require(sourceGroupManager.totalActivationStakeByRound(address(token), round) == ACTIVATION_STAKE,
            "source group activation deposit");
        require(executor.totalVerifierStakeByRound(address(token), round) == VERIFIER_STAKE, "source community deposit");
        require(executor.totalVerifierStakeByRoundByVerifierId(address(token), round, VERIFIER_ID) == VERIFIER_STAKE, "source verifier deposit");
        _assertServiceStake(round, ACTIVATION_STAKE + VERIFIER_STAKE, VERIFIER_ID, VERIFIER_STAKE);
    }

    function _assertFutureRoundReverts(
        uint256 requestedRound,
        uint256 joinRound
    ) private {
        uint256 unknownActionId = 999;
        uint256 unknownMemberId = 999;
        bytes memory revertData = abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, requestedRound, joinRound);
        vm.expectRevert(revertData);
        service.joinedAmountByActionId(address(token), requestedRound, unknownActionId);
        vm.expectRevert(revertData);
        service.joinedAmountByMemberId(address(token), requestedRound, unknownActionId, unknownMemberId);
        vm.expectRevert(revertData);
        sourceGroupManager.totalActivationStakeByRound(address(token), requestedRound);
        vm.expectRevert(revertData);
        sourceGroupManager.activationStakeByGroupIdByRound(address(token), requestedRound, unknownMemberId);
        vm.expectRevert(revertData);
        executor.totalVerifierStakeByRound(address(0), requestedRound);
        vm.expectRevert(revertData);
        executor.totalVerifierStakeByRoundByVerifierId(address(0), requestedRound, unknownMemberId);
    }

    function _joinWithLpTokens(uint256 amount) private {
        lpToken.mintTo(MEMBER1, amount);
        vm.prank(MEMBER1);
        lpToken.approve(address(executor), amount);
        _join(MEMBER1_ID, amount, 0);
    }

    function _createServiceAction(
        uint256 actionId,
        address actionTokenAddress
    ) private {
        vm.prank(address(submit));
        service.onProposalCreated(address(token), actionId, abi.encode(GroupServiceCreationParams({
            actionTokenAddress: actionTokenAddress,
            govRatioMultiplier: 0,
            publicVerifierRatio: PRECISION / 2,
            providerIncentiveRatios: new uint256[](0)
        })));
    }
}
