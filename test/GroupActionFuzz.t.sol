// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {IGroupManagerErrors} from "../src/interfaces/IGroupManager.sol";
import {JoinInfo, ProviderQuotaInfo} from "../src/interfaces/IGroupJoin.sol";
import {GroupActionExecutorTestBase} from "./GroupActionExecutorTestBase.sol";

contract GroupActionFuzzTest is GroupActionExecutorTestBase {
    uint256 internal constant ACTION_2 = 22;

    function testFuzzVerifierStakeRoundTrip(uint96 stakeSeed) external {
        uint256 stake = uint256(stakeSeed);
        _createActionWith(ACTION_2, _targetDataWith(address(joinToken), ACTIVATION_STAKE, PRECISION, stake));
        token.mint(VERIFIER, stake);

        uint256 before = token.balanceOf(VERIFIER);
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), ACTION_2, VERIFIER_ID, "v");
        require(executor.verifierStake(address(token), ACTION_2, VERIFIER_ID) == stake, "stake recorded");
        require(token.balanceOf(VERIFIER) == before - stake, "stake pulled");
        require(token.balanceOf(address(executor)) == stake, "executor holds the stake");

        vm.prank(VERIFIER);
        executor.updateVerifierCandidateNextRound(address(token), ACTION_2, VERIFIER_ID, "v2");
        require(token.balanceOf(VERIFIER) == before - stake, "an edit keeps the stake amount");

        vm.prank(VERIFIER);
        executor.exitVerifierCandidate(address(token), ACTION_2, VERIFIER_ID);
        vm.prank(VERIFIER);
        executor.withdrawVerifierStake(address(token), ACTION_2, VERIFIER_ID);
        require(executor.verifierStake(address(token), ACTION_2, VERIFIER_ID) == 0, "stake cleared");
        require(token.balanceOf(VERIFIER) == before, "stake refunded");
        require(token.balanceOf(address(executor)) == 0, "executor emptied");
    }
    function testFuzzJoinAppendAndWithdrawConserveAmounts(uint96 seed1, uint96 seed2) external {
        _openJoinPhase();
        uint256 amount1 = uint256(seed1) % 100e18 + 1e18;
        uint256 amount2 = uint256(seed2) % 50e18 + 1e18;
        _fundJoinTokenFor(MEMBER1, amount1 + amount2);

        _join(MEMBER1_ID, amount1, 0);
        _join(MEMBER1_ID, amount2, 0);

        JoinInfo memory info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID);
        uint256 amount = info.ownAmount + info.providerAmount;
        require(info.joinedRound == 2 && amount == amount1 + amount2 && info.ownAmount == amount1 + amount2, "appends");

        _withdraw(MEMBER1_ID, amount2);
        info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID);
        amount = info.ownAmount + info.providerAmount;
        require(amount == amount1 && info.ownAmount == amount, "partial withdraw");
        require(
            groupJoin.joinedAmountByGroupId(address(token), 2, ACTION_ID, GROUP_ID) == amount,
            "group total tracks"
        );
        require(joinToken.balanceOf(address(groupJoin)) == amount, "balance conserved");
    }

    function testFuzzScoreDecodingAndAccumulation(uint8 scoreSeed) external {
        uint256 score = uint256(scoreSeed) % 101;
        _prepareRound();
        _atPhase(4);
        _submitScores(_scores(score), 2);

        (uint256 decoded, bool verified) = executor.originScore(address(token), 2, ACTION_ID, MEMBER1_ID);
        require(verified && decoded == score, "origin decode");
        (uint256 finalScore, bool finalVerified) = executor.finalScore(address(token), 2, ACTION_ID, MEMBER1_ID);
        require(finalVerified && finalScore == 100e18 * score, "final score");
        require(executor.totalActionFinalScore(address(token), 2, ACTION_ID) == 100e18 * score, "total accumulates");
    }

    function testFuzzSettleSplitsMatchFinalScore(uint8 score1Seed, uint8 score2Seed) external {
        uint256 score1 = uint256(score1Seed) % 101;
        uint256 score2 = uint256(score2Seed) % 101;
        _prepareRound();
        _atPhase(4);
        _submitScores(_scores(score1, score2), 2);

        uint256 final1 = 100e18 * score1;
        uint256 final2 = PROVIDER_QUOTA * score2;
        uint256 total = final1 + final2;

        _atPhase(5);
        _fundExecutor(PROPOSAL_REWARD);
        _setProposalReward(address(token), 2, ACTION_ID, PROPOSAL_REWARD);
        mint.setMintReturnAmount(PROPOSAL_REWARD);

        if (total == 0) {
            vm.prank(MEMBER1);
            vm.expectRevert(
                abi.encodeWithSelector(
                    IActionExecutorErrors.MemberRewardPoolEmpty.selector,
                    address(token),
                    2
                )
            );
            executor.mintMemberReward(address(token), 2, ACTION_ID, MEMBER1_ID);
            return;
        }

        uint256 expected1 = Math.mulDiv(PROPOSAL_REWARD, final1, total);
        uint256 expected2 = Math.mulDiv(PROPOSAL_REWARD, final2, total);

        uint256 mint1;
        if (expected1 == 0) {
            vm.prank(MEMBER1);
            if (final1 == 0) {
                vm.expectRevert(
                    abi.encodeWithSelector(
                        IActionExecutorErrors.ZeroFinalScore.selector,
                        address(token),
                        ACTION_ID,
                        MEMBER1_ID
                    )
                );
            } else {
                vm.expectRevert(
                    abi.encodeWithSelector(
                        IActionExecutorErrors.MemberRewardRoundedToZero.selector,
                        address(token),
                        2,
                        MEMBER1_ID
                    )
                );
            }
            executor.mintMemberReward(address(token), 2, ACTION_ID, MEMBER1_ID);
        } else {
            mint1 = _settle(2, MEMBER1_ID);
        }

        uint256 mint2;
        if (expected2 == 0) {
            vm.prank(MEMBER2);
            if (final2 == 0) {
                vm.expectRevert(
                    abi.encodeWithSelector(
                        IActionExecutorErrors.ZeroFinalScore.selector,
                        address(token),
                        ACTION_ID,
                        MEMBER2_ID
                    )
                );
            } else {
                vm.expectRevert(
                    abi.encodeWithSelector(
                        IActionExecutorErrors.MemberRewardRoundedToZero.selector,
                        address(token),
                        2,
                        MEMBER2_ID
                    )
                );
            }
            executor.mintMemberReward(address(token), 2, ACTION_ID, MEMBER2_ID);
        } else {
            mint2 = _settle(2, MEMBER2_ID);
        }
        require(mint1 == expected1 && mint2 == expected2, "split formula");
        require(mint1 + mint2 <= PROPOSAL_REWARD, "budget bound");
        require(token.balanceOf(MEMBER1) == expected1 && token.balanceOf(MEMBER2) == expected2, "paid out");
    }

    function testFuzzProviderQuotaUseAndRefund(uint96 grantSeed, uint96 useSeed) external {
        _openJoinPhase();
        uint256 grant = uint256(grantSeed) % 200e18 + 1e18;
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, grant);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, grant);

        // Joins respect the group's 1e18 minimum, so the fuzzed usage stays at or above it.
        uint256 use = uint256(useSeed) % (grant - 1e18 + 1) + 1e18;
        _join(MEMBER2_ID, use, PROVIDER_ID);

        (ProviderQuotaInfo[] memory grants, uint256 total) =
            groupJoin.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_ID, 0, 10, false);
        require(total == 1 && grants[0].memberId == MEMBER2_ID, "grant stays listed");
        require(grants[0].quotaAmount == grant && grants[0].usedAmount == use, "quota and used reflected");

        uint256 providerBefore = joinToken.balanceOf(PROVIDER);
        _quotaRemove(PROVIDER_ID, MEMBER2_ID);
        require(joinToken.balanceOf(PROVIDER) - providerBefore == grant, "whole grant refunded");
        require(joinToken.balanceOf(address(groupJoin)) == 0, "used part leaves with the grant");
    }

    function testFuzzSetPageBounds(uint8 offsetSeed, uint8 limitSeed) external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 1e18);
        _fundJoinTokenFor(MEMBER2, 1e18);
        _fundJoinTokenFor(PROVIDER, 1e18);
        _join(MEMBER1_ID, 1e18, 0);
        _join(MEMBER2_ID, 1e18, 0);
        _join(PROVIDER_ID, 1e18, 0);

        uint256 offset = uint256(offsetSeed) % 6;
        uint256 limit = uint256(limitSeed) % 6;
        uint256 expected;
        if (limit != 0 && offset < 3) {
            expected = limit < 3 - offset ? limit : 3 - offset;
        }

        (uint256[] memory page, uint256 total) =
            groupJoin.currentMemberIdsByGroupId(GROUP_ID, offset, limit, false);
        require(total == 3 && page.length == expected, "page bounds");
        (page, ) = groupJoin.currentMemberIdsByGroupId(GROUP_ID, offset, limit, true);
        require(page.length == expected, "reverse page bounds");
    }

    function testFuzzParticipationQueriesRejectFutureRounds(uint96 amountSeed, uint8 aheadSeed) external {
        _openJoinPhase();
        uint256 amount = uint256(amountSeed) % 100e18 + 1e18;
        _fundJoinTokenFor(MEMBER1, amount);
        _join(MEMBER1_ID, amount, 0);

        require(groupJoin.joinedAmountByMemberId(address(token), 2, ACTION_ID, MEMBER1_ID) == amount, "current");
        uint256 ahead = uint256(aheadSeed) % 10 + 3;
        bytes memory expected = abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, ahead, 2);
        vm.expectRevert(expected);
        groupJoin.joinedAmountByMemberId(address(token), ahead, ACTION_ID, MEMBER1_ID);
        vm.expectRevert(expected);
        groupJoin.joinedAmountByActionId(address(token), ahead, ACTION_ID);
        vm.expectRevert(expected);
        groupJoin.joinInfo(address(token), ahead, ACTION_ID, MEMBER1_ID);
        vm.expectRevert(expected);
        groupJoin.joinedAmountByGroupId(address(token), ahead, ACTION_ID, GROUP_ID);
        vm.expectRevert(expected);
        groupJoin.groupIdsByActionId(address(token), ahead, ACTION_ID, 0, 10, false);
        vm.expectRevert(expected);
        groupJoin.memberIdsByGroupId(address(token), ahead, ACTION_ID, GROUP_ID, 0, 10, false);
        vm.expectRevert(expected);
        groupJoin.memberPosition(address(token), ahead, ACTION_ID, MEMBER1_ID);
        vm.expectRevert(expected);
        groupJoin.memberAmountsByGroupId(address(token), ahead, ACTION_ID, GROUP_ID, 0, 10, false);
        vm.expectRevert(expected);
        groupJoin.verificationInfosByRound(address(token), ahead, ACTION_ID, MEMBER1_ID);
        vm.expectRevert(expected);
        executor.originScore(address(token), ahead, ACTION_ID, MEMBER1_ID);
        vm.expectRevert(expected);
        executor.finalScore(address(token), ahead, ACTION_ID, MEMBER1_ID);
        require(executor.verifiedMemberCount(address(token), ahead, ACTION_ID, GROUP_ID) == 0, "future count");
        require(!executor.isRoundVerified(address(token), ahead, ACTION_ID), "future verification");
        uint256 aheadPhase = ahead + 1;
        bytes memory expectedPhase =
            abi.encodeWithSelector(IGroupManagerErrors.PhaseNotStarted.selector, aheadPhase, 3);
        vm.expectRevert(expectedPhase);
        groupManager.totalActivationStakeByPhase(address(token), aheadPhase);
        vm.expectRevert(expectedPhase);
        groupManager.activationStakeByPhaseByGroupId(address(token), aheadPhase, GROUP_ID);
        vm.expectRevert(expectedPhase);
        groupManager.groupDescriptionByPhase(address(token), ACTION_ID, GROUP_ID, aheadPhase);
    }

    function _scores(uint256 a) internal pure returns (uint256[] memory out) {
        out = new uint256[](1);
        out[0] = a;
    }

    function _scores(uint256 a, uint256 b) internal pure returns (uint256[] memory out) {
        out = new uint256[](2);
        out[0] = a;
        out[1] = b;
    }
}
