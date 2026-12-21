// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {ProposalRewardStatus} from "@core/interfaces/IMint.sol";
import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {MemberRewardStatus} from "../src/interfaces/IMemberRewardExecutor.sol";
import {GroupServiceTestBase} from "./GroupServiceTestBase.sol";

contract GroupServiceExecutorCancellationTest is GroupServiceTestBase {
    function testEmptySourceRoundCanBeCancelledOnceMintWindowOpens() public {
        _createServiceAction(SERVICE_ACTION_ID, 0, 5e17);
        _setProposalReward(SERVICE_ROUND, SERVICE_ACTION_ID, SERVICE_REWARD);

        _atPhase(VERIFY_PHASE);
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.RoundAfterMintWindow.selector,
                SERVICE_ROUND,
                SERVICE_ROUND - 1
            )
        );
        executor.cancelProposalReward(address(token), SERVICE_ROUND, SERVICE_ACTION_ID);

        _atPhase(MINT_PHASE);
        vm.prank(address(0xBEEF));
        executor.cancelProposalReward(address(token), SERVICE_ROUND, SERVICE_ACTION_ID);

        (, ProposalRewardStatus status) =
            mint.proposalRewardSettlement(address(token), SERVICE_ROUND, SERVICE_ACTION_ID);
        require(status == ProposalRewardStatus.Cancelled, "terminal empty service round cancelled");
        require(mint.cancelRewardCalls() == 1, "executor cancelled once");
        require(mint.lastCancelCaller() == address(executor), "Mint sees the executor as caller");

        vm.prank(MEMBER1);
        executor.cancelProposalReward(address(token), SERVICE_ROUND, SERVICE_ACTION_ID);
        require(mint.cancelRewardCalls() == 1, "repeated cancellation is a Core no-op");
    }

    function testPositiveSourceRewardBlocksCancellation() public {
        _createServiceAction(SERVICE_ACTION_ID, 0, 5e17);
        _setGroupLedger(GROUP_ACTION_ID, _ids(GROUP_ID), _amounts(GROUP_REWARD), VERIFIER_ID);
        _atPhase(MINT_PHASE);

        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.ProposalRewardStillClaimable.selector,
                address(token),
                SERVICE_ROUND,
                SERVICE_ACTION_ID
            )
        );
        executor.cancelProposalReward(address(token), SERVICE_ROUND, SERVICE_ACTION_ID);
        require(mint.cancelRewardCalls() == 0, "positive source reward never reaches Core cancellation");
    }

    function testPositiveSourceRewardWithOnlyZeroMemberSharesBlocksCancellation() public {
        _createServiceAction(SERVICE_ACTION_ID, 0, 5e17);
        _qualifyGroupOwner(GROUP_ID);
        _qualifyVerifier(VERIFIER_ID);
        _setGroupLedger(GROUP_ACTION_ID, _ids(GROUP_ID), _amounts(1), VERIFIER_ID);
        _armServiceReward(1);
        _atPhase(MINT_PHASE);

        require(
            groupAction.totalGeneratedActionReward(address(token), SERVICE_ROUND) == 1,
            "source community registered one unit"
        );
        (uint256 ownerPending, uint256 ownerMinted, MemberRewardStatus ownerStatus) =
            executor.groupOwnerReward(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, GROUP_ID);
        (uint256 verifierPending, uint256 verifierMinted, MemberRewardStatus verifierStatus) =
            executor.verifierReward(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, VERIFIER_ID);
        require(
            ownerPending == 0 && ownerMinted == 0 && ownerStatus == MemberRewardStatus.Unavailable,
            "group owner share rounds to zero"
        );
        require(
            verifierPending == 0 && verifierMinted == 0 && verifierStatus == MemberRewardStatus.Unavailable,
            "public verifier share rounds to zero"
        );

        vm.prank(GROUP_OWNER);
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.MemberRewardRoundedToZero.selector,
                address(token),
                SERVICE_ROUND,
                GROUP_ID
            )
        );
        executor.mintMemberReward(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, GROUP_ID);
        vm.prank(VERIFIER);
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.MemberRewardRoundedToZero.selector,
                address(token),
                SERVICE_ROUND,
                VERIFIER_ID
            )
        );
        executor.mintMemberReward(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, VERIFIER_ID);

        vm.prank(address(0xBEEF));
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.ProposalRewardStillClaimable.selector,
                address(token),
                SERVICE_ROUND,
                SERVICE_ACTION_ID
            )
        );
        executor.cancelProposalReward(address(token), SERVICE_ROUND, SERVICE_ACTION_ID);
    }
}
