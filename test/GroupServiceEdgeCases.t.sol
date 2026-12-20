// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {MemberRewardStatus} from "../src/interfaces/IMemberRewardExecutor.sol";
import {GroupServiceTestBase} from "./GroupServiceTestBase.sol";

/// @dev Boundary behaviors that do not belong to any single happy path: the
///      saturated ratios, the round snapshots around exit and late joins, the
///      cross-community token targeting, empty rewards, unlocked verifiers, batch
///      rollback and the pre-mint projections.
contract GroupServiceEdgeCasesTest is GroupServiceTestBase {
    function testServiceHasNoJoinOrExitRegistrationSurface() external {
        _assertSelectorReverts(
            abi.encodeWithSelector(
                bytes4(keccak256("join(address,uint256,uint256)")), address(token), SERVICE_ACTION_ID, GROUP_ID
            )
        );
        _assertSelectorReverts(
            abi.encodeWithSelector(
                bytes4(keccak256("exit(address,uint256,uint256)")), address(token), SERVICE_ACTION_ID, GROUP_ID
            )
        );
    }

    function testServiceHasNoParticipationQuery() external {
        _createServiceAction(SERVICE_ACTION_ID, 0, PRECISION / 2);
        _atPhase(JOIN_PHASE);
        _assertSelectorReverts(
            abi.encodeWithSelector(
                bytes4(keccak256("joinedAmountByActionId(address,uint256,uint256)")),
                address(token),
                SERVICE_ROUND,
                SERVICE_ACTION_ID
            )
        );
        _assertSelectorReverts(
            abi.encodeWithSelector(
                bytes4(keccak256("joinedAmountByMemberId(address,uint256,uint256,uint256)")),
                address(token),
                SERVICE_ROUND,
                SERVICE_ACTION_ID,
                GROUP_ID
            )
        );
        _assertSelectorReverts(
            abi.encodeWithSelector(
                bytes4(keccak256("joinTokenAddress(address,uint256)")), address(token), SERVICE_ACTION_ID
            )
        );
    }

    function testRatioJustBelowFullStillPaysTheOwner() external {
        _atPhase(CREATION_PHASE);
        _createServiceAction(SERVICE_ACTION_ID, 0, PRECISION - 1);
        _atPhase(JOIN_PHASE);
        _qualifyGroupOwner(GROUP_ID);
        _qualifyVerifier(VERIFIER_ID);
        _setGroupLedger(GROUP_ACTION_ID, _ids(GROUP_ID), _amounts(GROUP_REWARD), VERIFIER_ID);
        _armServiceReward(SERVICE_REWARD);
        _atPhase(MINT_PHASE);

        (uint256 ownerMint, uint256 ownerBurn) = _settleService(GROUP_ID);
        require(ownerMint == SERVICE_REWARD / PRECISION, "owner keeps the residual share");
        require(ownerBurn == 0, "nothing burned");

        (uint256 verifierMint, uint256 verifierBurn) = _settleService(VERIFIER_ID);
        require(verifierMint == SERVICE_REWARD - ownerMint, "verifier takes the rest");
        require(verifierBurn == 0, "verifier never burns");
        require(token.balanceOf(address(executor)) == 0, "executor drained by the two roles");
    }

    function testLateQualificationStillPaysTheEarnedServiceRound() external {
        _atPhase(CREATION_PHASE);
        _createServiceAction(SERVICE_ACTION_ID, 0, PRECISION / 2);
        _atPhase(JOIN_PHASE);
        _qualifyGroupOwner(GROUP_ID);
        _atPhase(VERIFY_PHASE);

        // GroupService has no registration state. The source GroupAction ledger is the
        // membership source, including groups whose owner role becomes known later.
        _qualifyGroupOwner(GROUP_OWNER_B_ID);
        _setGroupLedger(
            GROUP_ACTION_ID, _ids(GROUP_ID, GROUP_OWNER_B_ID), _amounts(GROUP_REWARD, GROUP_REWARD), VERIFIER_ID
        );
        _armServiceReward(SERVICE_REWARD);
        _atPhase(MINT_PHASE);

        // The timely joiner still earns its share of the enlarged divisor.
        (uint256 ownerMint,) = _settleService(GROUP_ID);
        require(ownerMint == 225e18, "half of the owner half on a divisor of 200");

        (uint256 pending, uint256 minted, MemberRewardStatus status) =
            executor.groupOwnerReward(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, GROUP_OWNER_B_ID);
        require(pending == 225e18 && minted == 0 && status == MemberRewardStatus.Pending, "earlier contribution is payable");
        (uint256 amount,) = _settleService(GROUP_OWNER_B_ID);
        require(amount == 225e18, "owner paid for earlier contribution");
    }

    function testSourceLedgerAloneMakesTheServiceRoundSettleable() external {
        _atPhase(CREATION_PHASE);
        _createServiceAction(SERVICE_ACTION_ID, 0, PRECISION / 2);
        _atPhase(JOIN_PHASE);
        _qualifyGroupOwner(GROUP_ID);
        _setGroupLedger(GROUP_ACTION_ID, _ids(GROUP_ID), _amounts(GROUP_REWARD), VERIFIER_ID);
        _armServiceReward(SERVICE_REWARD);
        _atPhase(VERIFY_PHASE);
        _atPhase(MINT_PHASE);

        (uint256 mintAmount, uint256 burnAmount) = _settleService(GROUP_ID);
        require(mintAmount == SERVICE_REWARD / 2 && burnAmount == 0, "source group owner settles");
        require(token.balanceOf(GROUP_OWNER) == SERVICE_REWARD / 2, "role payout needs no local registration");
    }

    function testSetPartnersBeforeTheVerifyRoundReverts() external {
        _atPhase(CREATION_PHASE);
        _createServiceAction(SERVICE_ACTION_ID, 0, PRECISION / 2);

        // The verify round only opens at phase 3; earlier phases have none.
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, 1, 0));
        _setPartners(GROUP_ID, GROUP_ACTION_ID, new uint256[](0), new uint256[](0));

        // At the join phase the verify round exists and the call goes through.
        _atPhase(JOIN_PHASE);
        _setPartners(GROUP_ID, GROUP_ACTION_ID, _ids(MEMBER1_ID), _ratios(PRECISION / 2));

        (uint256[] memory partnerIds, uint256[] memory ratios) =
            executor.partners(address(token), 1, GROUP_ACTION_ID, GROUP_ID);
        require(partnerIds.length == 1 && ratios[0] == PRECISION / 2, "stored at the verify round");
    }

    function testSettlementServesAParentTokenWithAChildAction() external {
        _atPhase(CREATION_PHASE);
        // The service token is the parent of the served action token; every
        // community read must key on the action token, not the service token.
        _createServiceActionOn(address(token), address(childToken), SERVICE_ACTION_ID, PRECISION, PRECISION / 2);
        _atPhase(JOIN_PHASE);
        groupAction.setHasActiveGroups(address(childToken), GROUP_ID, true);
        groupAction.setVerifierApplication(address(childToken), VERIFIER_ID, CREATION_PHASE);
        groupAction.setGroupLedger(
            address(childToken), SERVICE_ROUND, GROUP_ACTION_ID, _ids(GROUP_ID), _amounts(GROUP_REWARD), VERIFIER_ID
        );
        _armServiceReward(SERVICE_REWARD);
        _atPhase(VERIFY_PHASE);

        vm.prank(GROUP_OWNER);
        executor.setPartners(
            address(childToken), GROUP_ACTION_ID, GROUP_ID, _ids(MEMBER2_ID), _ratios(PRECISION)
        );
        stake.setTotalGovPower(address(token), 100e18);
        stake.setTotalGovPower(address(childToken), 100e18);
        stake.setGovPower(address(childToken), GROUP_ID, 50e18);
        _atPhase(MINT_PHASE);

        require(
            groupAction.totalGeneratedActionReward(address(childToken), SERVICE_ROUND) == GROUP_REWARD,
            "divisor read from the child action token"
        );

        uint256 paid = _claimPartner(GROUP_ACTION_ID, MEMBER2_ID);
        require(paid == 450e18, "partner share computed using the child token's votes");
        require(token.balanceOf(MEMBER2) == 450e18, "partner paid in the service token");
        require(token.balanceOf(GROUP_OWNER) == 0, "owner redirected everything");

        (uint256 verifierMint,) = _settleService(VERIFIER_ID);
        require(verifierMint == 450e18, "verifier share computed off the child token");
        require(token.balanceOf(address(executor)) == 0, "executor drained");
    }

    function testSettlementServesACommunityWithoutADirectRelation() external {
        _atPhase(CREATION_PHASE);
        // The service token is the grandparent of the served action token.
        _createServiceActionOn(address(token), address(grandChildToken), SERVICE_ACTION_ID, PRECISION, PRECISION / 2);
        _atPhase(JOIN_PHASE);
        groupAction.setHasActiveGroups(address(grandChildToken), GROUP_ID, true);
        groupAction.setVerifierApplication(address(grandChildToken), VERIFIER_ID, CREATION_PHASE);
        groupAction.setGroupLedger(
            address(grandChildToken),
            SERVICE_ROUND,
            GROUP_ACTION_ID,
            _ids(GROUP_ID),
            _amounts(GROUP_REWARD),
            VERIFIER_ID
        );
        groupAction.setJoinTokenAddress(address(grandChildToken), GROUP_ACTION_ID, address(grandChildToken));
        _armServiceReward(SERVICE_REWARD);
        _atPhase(VERIFY_PHASE);

        vm.prank(GROUP_OWNER);
        executor.setPartners(
            address(grandChildToken), GROUP_ACTION_ID, GROUP_ID, _ids(MEMBER2_ID), _ratios(PRECISION)
        );
        // Deliberately make both the proposal community's owner governance share
        // (80%) and denominator differ from the served community's (20%). The
        // owner cap must read the served community, so the partner's part caps
        // at 900 * 20% = 180.
        stake.setTotalGovPower(address(token), 500e18);
        stake.setGovPower(address(token), GROUP_ID, 400e18);
        stake.setTotalGovPower(address(grandChildToken), 250e18);
        stake.setGovPower(address(grandChildToken), GROUP_ID, 50e18);
        stake.setGovPowerReadsBlocked(address(token), true);
        _atPhase(MINT_PHASE);

        uint256 paid = _claimPartner(GROUP_ACTION_ID, MEMBER2_ID);
        require(paid == 180e18, "partner share capped by the grandchild token's votes");
        require(token.balanceOf(MEMBER2) == 180e18, "partner paid in the service token");
        require(mint.lastMintTokenAddress() == address(token), "service reward minted in the proposal token");
        require(mint.lastMintRound() == SERVICE_ROUND, "service reward mint round");
        require(mint.lastMintProposalId() == SERVICE_ACTION_ID, "service reward mint proposal");
        require(mint.lastMintRecipient() == address(executor), "service reward mint recipient");

        (uint256 ownerMint, uint256 ownerBurn) = _settleService(GROUP_ID);
        require(ownerMint == 0, "partner consumed the owner's capped budget");
        require(ownerBurn == 270e18, "owner overflow burned from the served community's cap");
        require(token.burnedTotal() == 270e18, "burn executed");

        (uint256 verifierMint,) = _settleService(VERIFIER_ID);
        require(verifierMint == 450e18, "verifier share computed off the grandchild token");
        require(token.balanceOf(address(executor)) == 0, "executor drained");
        require(
            token.balanceOf(MEMBER2) + token.balanceOf(VERIFIER) + token.burnedTotal() == SERVICE_REWARD,
            "minted plus burned equals the service reward"
        );
    }

    function testZeroServiceRewardRevertsWithoutMinting() external {
        _atPhase(CREATION_PHASE);
        _createServiceAction(SERVICE_ACTION_ID, 0, PRECISION / 2);
        _atPhase(JOIN_PHASE);
        _qualifyGroupOwner(GROUP_ID);
        _setGroupLedger(GROUP_ACTION_ID, _ids(GROUP_ID), _amounts(GROUP_REWARD), VERIFIER_ID);
        _armServiceReward(0);
        _atPhase(MINT_PHASE);

        vm.prank(GROUP_OWNER);
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.MemberRewardPoolEmpty.selector,
                address(token),
                SERVICE_ROUND
            )
        );
        executor.mintMemberReward(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, GROUP_ID);
        require(mint.mintRewardCalls() == 0, "no mint attempted without a reward");


        // The failed attempt is not a one-way door.
        _armServiceReward(SERVICE_REWARD);
        (uint256 mintAmount,) = _settleService(GROUP_ID);
        require(mintAmount == 450e18, "settles once a reward exists");
    }

    function testProjectionViewsReturnZerosForUnsettleableRounds() external {
        _standardScenario();

        // The mint round has not opened yet at the verify phase: both projection
        // views stay zero instead of reverting, so integrators can read any
        // round without guarding the phase first.
        _atPhase(VERIFY_PHASE);
        (uint256 verifierReward, uint256 ownerReward,, uint256 ownerDistributed, uint256 ownerRemaining, bool claimed) =
            _primaryAccounting(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, GROUP_ID);
        require(
            verifierReward == 0 && ownerReward == 0 && ownerDistributed == 0 && ownerRemaining == 0 && !claimed,
            "service reward projection is zero before the mint round"
        );

        (uint256 mintAmount, uint256 burnAmount, bool minted) =
            _memberAccounting(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, GROUP_ID);
        require(mintAmount == 0 && burnAmount == 0 && !minted, "base projection is zero before the mint round");

        // A never-created action is not settleable either.
        (
            uint256 strayVerifier,
            uint256 strayOwner,,
            uint256 strayDistributed,
            uint256 strayRemaining,
            bool strayClaimed
        ) = _primaryAccounting(address(token), SERVICE_ROUND, SERVICE_ACTION_ID + 99, GROUP_ID);
        require(
            strayVerifier == 0 && strayOwner == 0 && strayDistributed == 0 && strayRemaining == 0 && !strayClaimed,
            "uncreated action projects zeros"
        );
        (uint256 strayMint,, bool strayMinted) =
            _memberAccounting(address(token), SERVICE_ROUND, SERVICE_ACTION_ID + 99, GROUP_ID);
        require(strayMint == 0 && !strayMinted, "uncreated action base projection is zero");
    }

    function testActionVerifiedByAnotherMemberCountsTowardTheDivisor() external {
        _atPhase(CREATION_PHASE);
        _createServiceAction(SERVICE_ACTION_ID, 0, PRECISION / 2);
        _atPhase(JOIN_PHASE);
        _qualifyGroupOwner(GROUP_ID);
        _qualifyGroupOwner(GROUP_OWNER_B_ID);
        _qualifyVerifier(VERIFIER_ID);
        _setGroupLedger(GROUP_ACTION_ID, _ids(GROUP_ID), _amounts(60e18), VERIFIER_ID);
        _setGroupLedger(GROUP_ACTION_ID_B, _ids(GROUP_ID, GROUP_OWNER_B_ID), _amounts(40e18, 0), MEMBER2_ID);
        _armServiceReward(SERVICE_REWARD);
        _atPhase(MINT_PHASE);

        require(
            groupAction.totalGeneratedActionReward(address(token), SERVICE_ROUND) == 100e18,
            "both verified actions count toward the divisor"
        );

        (uint256 ownerMint, uint256 ownerBurn) = _settleService(GROUP_ID);
        require(ownerMint == 450e18 && ownerBurn == 0, "owner share on the full divisor");

        (uint256 verifierMint, uint256 verifierBurn) = _settleService(VERIFIER_ID);
        require(verifierMint == 270e18, "verifier earns only from the locked action");
        require(verifierBurn == 0, "verifiers never burn");

        vm.prank(GROUP_OWNER_B);
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.ZeroRewardWeight.selector,
                address(token),
                SERVICE_ACTION_ID,
                GROUP_OWNER_B_ID
            )
        );
        executor.mintMemberReward(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, GROUP_OWNER_B_ID);
    }

    function testBatchRollsBackWhenOneActionWasAlreadyMinted() external {
        _atPhase(CREATION_PHASE);
        _createServiceAction(SERVICE_ACTION_ID, 0, PRECISION / 2);
        _createServiceAction(SERVICE_ACTION_ID + 1, 0, PRECISION / 2);
        _atPhase(JOIN_PHASE);
        _qualifyGroupOwner(GROUP_ID);
        _setGroupLedger(GROUP_ACTION_ID, _ids(GROUP_ID), _amounts(GROUP_REWARD), VERIFIER_ID);
        _armServiceReward(SERVICE_REWARD);
        _setProposalReward(address(token), SERVICE_ROUND, SERVICE_ACTION_ID + 1, SERVICE_REWARD);
        token.mint(address(executor), SERVICE_REWARD);
        _atPhase(MINT_PHASE);

        _settleService(GROUP_ID);
        uint256 callsAfterFirst = mint.mintRewardCalls();

        // The already-minted action poisons the whole batch.
        uint256[] memory actionIds = _ids(SERVICE_ACTION_ID, SERVICE_ACTION_ID + 1);
        uint256[] memory rounds = _ids(SERVICE_ROUND, SERVICE_ROUND);
        vm.prank(GROUP_OWNER);
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.RewardAlreadyMinted.selector,
                address(token),
                SERVICE_ACTION_ID,
                GROUP_ID,
                SERVICE_ROUND
            )
        );
        executor.mintMemberRewards(address(token), rounds, actionIds, GROUP_ID);
        require(mint.mintRewardCalls() == callsAfterFirst, "no mint from the failed batch");

        // The untouched action still settles on its own afterwards.
        vm.prank(GROUP_OWNER);
        uint256[] memory mintAmounts =
            executor.mintMemberRewards(address(token), _ids(SERVICE_ROUND), _ids(SERVICE_ACTION_ID + 1), GROUP_ID);
        require(mintAmounts[0] == SERVICE_REWARD / 2, "the rolled back action settles afterwards");
    }

    function testProjectedRewardsMatchTheSettlementBeforeMinting() external {
        _standardScenario();

        (
            uint256 ownerVerifier,
            uint256 ownerReward,
            uint256 ownerBurned,
            uint256 ownerDistributed,
            uint256 ownerRemaining,
            bool ownerClaimed
        ) = _primaryAccounting(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, GROUP_ID);
        require(!ownerClaimed, "not claimed before the mint");
        require(ownerVerifier == 0 && ownerReward == 450e18, "owner projection");
        require(
            ownerBurned == 0 && ownerDistributed == 0 && ownerRemaining == 450e18,
            "owner keeps it all without partners"
        );

        (
            uint256 verifierVerifier,
            uint256 verifierOwner,,
            uint256 verifierDistributed,
            uint256 verifierRemaining,
            bool verifierClaimed
        ) = _primaryAccounting(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, VERIFIER_ID);
        require(!verifierClaimed && verifierVerifier == 450e18, "verifier projection");
        require(verifierOwner == 0 && verifierDistributed == 0 && verifierRemaining == 0, "verifier has no owner side");

        (uint256 projectedMint, uint256 projectedBurn, bool projectedMinted) =
            _memberAccounting(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, GROUP_ID);
        require(!projectedMinted && projectedMint == 450e18 && projectedBurn == 0, "ledger projection");

        (uint256 mintAmount, uint256 burnAmount) = _settleService(GROUP_ID);
        require(mintAmount == projectedMint && burnAmount == projectedBurn, "projection matched the payout exactly");
    }

    function _assertSelectorReverts(bytes memory callData) private {
        (bool succeeded,) = address(executor).call(callData);
        require(!succeeded, "removed service surface still callable");
    }
}
