// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IMint, ProposalRewardStatus} from "@core/interfaces/IMint.sol";
import {IGroupServiceExecutorErrors, ServiceActionInfo} from "../src/interfaces/IGroupServiceExecutor.sol";
import {GroupServiceTestBase} from "./GroupServiceTestBase.sol";

contract GroupServiceActionDiscoveryTest is GroupServiceTestBase {
    function testOnlyAcceptedPositiveVotesIndexConfiguredServices() external {
        _createServiceAction(SERVICE_ACTION_ID, 0, PRECISION / 2);
        vm.prank(address(submit));
        executor.onProposalSubmitted(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, MEMBER1_ID, "");
        _vote(address(token), SERVICE_ACTION_ID, 0);
        _vote(address(token), SERVICE_ACTION_ID_B, 1);

        vm.prank(executor.VOTE_ADDRESS());
        vm.expectRevert(abi.encodeWithSelector(IGroupServiceExecutorErrors.UnexpectedVoteData.selector));
        executor.onProposalVoted(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, MEMBER1_ID, 1, hex"01");

        (ServiceActionInfo[] memory infos, uint256 totalCount) = _page(address(token), 0, 10, false);
        require(totalCount == 0 && infos.length == 0, "no accepted vote");
        (infos, totalCount) = _page(address(0), 0, 10, false);
        require(totalCount == 0 && infos.length == 0, "unknown proposal has no action community");
    }

    function testFirstVotesOrderLocalAndCrossCommunityServicesByProposalKey() external {
        address actionToken = address(childToken);
        _createServiceActionOn(address(token), actionToken, SERVICE_ACTION_ID, 0, PRECISION / 2);
        _createServiceActionOn(address(token), actionToken, SERVICE_ACTION_ID_B, 0, PRECISION / 2);
        _createServiceActionOn(actionToken, actionToken, SERVICE_ACTION_ID, 0, PRECISION / 2);
        _createServiceActionOn(address(grandChildToken), address(token), SERVICE_ACTION_ID, 0, PRECISION / 2);

        _vote(address(token), SERVICE_ACTION_ID_B, 2);
        _vote(address(grandChildToken), SERVICE_ACTION_ID, 3);
        _vote(actionToken, SERVICE_ACTION_ID, 1);
        _vote(address(token), SERVICE_ACTION_ID, 4);
        _vote(address(token), SERVICE_ACTION_ID_B, 5);
        _setProposalReward(SERVICE_ROUND, SERVICE_ACTION_ID, 101);
        _setProposalReward(SERVICE_ROUND, SERVICE_ACTION_ID_B, 102);
        _setProposalReward(actionToken, SERVICE_ROUND, SERVICE_ACTION_ID, 103);
        mint.setProposalReward(address(grandChildToken), SERVICE_ROUND, SERVICE_ACTION_ID, 104, ProposalRewardStatus.Minted);

        (ServiceActionInfo[] memory infos, uint256 totalCount) = _page(actionToken, 0, 2, false);
        require(totalCount == 3 && infos.length == 2, "first page");
        _assertEntry(infos[0], address(token), SERVICE_ACTION_ID_B, 102);
        _assertEntry(infos[1], actionToken, SERVICE_ACTION_ID, 103);
        (infos, totalCount) = _page(actionToken, 2, 2, false);
        require(totalCount == 3 && infos.length == 1, "partial last page");
        _assertEntry(infos[0], address(token), SERVICE_ACTION_ID, 101);

        (infos, totalCount) = _page(actionToken, 0, 2, true);
        require(totalCount == 3 && infos.length == 2, "reverse page");
        _assertEntry(infos[0], address(token), SERVICE_ACTION_ID, 101);
        _assertEntry(infos[1], actionToken, SERVICE_ACTION_ID, 103);
        (infos, totalCount) = _page(address(token), 0, 10, false);
        require(totalCount == 1 && infos.length == 1, "separate action community");
        _assertEntry(infos[0], address(grandChildToken), SERVICE_ACTION_ID, 104);
    }

    function testPagesReadOnlyRequestedBudgetsAndAlwaysReturnTheFullCount() external {
        _createServiceAction(SERVICE_ACTION_ID, 0, PRECISION / 2);
        _createServiceAction(SERVICE_ACTION_ID_B, 0, PRECISION / 2);
        _vote(address(token), SERVICE_ACTION_ID, 1);
        _vote(address(token), SERVICE_ACTION_ID_B, 1);

        vm.expectCall(address(mint), abi.encodeWithSelector(IMint.proposalRewardSettlement.selector), 1);
        (ServiceActionInfo[] memory infos, uint256 totalCount) = _page(address(token), 0, 0, false);
        require(totalCount == 2 && infos.length == 0, "zero limit");
        (infos, totalCount) = _page(address(token), 2, 1, false);
        require(totalCount == 2 && infos.length == 0, "offset at end");
        (infos, totalCount) = _page(address(token), type(uint256).max, 1, true);
        require(totalCount == 2 && infos.length == 0, "offset past end");
        (infos, totalCount) = _page(address(token), 1, type(uint256).max, true);
        require(totalCount == 2 && infos.length == 1, "reverse offset and oversized limit");
        _assertEntry(infos[0], address(token), SERVICE_ACTION_ID, 0);
    }

    function _vote(address serviceTokenAddress, uint256 actionId, uint256 voteAmount) private {
        vm.prank(executor.VOTE_ADDRESS());
        executor.onProposalVoted(serviceTokenAddress, SERVICE_ROUND, actionId, MEMBER1_ID, voteAmount, "");
    }

    function _page(address actionToken, uint256 offset, uint256 limit, bool reverse)
        private
        view
        returns (ServiceActionInfo[] memory infos, uint256 totalCount)
    {
        return executor.votedServiceActionInfosByActionTokenAddress(actionToken, SERVICE_ROUND, offset, limit, reverse);
    }

    function _assertEntry(
        ServiceActionInfo memory info,
        address serviceTokenAddress,
        uint256 actionId,
        uint256 rewardAmount
    ) private pure {
        require(info.serviceTokenAddress == serviceTokenAddress, "service token");
        require(info.serviceActionId == actionId, "service action id");
        require(info.rewardAmount == rewardAmount, "reward amount");
    }
}
