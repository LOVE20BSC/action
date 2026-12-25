// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IActionParticipationIndexes} from "../src/interfaces/IActionParticipationIndexes.sol";
import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {LpExecutorTestBase} from "./LpExecutorTestBase.sol";

contract LpParticipationIndexesTest is LpExecutorTestBase {
    function testMembershipFollowsBalanceAndFreezesAtEndOfRound() external {
        _join(1, 10e18);
        _join(1, 5e18);
        _withdraw(1, 5e18);
        _assertJoinedAction(ACTION_ID);
        _assertRoundMember(2, 1);

        _atPhase(4);
        _withdraw(1, 10e18);
        _assertNoParticipation(3);
        _assertRoundMember(2, 1);

        _join(1, 4e18);
        _assertJoinedAction(ACTION_ID);
        _assertRoundMember(3, 1);

        _atPhase(5);
        _exit(1);
        _assertNoParticipation(4);
        _assertRoundMember(3, 1);
    }

    function testCurrentActionsArePagedAndScopedToCommunityAndMember() external {
        _createActionWithConfig(SECOND_ACTION_ID, 0);
        address otherTokenAddress = address(lpBaseToken);
        _createActionOnAtCreationPhase(otherTokenAddress, ACTION_ID, 0, address(joinToken));
        _join(ACTION_ID, 1, 1e18);
        _join(SECOND_ACTION_ID, 1, 1e18);
        vm.prank(MEMBER2);
        lpExecutor.join(otherTokenAddress, ACTION_ID, 2, 1e18);

        (uint256[] memory ids, uint256 total) = _indexes().currentActionIdsByMemberId(address(token), 1, 0, 1, true);
        require(total == 2 && ids.length == 1 && ids[0] == SECOND_ACTION_ID, "reverse action page");
        (ids, total) = _indexes().currentActionIdsByMemberId(address(token), 1, 1, type(uint256).max, true);
        require(total == 2 && ids.length == 1 && ids[0] == ACTION_ID, "reverse action page with offset");
        (ids, total) = _indexes().currentActionIdsByMemberId(address(token), 1, 0, 0, false);
        require(total == 2 && ids.length == 0, "action count only");
        (ids, total) = _indexes().currentActionIdsByMemberId(address(token), 1, type(uint256).max, 1, true);
        require(total == 2 && ids.length == 0, "action offset out of bounds");
        (ids, total) = _indexes().currentActionIdsByMemberId(otherTokenAddress, 1, 0, 1, false);
        require(total == 0 && ids.length == 0, "no participation in other community");
        (ids, total) = _indexes().memberIdsByActionId(otherTokenAddress, 2, ACTION_ID, 0, 5, false);
        require(total == 1 && ids.length == 1 && ids[0] == 2, "other community has its own action members");

        _exit(ACTION_ID, 1);
        _assertJoinedAction(SECOND_ACTION_ID);
        (ids, total) = _indexes().memberIdsByActionId(otherTokenAddress, 2, ACTION_ID, 0, 5, false);
        require(total == 1 && ids.length == 1 && ids[0] == 2, "other community is unaffected by exit");
    }

    function testRoundMembersArePagedWithRoundGuardAndFrozenOrder() external {
        _join(1, 1e18);
        _join(2, 1e18);
        _join(3, 1e18);

        (uint256[] memory ids, uint256 total) =
            _indexes().memberIdsByActionId(address(token), 2, ACTION_ID, 0, 2, false);
        require(total == 3 && ids.length == 2 && ids[0] == 1 && ids[1] == 2, "forward member page");
        (ids, total) = _indexes().memberIdsByActionId(address(token), 2, ACTION_ID, 1, type(uint256).max, true);
        require(total == 3 && ids.length == 2 && ids[0] == 2 && ids[1] == 1, "reverse bounded member page");
        (ids, total) = _indexes().memberIdsByActionId(address(token), 2, ACTION_ID, 0, 0, false);
        require(total == 3 && ids.length == 0, "member count only");
        (ids, total) = _indexes().memberIdsByActionId(address(token), 2, ACTION_ID, 3, 10, false);
        require(total == 3 && ids.length == 0, "member offset at end");
        (ids, total) = _indexes().memberIdsByActionId(address(token), 0, ACTION_ID, 0, 10, true);
        require(total == 0 && ids.length == 0, "round zero");
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, 3, 2));
        _indexes().memberIdsByActionId(address(token), 3, ACTION_ID, 0, 0, false);

        _atPhase(5);
        _exit(1);
        (ids, total) = _indexes().memberIdsByActionId(address(token), 4, ACTION_ID, 0, 1, false);
        require(total == 2 && ids.length == 1 && ids[0] == 3, "current order after swap and pop");
        (ids, total) = _indexes().memberIdsByActionId(address(token), 3, ACTION_ID, 0, 1, false);
        require(total == 3 && ids.length == 1 && ids[0] == 1, "unmodified round inherited the prior snapshot");
        (ids, total) = _indexes().memberIdsByActionId(address(token), 2, ACTION_ID, 0, 1, false);
        require(total == 3 && ids.length == 1 && ids[0] == 1, "prior round retains its order");
    }

    function _assertJoinedAction(uint256 actionId) internal view {
        (uint256[] memory actionIds, uint256 totalCount) =
            _indexes().currentActionIdsByMemberId(address(token), 1, 0, 5, false);
        require(totalCount == 1 && actionIds.length == 1 && actionIds[0] == actionId, "member's only action");
    }

    function _assertRoundMember(
        uint256 round,
        uint256 memberId
    ) internal view {
        (uint256[] memory memberIds, uint256 totalCount) =
            _indexes().memberIdsByActionId(address(token), round, ACTION_ID, 0, 5, false);
        require(totalCount == 1 && memberIds.length == 1 && memberIds[0] == memberId, "action's only member");
    }

    function _assertNoParticipation(uint256 round) internal view {
        (uint256[] memory actionIds, uint256 actionCount) =
            _indexes().currentActionIdsByMemberId(address(token), 1, 0, 5, false);
        (uint256[] memory memberIds, uint256 memberCount) =
            _indexes().memberIdsByActionId(address(token), round, ACTION_ID, 0, 5, false);
        require(actionCount == 0 && actionIds.length == 0, "empty current action page");
        require(memberCount == 0 && memberIds.length == 0, "empty round member page");
    }

    function _indexes() internal view returns (IActionParticipationIndexes) {
        return IActionParticipationIndexes(address(lpExecutor));
    }
}
