// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {ExecutorCoreIntegrationFixture} from "./ExecutorCoreIntegration.t.sol";
import {GroupActionExecutor} from "../../src/GroupActionExecutor.sol";
import {GroupManager} from "../../src/GroupManager.sol";
import {GroupMemberRelation} from "../../src/GroupMemberRelation.sol";
import {GroupServiceExecutor} from "../../src/GroupServiceExecutor.sol";
import {GroupActionCreationParams} from "../../src/interfaces/IGroupActionExecutor.sol";
import {GroupConfig} from "../../src/interfaces/IGroupActionManager.sol";
import {
    GroupServiceCreationParams,
    IGroupServiceExecutorErrors,
    IGroupServiceExecutorEvents
} from "../../src/interfaces/IGroupServiceExecutor.sol";
import {MemberRewardStatus} from "../../src/interfaces/IMemberRewardExecutor.sol";

contract GroupServiceIndirectProviderTest is ExecutorCoreIntegrationFixture, IGroupServiceExecutorEvents {
    uint256 private constant GROUP_ID = 1;
    uint256 private constant PROVIDER_ID = 2;
    uint256 private constant PRECISION = 1e18;

    struct Rewards {
        uint256 direct;
        uint256 indirect;
        uint256 downstream;
        uint256 partnership;
        uint256 burn;
    }

    GroupActionExecutor private group;
    GroupServiceExecutor private service;
    uint256 private round;
    uint256 private sourceActionId;
    uint256 private serviceActionId;
    uint256 private indirectOnlyActionId;
    uint256 private upstreamId;
    uint256 private actorId;

    function setUp() public {
        _setUpProtocol(1, 0);
        groupManager = new GroupManager(address(mint));
        group = new GroupActionExecutor(
            address(mint), address(groupManager), address(new GroupMemberRelation(address(groupManager)))
        );
        service = new GroupServiceExecutor(address(group));
        round = phase.currentPhase();
        vm.startPrank(member1);
        (upstreamId,) = memberNFT.mint("Upstream");
        stake.stakeLiquidity(address(token), 100, 100, PROMISED_WAITING_PHASES, upstreamId, type(uint256).max);
        (actorId,) = memberNFT.mint("Actor");
        token.approve(address(group), type(uint256).max);
        token.approve(address(groupManager), type(uint256).max);
        vm.stopPrank();
        vm.prank(member2);
        token.approve(address(group), type(uint256).max);

        _createAndVote();
        _advancePhase();
        _joinSource();
        _advancePhase();
        _verifySource();
        _advancePhase();
    }

    function testBothTiersShareOneClaimAndUnassignedShareEntersPartnershipBudget() external {
        Rewards memory expected = _mixedRewards();
        uint256 combined = expected.direct + expected.indirect;
        require(expected.direct > 0 && expected.indirect > 0 && expected.burn > 0, "fixture covers both tiers and cap");

        _assertProviderQuote(serviceActionId, upstreamId, combined, false);
        _assertProviderQuote(serviceActionId, PROVIDER_ID, expected.downstream, false);
        _assertProviderQuote(serviceActionId, GROUP_ID, 0, false);
        _assertProviderPage(serviceActionId);

        (uint256 partnerAmount, bool minted) = service.partnerRewardBySourceActionIdByGroupId(
            address(token), round, serviceActionId, sourceActionId, GROUP_ID, actorId
        );
        require(partnerAmount == expected.partnership / 2 && !minted, "unassigned second hop goes to partners");

        vm.expectEmit(true, true, true, true, address(service));
        emit ProviderPaid({
            serviceTokenAddress: address(token),
            serviceActionId: serviceActionId,
            round: round,
            groupId: GROUP_ID,
            sourceTokenAddress: address(token),
            sourceActionId: sourceActionId,
            providerId: upstreamId,
            amount: combined
        });
        vm.prank(member1);
        uint256[] memory paid = service.mintProviderRewards(
            address(token), round, serviceActionId, upstreamId, _single(sourceActionId), _single(GROUP_ID)
        );
        require(paid.length == 1 && paid[0] == combined, "one payment includes both tiers");
        _assertProviderQuote(serviceActionId, upstreamId, combined, true);
        _assertProviderPage(serviceActionId);
        (uint256 pending, uint256 alreadyPaid, MemberRewardStatus status) =
            service.providerReward(address(token), round, serviceActionId, upstreamId);
        require(pending == 0 && alreadyPaid == combined && status == MemberRewardStatus.Settled, "one recorded share");

        uint256 supplyBefore = token.totalSupply();
        vm.prank(member1);
        require(
            service.mintGroupOwnerReward(address(token), round, serviceActionId, GROUP_ID)
                == expected.partnership - partnerAmount,
            "owner receives the remainder after partnership distribution"
        );
        require(supplyBefore - token.totalSupply() == expected.burn, "owner burn reconciles after the provider claims");
        vm.prank(member1);
        require(service.mintPartnerReward(address(token), round, serviceActionId, actorId) == partnerAmount);
        vm.prank(member2);
        require(service.mintProviderReward(address(token), round, serviceActionId, PROVIDER_ID) == expected.downstream);
        vm.prank(member2);
        uint256 verifierPaid = service.mintVerifierReward(address(token), round, serviceActionId, PROVIDER_ID);
        (uint256 totalBudget,) = _proposalReward(address(token), round, serviceActionId);
        require(
            combined + expected.downstream + expected.partnership + expected.burn + verifierPaid
                    + token.balanceOf(address(service)) == totalBudget,
            "both tiers and all other roles reconcile to the service budget"
        );
    }

    function testIndirectOnlyServiceCanPayThroughCombinedMemberClaim() external {
        (uint256 sourceReward,) = _proposalReward(address(token), round, sourceActionId);
        (uint256 serviceReward,) = _proposalReward(address(token), round, indirectOnlyActionId);
        uint256 expected = (serviceReward / 2) * (sourceReward * 3 / 10) / sourceReward;
        require(expected != 0, "fixture has a payable indirect-only share");

        _assertProviderPage(indirectOnlyActionId);
        _assertProviderQuote(indirectOnlyActionId, upstreamId, expected, false);
        _assertProviderQuote(indirectOnlyActionId, PROVIDER_ID, 0, false);
        (uint256 pending,,) = service.memberReward(address(token), round, indirectOnlyActionId, upstreamId);
        require(pending == expected, "member quote includes indirect-only payout");

        address newHolder = address(0xCAFE);
        vm.prank(member1);
        memberNFT.transferFrom(member1, newHolder, upstreamId);
        vm.prank(newHolder);
        require(
            service.mintMemberReward(address(token), round, indirectOnlyActionId, upstreamId) == expected,
            "current NFT holder receives the indirect-only payout"
        );
        require(token.balanceOf(newHolder) == expected, "payout transferred");
        vm.expectRevert(
            abi.encodeWithSelector(
                IGroupServiceExecutorErrors.ProviderRewardAlreadyMinted.selector,
                address(token),
                indirectOnlyActionId,
                round,
                sourceActionId,
                GROUP_ID,
                upstreamId
            )
        );
        vm.prank(newHolder);
        service.mintProviderRewardBySourceActionIdByGroupId(
            address(token), round, indirectOnlyActionId, sourceActionId, GROUP_ID, upstreamId
        );
    }

    function _createAndVote() private {
        sourceActionId = _submitActionProposal(
            GROUP_ID,
            "Source",
            address(group),
            abi.encode(
                GroupActionCreationParams(address(token), 0, PRECISION, 0, 0, 0.9e18, 2, new string[](0), new string[](0))
            )
        );
        serviceActionId = _submitActionProposal(
            PROVIDER_ID,
            "Two tiers",
            address(service),
            abi.encode(GroupServiceCreationParams(address(token), 0.5e18, 0.5e18, _ratios(0.2e18, 0.1e18)))
        );
        indirectOnlyActionId = _submitActionProposal(
            upstreamId,
            "Indirect only",
            address(service),
            abi.encode(GroupServiceCreationParams(address(token), 0, 0.5e18, _ratios(0, PRECISION)))
        );
        vm.prank(member2);
        group.joinVerifierCandidate(address(token), sourceActionId, PROVIDER_ID, "Verifier");
        _voteOne(GROUP_ID, sourceActionId, 60, abi.encode(PROVIDER_ID));
        _voteOne(GROUP_ID, serviceActionId, 90, "");
        _voteOne(GROUP_ID, indirectOnlyActionId, 50, "");
    }

    function _joinSource() private {
        vm.prank(member1);
        groupManager.activateGroup(address(token), sourceActionId, GROUP_ID, abi.encode(GroupConfig("Group", 0, 1, 0, 0)));
        _join(upstreamId, 5, 0);
        vm.prank(member1);
        group.addProviderQuota(address(token), sourceActionId, GROUP_ID, upstreamId, _single(PROVIDER_ID), _single(2));
        _join(PROVIDER_ID, 2, upstreamId);
        _join(PROVIDER_ID, 3, 0);
        vm.prank(member2);
        group.addProviderQuota(address(token), sourceActionId, GROUP_ID, PROVIDER_ID, _single(actorId), _single(3));
        _join(actorId, 3, PROVIDER_ID);
        _join(GROUP_ID, 2, 0);
    }

    function _join(uint256 memberId, uint256 amount, uint256 providerId) private {
        vm.prank(memberNFT.ownerOf(memberId));
        group.join(address(token), sourceActionId, GROUP_ID, memberId, amount, providerId, new string[](0));
    }

    function _verifySource() private {
        vm.prank(member1);
        service.setPartners(
            address(token), sourceActionId, GROUP_ID, _single(actorId), _single(0.5e18), new string[](1)
        );
        vm.prank(member2);
        group.submitOriginScores(address(token), sourceActionId, PROVIDER_ID, GROUP_ID, 0, _single(60));
        uint256[] memory scores = new uint256[](3);
        // Keep the four participants' original weighted contributions after adding own funds.
        scores[0] = 40;
        scores[1] = 100;
        scores[2] = 100;
        vm.prank(member2);
        group.submitOriginScores(address(token), sourceActionId, PROVIDER_ID, GROUP_ID, 1, scores);
    }

    function _mixedRewards() private view returns (Rewards memory expected) {
        (uint256 sourceReward,) = _proposalReward(address(token), round, sourceActionId);
        (uint256 serviceReward,) = _proposalReward(address(token), round, serviceActionId);
        uint256 ownerRatio = stake.govPower(address(token), round + 2, GROUP_ID) * PRECISION
            / stake.totalGovPower(address(token), round + 2);
        uint256 ownerBudget = serviceReward * (ownerRatio / 2) / PRECISION;
        uint256 directBudget = ownerBudget / 5;
        uint256 indirectBudget = ownerBudget / 10;
        expected.direct = directBudget * (sourceReward * 2 / 10) / sourceReward;
        expected.indirect = indirectBudget * (sourceReward * 3 / 10) / sourceReward;
        expected.downstream = directBudget * (sourceReward * 3 / 10) / sourceReward;
        expected.partnership = ownerBudget - directBudget - indirectBudget + directBudget * (sourceReward * 5 / 10)
            / sourceReward + indirectBudget * (sourceReward * 7 / 10) / sourceReward;
        expected.burn = serviceReward / 2 - ownerBudget;
    }

    function _assertProviderPage(uint256 actionId) private view {
        (uint256[] memory ids, uint256 total) =
            service.groupIdsWithProviderRewardByProviderId(address(token), round, actionId, upstreamId, 0, 1, false);
        require(total == 1 && ids.length == 1 && ids[0] == GROUP_ID, "source group is listed once");
        (ids, total) = service.actionIdsWithProviderRewardByGroupIdByProviderId(
            address(token), round, actionId, GROUP_ID, upstreamId, 0, 2, true
        );
        require(total == 1 && ids.length == 1 && ids[0] == sourceActionId, "source action is listed once across tiers");
    }

    function _assertProviderQuote(uint256 actionId, uint256 providerId, uint256 expected, bool paid) private view {
        (uint256 amount, bool minted) = service.providerRewardBySourceActionIdByGroupId(
            address(token), round, actionId, sourceActionId, GROUP_ID, providerId
        );
        require(amount == expected && minted == paid, "provider quote and status");
    }

    function _ratios(uint256 direct, uint256 indirect) private pure returns (uint256[] memory ratios) {
        ratios = new uint256[](2);
        ratios[0] = direct;
        ratios[1] = indirect;
    }

    function _single(uint256 value) private pure returns (uint256[] memory values) {
        values = new uint256[](1);
        values[0] = value;
    }
}
