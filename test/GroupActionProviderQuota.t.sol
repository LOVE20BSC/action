// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {IGroupJoinErrors, JoinInfo, ProviderQuotaInfo} from "../src/interfaces/IGroupJoin.sol";
import {IGroupManagerErrors} from "../src/interfaces/IGroupManager.sol";
import {GroupJoin} from "../src/GroupJoin.sol";
import {GroupActionExecutorTestBase, GroupActionExecutorVm} from "./GroupActionExecutorTestBase.sol";
import {MockGroupActionToken} from "./mocks/GroupActionExecutorMocks.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

contract EmptySupplyResponse {
    function totalSupply() external pure {}
}

contract QuotaCallbackToken is ERC20 {
    GroupJoin private immutable GROUP_JOIN;
    bytes private _callback;
    uint256 public callbackAttempts;

    constructor(GroupJoin groupJoin) ERC20("Quota Callback", "QCB") {
        GROUP_JOIN = groupJoin;
    }

    function mint(address recipient, uint256 amount) external {
        _mint(recipient, amount);
    }

    function setCallback(bytes calldata callback) external {
        _callback = callback;
    }

    function transfer(address recipient, uint256 amount) public override returns (bool) {
        _attemptCallback();
        return super.transfer(recipient, amount);
    }

    function transferFrom(address sender, address recipient, uint256 amount) public override returns (bool) {
        _attemptCallback();
        return super.transferFrom(sender, recipient, amount);
    }

    function _attemptCallback() private {
        if (_callback.length == 0) return;
        ++callbackAttempts;
        (bool success, bytes memory reason) = address(GROUP_JOIN).call(_callback);
        require(!success && bytes4(reason) == ReentrancyGuard.ReentrancyGuardReentrantCall.selector, "reentrancy guard");
    }
}

contract GroupActionProviderQuotaTest is GroupActionExecutorTestBase {
    uint256 private constant OTHER_ACTION = ACTION_ID + 1;

    function testQuotaBeforeCreationAndBeforeFirstJoinRound() external {
        _deployFreshExecutor();
        _atPhase(1);
        _fundJoinTokenFor(GROUP_OWNER, 3e18);
        _grantQuota(GROUP_ID, MEMBER1_ID, 1);
        _grantQuota(GROUP_ID, MEMBER1_ID, 2);
        (address[] memory tokens, uint256 count) = groupJoin.quotaTokenAddressesByMemberId(MEMBER1_ID, 0, 5, false);
        require(count == 1 && tokens[0] == address(joinToken), "discover token before first join");
        (uint256[] memory groups, uint256 groupCount) = groupJoin.quotaGroupIdsByMemberId(
            MEMBER1_ID, tokens[0], 0, 5, false
        );
        require(groupCount == 1 && groups[0] == GROUP_ID, "discover group before first join");
        ProviderQuotaInfo[] memory page;
        (page, count) = groupJoin.providerQuotasByMemberId(
            MEMBER1_ID, tokens[0], groups[0], 0, 5, false
        );
        require(count == 1 && page.length == 1, "top-up keeps one grant");
        ProviderQuotaInfo memory quota = page[0];
        require(quota.memberId == MEMBER1_ID && quota.groupId == GROUP_ID && quota.providerId == GROUP_ID, "grant identities");
        require(quota.quotaTokenAddress == address(joinToken), "grant token");
        require(quota.quotaAmount == 3 && quota.usedAmount == 0 && quota.unusedAmount == 3, "unused before joining");
        require(quota.boundTokenAddress == address(0) && !executor.isGroupMember(GROUP_ID, MEMBER1_ID), "no action or participation");
        require(!groupMemberRelation.hasRelation(GROUP_ID, MEMBER1_ID), "no permanent relation");
        vm.prank(GROUP_OWNER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, GROUP_ID, _ids(MEMBER1_ID), _ids(1));
        _quotaRemove(GROUP_ID, MEMBER1_ID);
        (, count) = groupJoin.quotaTokenAddressesByMemberId(MEMBER1_ID, 0, 1, false);
        require(count == 0 && joinToken.balanceOf(GROUP_OWNER) == 3e18, "refund before first round");

        _grantQuota(GROUP_ID, MEMBER1_ID, 3e18);
        _atPhase(2);
        _createAction(ACTION_ID);
        _openJoinPhase();
        _join(MEMBER1_ID, 1e18, GROUP_ID);
        require(_ownerQuota(MEMBER1_ID).usedAmount == 1e18, "grant works on a later action");
    }

    function testQuotaRejectsInvalidTokenAddresses() external {
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.ZeroQuotaTokenAddress.selector));
        vm.prank(GROUP_OWNER);
        groupJoin.addProviderQuotas(address(0), GROUP_ID, GROUP_ID, _ids(MEMBER1_ID), _ids(1));
        _assertInvalidQuotaToken(MEMBER1);
        _assertInvalidQuotaToken(address(groupManager));
        _assertInvalidQuotaToken(address(new EmptySupplyResponse()));
    }

    function _assertInvalidQuotaToken(address asset) private {
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.InvalidQuotaTokenAddress.selector, asset));
        vm.prank(GROUP_OWNER);
        groupJoin.addProviderQuotas(asset, GROUP_ID, GROUP_ID, _ids(MEMBER1_ID), _ids(1));
    }

    function testQuotaPagesShareOneRecordAndPruneEmptyBranches() external {
        _openJoinPhase();
        memberNFT.setOwner(GROUP_B_ID, GROUP_OWNER);
        _activateGroupWith(GROUP_B_ID, "group");
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _establishProvider(GROUP_B_ID, PROVIDER_ID);
        _fundJoinTokenFor(GROUP_OWNER, 1e18);
        _fundJoinTokenFor(PROVIDER, 9e18);
        _fundTokenFor(PROVIDER, 4e18);
        _grantQuota(GROUP_ID, MEMBER1_ID, 1e18);
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 2e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 3e18);
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 1e18);
        vm.prank(PROVIDER);
        groupJoin.addProviderQuotas(address(joinToken), GROUP_B_ID, PROVIDER_ID, _ids(MEMBER1_ID), _ids(3e18));
        vm.prank(PROVIDER);
        groupJoin.addProviderQuotas(address(token), GROUP_ID, PROVIDER_ID, _ids(MEMBER1_ID), _ids(4e18));
        _join(MEMBER1_ID, 2e18, PROVIDER_ID);
        _assertTokenAndGroupPages();
        _assertQuotaPages();

        _quotaRemove(GROUP_ID, MEMBER1_ID);
        (ProviderQuotaInfo[] memory page, uint256 count) = groupJoin.providerQuotasByMemberId(
            MEMBER1_ID, address(joinToken), GROUP_ID, 0, 2, false
        );
        require(count == 1 && page[0].providerId == PROVIDER_ID, "remaining provider fills gap");
        _quotaRemove(PROVIDER_ID, MEMBER1_ID);
        (uint256[] memory groups, uint256 groupCount) = groupJoin.quotaGroupIdsByMemberId(
            MEMBER1_ID, address(joinToken), 0, 2, false
        );
        require(groupCount == 1 && groups[0] == GROUP_B_ID, "member keeps only second group");
        (, groupCount) = groupJoin.quotaGroupIdsByProviderId(PROVIDER_ID, address(joinToken), 0, 0, false);
        require(groupCount == 2, "other recipient keeps provider group");
        _quotaRemove(PROVIDER_ID, MEMBER2_ID);
        (groups, groupCount) = groupJoin.quotaGroupIdsByProviderId(PROVIDER_ID, address(joinToken), 0, 2, false);
        require(groupCount == 1 && groups[0] == GROUP_B_ID, "provider keeps only second group");
        vm.prank(PROVIDER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_B_ID, PROVIDER_ID, _ids(MEMBER1_ID), _ids(3e18));
        (address[] memory tokens, uint256 tokenCount) = groupJoin.quotaTokenAddressesByMemberId(MEMBER1_ID, 0, 2, false);
        require(tokenCount == 1 && tokens[0] == address(token), "member keeps second token");
        (tokens, tokenCount) = groupJoin.quotaTokenAddressesByProviderId(PROVIDER_ID, 0, 2, false);
        require(tokenCount == 1 && tokens[0] == address(token), "provider keeps second token");
        vm.prank(PROVIDER);
        groupJoin.removeProviderQuotas(address(token), GROUP_ID, PROVIDER_ID, _ids(MEMBER1_ID));
        _assertNoQuota(address(token), GROUP_ID, PROVIDER_ID, MEMBER1_ID);
        _assertNoQuota(address(joinToken), GROUP_B_ID, PROVIDER_ID, MEMBER1_ID);
    }

    function _assertTokenAndGroupPages() private view {
        (address[] memory tokens, uint256 count) = groupJoin.quotaTokenAddressesByMemberId(MEMBER1_ID, 0, 1, true);
        require(count == 2 && tokens.length == 1 && tokens[0] == address(token), "received tokens reverse");
        (tokens, count) = groupJoin.quotaTokenAddressesByProviderId(PROVIDER_ID, 1, type(uint256).max, true);
        require(count == 2 && tokens.length == 1 && tokens[0] == address(joinToken), "provided tokens tail");
        (tokens, count) = groupJoin.quotaTokenAddressesByMemberId(MEMBER1_ID, type(uint256).max, 1, false);
        require(count == 2 && tokens.length == 0, "received tokens past end");
        (tokens, count) = groupJoin.quotaTokenAddressesByProviderId(PROVIDER_ID, 0, 0, false);
        require(count == 2 && tokens.length == 0, "provided token count");
        uint256[] memory groups;
        (groups, count) = groupJoin.quotaGroupIdsByMemberId(MEMBER1_ID, address(joinToken), 1, 1, false);
        require(count == 2 && groups.length == 1 && groups[0] == GROUP_B_ID, "received group tail");
        (groups, count) = groupJoin.quotaGroupIdsByProviderId(PROVIDER_ID, address(joinToken), 0, 1, true);
        require(count == 2 && groups.length == 1 && groups[0] == GROUP_B_ID, "provided groups reverse");
        (groups, count) = groupJoin.quotaGroupIdsByMemberId(MEMBER1_ID, address(token), 0, 0, false);
        require(count == 1 && groups.length == 0, "second token group count");
        (groups, count) = groupJoin.quotaGroupIdsByProviderId(PROVIDER_ID, address(token), 1, 1, true);
        require(count == 1 && groups.length == 0, "second token groups past end");
    }

    function _assertQuotaPages() private view {
        ProviderQuotaInfo memory quota = groupJoin.providerQuota(address(joinToken), GROUP_ID, PROVIDER_ID, MEMBER1_ID);
        require(quota.memberId == MEMBER1_ID && quota.providerId == PROVIDER_ID, "lookup identities");
        require(quota.quotaAmount == 3e18 && quota.usedAmount == 2e18 && quota.unusedAmount == 1e18, "topped up once");
        require(quota.boundTokenAddress == address(token) && quota.boundActionId == ACTION_ID, "binding");
        bytes32 expected = keccak256(abi.encode(quota));
        (ProviderQuotaInfo[] memory page, uint256 count) = groupJoin.providerQuotasByMemberId(
            MEMBER1_ID, address(joinToken), GROUP_ID, 0, 1, true
        );
        require(count == 2 && page.length == 1 && keccak256(abi.encode(page[0])) == expected, "member lookup agrees");
        (page, count) = groupJoin.providerQuotasByProviderId(
            PROVIDER_ID, address(joinToken), GROUP_ID, 1, type(uint256).max, true
        );
        require(count == 2 && page.length == 1 && keccak256(abi.encode(page[0])) == expected, "provider lookup agrees");
        (page, count) = groupJoin.providerQuotasByMemberId(
            MEMBER1_ID, address(joinToken), GROUP_ID, 0, 0, false
        );
        require(count == 2 && page.length == 0, "provider count only");
        (page, count) = groupJoin.providerQuotasByProviderId(
            PROVIDER_ID, address(joinToken), GROUP_ID, type(uint256).max, 1, true
        );
        require(count == 2 && page.length == 0, "members past end");
    }

    function _assertNoQuota(address asset, uint256 groupId, uint256 providerId, uint256 memberId) private view {
        (, uint256 count) = groupJoin.quotaTokenAddressesByMemberId(memberId, 0, 0, false);
        require(count == 0, "member token removed");
        (, count) = groupJoin.quotaTokenAddressesByProviderId(providerId, 0, 0, false);
        require(count == 0, "provider token removed");
        (, count) = groupJoin.quotaGroupIdsByMemberId(memberId, asset, 0, 0, false);
        require(count == 0, "member group removed");
        (, count) = groupJoin.quotaGroupIdsByProviderId(providerId, asset, 0, 0, false);
        require(count == 0, "provider group removed");
        (, count) = groupJoin.providerQuotasByMemberId(memberId, asset, groupId, 0, 0, false);
        require(count == 0, "provider removed");
        (, count) = groupJoin.providerQuotasByProviderId(providerId, asset, groupId, 0, 0, false);
        require(count == 0, "recipient removed");
        ProviderQuotaInfo memory cleared = groupJoin.providerQuota(asset, groupId, providerId, memberId);
        require(cleared.quotaTokenAddress == asset && cleared.groupId == groupId, "lookup scope retained");
        require(cleared.providerId == providerId && cleared.memberId == memberId, "lookup identities retained");
        require(cleared.quotaAmount == 0 && cleared.usedAmount == 0 && cleared.unusedAmount == 0, "amounts cleared");
        require(cleared.boundTokenAddress == address(0) && cleared.boundActionId == 0, "binding cleared");
    }

    function testUnusedQuotaCannotExceedCombinedJoinLimit() external {
        _openJoinPhase();
        _fundJoinTokenFor(MEMBER1, 100e18);
        _fundJoinTokenFor(GROUP_OWNER, 100e18);
        vote.setVotesNumByProposalId(address(token), 2, ACTION_ID, 500e18);
        require(executor.maxJoinAmount(address(token), ACTION_ID) == 100e18, "half of token supply");
        _grantQuota(GROUP_ID, MEMBER1_ID, 100e18);
        _join(MEMBER1_ID, 40e18, 0);
        _join(MEMBER1_ID, 60e18, GROUP_ID);

        bytes memory overLimit = abi.encodeWithSelector(
            IGroupJoinErrors.ActionMaxJoinAmountExceeded.selector, MEMBER1_ID, 100e18 + 1, 100e18
        );
        vm.expectRevert(overLimit);
        _join(MEMBER1_ID, 1, GROUP_ID);
        vm.expectRevert(overLimit);
        _join(MEMBER1_ID, 1, 0);

        ProviderQuotaInfo memory quota = _ownerQuota(MEMBER1_ID);
        require(quota.usedAmount == 60e18 && quota.unusedAmount == 40e18, "unused quota retained at limit");
        JoinInfo memory info = groupJoin.joinInfo(address(token), 2, ACTION_ID, MEMBER1_ID);
        require(info.ownAmount == 40e18 && info.providerAmount == 60e18, "both sources retained at limit");
    }

    function testOneBindingAcrossActionsAndCommunitiesUntilExit() external {
        address other = _createOtherCommunity();
        _createAction(OTHER_ACTION);
        vote.setVotesNumByProposalId(address(token), 2, OTHER_ACTION, 1000e18);
        _openJoinPhase();
        _activateGroupOn(address(token), OTHER_ACTION, GROUP_ID);
        _activateGroupOn(other, ACTION_ID, GROUP_ID);
        _fundJoinTokenFor(GROUP_OWNER, 10e18);
        _grantQuota(GROUP_ID, MEMBER1_ID, 7e18);
        _join(MEMBER1_ID, 2e18, GROUP_ID);
        _grantQuota(GROUP_ID, MEMBER1_ID, 3e18);
        _join(MEMBER1_ID, 1e18, GROUP_ID);
        bytes memory conflict = abi.encodeWithSelector(
            IGroupJoinErrors.ProviderQuotaInUse.selector, GROUP_ID, address(token), ACTION_ID
        );
        vm.expectRevert(conflict);
        _useOwnerQuota(address(token), OTHER_ACTION, MEMBER1_ID);
        vm.expectRevert(conflict);
        _useOwnerQuota(other, ACTION_ID, MEMBER1_ID);
        require(!executor.isJoined(other, ACTION_ID, MEMBER1_ID), "failed join leaves no membership");
        ProviderQuotaInfo memory quota = _ownerQuota(MEMBER1_ID);
        require(quota.boundTokenAddress != address(0) && quota.usedAmount == 3e18 && quota.unusedAmount == 7e18, "one binding after top-up");
        _exit(MEMBER1_ID);
        quota = _ownerQuota(MEMBER1_ID);
        require(quota.unusedAmount == 10e18 && quota.usedAmount == 0, "released in full");
        require(quota.boundTokenAddress == address(0) && quota.boundActionId == 0, "binding cleared");
        require(joinToken.balanceOf(address(groupJoin)) == 10e18, "released principal stays in escrow");
        require(joinToken.balanceOf(MEMBER1) == 0 && joinToken.balanceOf(GROUP_OWNER) == 0, "no wallet transfer");
        _useOwnerQuota(other, ACTION_ID, MEMBER1_ID);
        require(_ownerQuota(MEMBER1_ID).boundTokenAddress == other, "same action number in new community");
        _exitOn(other, ACTION_ID, MEMBER1_ID);
        _useOwnerQuota(address(token), OTHER_ACTION, MEMBER1_ID);
        require(_ownerQuota(MEMBER1_ID).boundActionId == OTHER_ACTION, "reused in another action");
    }

    function testBatchWithdrawalIsAtomicAndRefundsOnce() external {
        _openJoinPhase();
        _fundJoinTokenFor(GROUP_OWNER, 9e18);
        uint256[] memory ids = new uint256[](2);
        ids[0] = MEMBER1_ID;
        ids[1] = MEMBER2_ID;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 4e18;
        amounts[1] = 5e18;
        vm.prank(GROUP_OWNER);
        groupJoin.addProviderQuotas(address(joinToken), GROUP_ID, GROUP_ID, ids, amounts);
        _join(MEMBER2_ID, 2e18, GROUP_ID);

        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.QuotaArrayLengthMismatch.selector, 2, 1));
        vm.prank(GROUP_OWNER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, GROUP_ID, ids, _ids(1));
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.InsufficientProviderQuota.selector, GROUP_ID, MEMBER2_ID, 5e18, 3e18));
        vm.prank(GROUP_OWNER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, GROUP_ID, ids, amounts);
        (, uint256 count) = groupJoin.quotaTokenAddressesByMemberId(MEMBER1_ID, 0, 0, false);
        require(count == 1 && _ownerQuota(MEMBER1_ID).quotaAmount == 4e18, "first removal rolled back");
        require(joinToken.balanceOf(GROUP_OWNER) == 0 && joinToken.balanceOf(address(groupJoin)) == 9e18, "escrow intact");

        amounts[1] = 3e18;
        vm.recordLogs();
        vm.expectCall(address(joinToken), abi.encodeCall(joinToken.transfer, (GROUP_OWNER, 7e18)));
        vm.prank(GROUP_OWNER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, GROUP_ID, ids, amounts);
        GroupActionExecutorVm.Log[] memory logs = vm.getRecordedLogs();
        require(logs.length == 2 && logs[0].topics[3] == bytes32(MEMBER1_ID), "first withdrawal");
        require(logs[1].topics[3] == bytes32(MEMBER2_ID), "second withdrawal");
        require(joinToken.balanceOf(GROUP_OWNER) == 7e18 && joinToken.balanceOf(address(groupJoin)) == 2e18, "refund total");
        (, count) = groupJoin.quotaTokenAddressesByMemberId(MEMBER1_ID, 0, 0, false);
        require(count == 0 && _ownerQuota(MEMBER1_ID).quotaAmount == 0, "unused grant removed");
        ProviderQuotaInfo memory remaining = _ownerQuota(MEMBER2_ID);
        require(remaining.boundTokenAddress != address(0) && remaining.quotaAmount == 2e18 && remaining.unusedAmount == 0, "used grant retained");
        _exit(MEMBER2_ID);
        require(_ownerQuota(MEMBER2_ID).unusedAmount == 2e18, "remaining principal released");
    }

    function testBatchRevocationAcrossCommunitiesKeepsClosedRound() external {
        address other = _createOtherCommunity();
        _openJoinPhase();
        _activateGroupOn(other, ACTION_ID, GROUP_ID);
        _fundJoinTokenFor(GROUP_OWNER, 9e18);
        _grantQuota(GROUP_ID, MEMBER1_ID, 4e18);
        _grantQuota(GROUP_ID, MEMBER2_ID, 5e18);
        _join(MEMBER1_ID, 2e18, GROUP_ID);
        _useOwnerQuota(other, ACTION_ID, MEMBER2_ID);
        _atPhase(4);
        uint256[] memory ids = new uint256[](2);
        ids[0] = MEMBER2_ID;
        ids[1] = MEMBER1_ID;
        vm.prank(GROUP_OWNER);
        groupJoin.removeProviderQuotas(address(joinToken), GROUP_ID, GROUP_ID, ids);
        require(joinToken.balanceOf(GROUP_OWNER) == 9e18 && joinToken.balanceOf(address(groupJoin)) == 0, "full refund");
        _assertRevoked(address(token), MEMBER1_ID, 2e18);
        _assertRevoked(other, MEMBER2_ID, 1e18);
    }

    function testDifferentProvidersCanBindTheirOwnQuotasToDifferentActions() external {
        _createAction(OTHER_ACTION);
        vote.setVotesNumByProposalId(address(token), 2, OTHER_ACTION, 1000e18);
        _openJoinPhase();
        _activateGroupOn(address(token), OTHER_ACTION, GROUP_ID);
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 3e18);
        _fundJoinTokenFor(GROUP_OWNER, 4e18);
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 3e18);
        _grantQuota(GROUP_ID, MEMBER1_ID, 4e18);
        _join(MEMBER1_ID, 1e18, PROVIDER_ID);
        _useOwnerQuota(address(token), OTHER_ACTION, MEMBER1_ID);
        ProviderQuotaInfo memory externalQuota = groupJoin.providerQuota(address(joinToken), GROUP_ID, PROVIDER_ID, MEMBER1_ID);
        ProviderQuotaInfo memory ownerQuota = _ownerQuota(MEMBER1_ID);
        require(
            externalQuota.boundTokenAddress == address(token) && externalQuota.boundActionId == ACTION_ID,
            "first provider binding"
        );
        require(
            ownerQuota.boundTokenAddress == address(token) && ownerQuota.boundActionId == OTHER_ACTION,
            "second provider binding"
        );
        _quotaRemove(PROVIDER_ID, MEMBER1_ID);
        require(!executor.isJoined(address(token), ACTION_ID, MEMBER1_ID), "revoked first action");
        require(executor.isJoined(address(token), OTHER_ACTION, MEMBER1_ID), "second action continues");
        require(_ownerQuota(MEMBER1_ID).usedAmount == 1e18, "second grant untouched");
    }

    function testInactiveGroupAllowsQuotaManagementAndExit() external {
        _openJoinPhase();
        _fundJoinTokenFor(GROUP_OWNER, 6e18);
        _grantQuota(GROUP_ID, MEMBER1_ID, 4e18);
        _join(MEMBER1_ID, 2e18, GROUP_ID);
        _atPhase(4);
        _deactivateGroup(GROUP_ID);
        _grantQuota(GROUP_ID, MEMBER1_ID, 1e18);
        _grantQuota(GROUP_ID, MEMBER2_ID, 1e18);
        (ProviderQuotaInfo[] memory page, uint256 count) = groupJoin.providerQuotasByMemberId(
            MEMBER1_ID, address(joinToken), GROUP_ID, 0, 1, false
        );
        require(
            count == 1 && page[0].unusedAmount == 3e18 && page[0].boundTokenAddress == address(token),
            "visible after deactivation"
        );
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.GroupNotActive.selector, GROUP_ID));
        _join(MEMBER1_ID, 1e18, GROUP_ID);
        vm.expectRevert(abi.encodeWithSelector(IGroupManagerErrors.GroupNotActive.selector, GROUP_ID));
        _join(MEMBER2_ID, 1e18, GROUP_ID);
        vm.prank(GROUP_OWNER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, GROUP_ID, _ids(MEMBER1_ID), _ids(3e18));
        _exit(MEMBER1_ID);
        require(_ownerQuota(MEMBER1_ID).unusedAmount == 2e18, "used portion restored");
        _quotaRemove(GROUP_ID, MEMBER2_ID);
        require(joinToken.balanceOf(GROUP_OWNER) == 4e18, "unused portion and revoked grant refunded");
    }

    function testQuotaFollowsCurrentMemberAndProviderNftHolders() external {
        _openJoinPhase();
        _establishProvider(GROUP_ID, PROVIDER_ID);
        _fundJoinTokenFor(PROVIDER, 5e18);
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 5e18);
        memberNFT.setOwner(MEMBER1_ID, MEMBER2);
        memberNFT.setOwner(PROVIDER_ID, VERIFIER);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, MEMBER1_ID));
        _join(MEMBER1_ID, 2e18, PROVIDER_ID);
        vm.prank(MEMBER2);
        groupJoin.join(address(token), ACTION_ID, GROUP_ID, MEMBER1_ID, 2e18, PROVIDER_ID, new string[](0));
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotMemberOwner.selector, PROVIDER_ID));
        _quotaRemove(PROVIDER_ID, MEMBER1_ID);
        vm.prank(VERIFIER);
        groupJoin.withdrawProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER1_ID), _ids(1e18));
        vm.prank(VERIFIER);
        groupJoin.removeProviderQuotas(address(joinToken), GROUP_ID, PROVIDER_ID, _ids(MEMBER1_ID));
        require(joinToken.balanceOf(VERIFIER) == 5e18 && joinToken.balanceOf(PROVIDER) == 0, "current holder receives principal");
        require(!executor.isJoined(address(token), ACTION_ID, MEMBER1_ID), "participation cleared");
    }

    function testDifferentTokensBindAndRestoreIndependently() external {
        MockGroupActionToken secondToken = new MockGroupActionToken();
        _createActionWith(OTHER_ACTION, _targetDataWith(address(secondToken), 0, PRECISION, 0));
        vote.setVotesNumByProposalId(address(token), 2, OTHER_ACTION, 1000e18);
        _openJoinPhase();
        _activateGroupOn(address(token), OTHER_ACTION, GROUP_ID);
        _fundJoinTokenFor(GROUP_OWNER, 3e18);
        _grantQuota(GROUP_ID, MEMBER1_ID, 3e18);
        secondToken.mint(GROUP_OWNER, 4e18);
        vm.expectRevert(abi.encodeWithSelector(IGroupJoinErrors.InsufficientProviderQuota.selector, GROUP_ID, MEMBER1_ID, 1e18, 0));
        _useOwnerQuota(address(token), OTHER_ACTION, MEMBER1_ID);
        require(_ownerQuota(MEMBER1_ID).boundTokenAddress == address(0), "other token cannot consume this grant");
        vm.prank(GROUP_OWNER);
        secondToken.approve(address(groupJoin), 4e18);
        vm.prank(GROUP_OWNER);
        groupJoin.addProviderQuotas(address(secondToken), GROUP_ID, GROUP_ID, _ids(MEMBER1_ID), _ids(4e18));
        _join(MEMBER1_ID, 1e18, GROUP_ID);
        _useOwnerQuota(address(token), OTHER_ACTION, MEMBER1_ID);
        ProviderQuotaInfo memory second = groupJoin.providerQuota(address(secondToken), GROUP_ID, GROUP_ID, MEMBER1_ID);
        require(
            second.boundTokenAddress == address(token) && second.boundActionId == OTHER_ACTION && second.usedAmount == 1e18,
            "second token bound to its own action"
        );
        _exitOn(address(token), OTHER_ACTION, MEMBER1_ID);
        second = groupJoin.providerQuota(address(secondToken), GROUP_ID, GROUP_ID, MEMBER1_ID);
        require(second.boundTokenAddress == address(0) && second.unusedAmount == 4e18, "only second token restored");
        ProviderQuotaInfo memory first = _ownerQuota(MEMBER1_ID);
        require(first.boundTokenAddress == address(token) && first.usedAmount == 1e18, "first token stays bound");
        vm.prank(GROUP_OWNER);
        groupJoin.removeProviderQuotas(address(secondToken), GROUP_ID, GROUP_ID, _ids(MEMBER1_ID));
        require(secondToken.balanceOf(GROUP_OWNER) == 4e18, "second principal refunded");
        (address[] memory tokens, uint256 count) = groupJoin.quotaTokenAddressesByMemberId(MEMBER1_ID, 0, 2, false);
        require(count == 1 && tokens[0] == address(joinToken), "first token stays indexed");
        _exit(MEMBER1_ID);
        require(_ownerQuota(MEMBER1_ID).unusedAmount == 3e18, "first token restored separately");
    }

    function testTokenCallbacksCannotReenterQuotaMutations() external {
        QuotaCallbackToken callbackToken = new QuotaCallbackToken(groupJoin);
        _createActionWith(OTHER_ACTION, _targetDataWith(address(callbackToken), 0, PRECISION, 0));
        vote.setVotesNumByProposalId(address(token), 2, OTHER_ACTION, 1000e18);
        _openJoinPhase();
        _activateGroupOn(address(token), OTHER_ACTION, GROUP_ID);
        memberNFT.setOwner(GROUP_ID, address(callbackToken));
        callbackToken.mint(address(callbackToken), 5e18);
        vm.prank(address(callbackToken));
        callbackToken.approve(address(groupJoin), 5e18);
        bytes memory revoke = abi.encodeCall(
            groupJoin.removeProviderQuotas, (address(callbackToken), GROUP_ID, GROUP_ID, _ids(MEMBER1_ID))
        );
        callbackToken.setCallback(revoke);
        vm.prank(address(callbackToken));
        groupJoin.addProviderQuotas(address(callbackToken), GROUP_ID, GROUP_ID, _ids(MEMBER1_ID), _ids(5e18));
        require(callbackToken.callbackAttempts() == 1, "deposit callback attempted");
        _useOwnerQuota(address(token), OTHER_ACTION, MEMBER1_ID);
        vm.prank(address(callbackToken));
        groupJoin.withdrawProviderQuotas(address(callbackToken), GROUP_ID, GROUP_ID, _ids(MEMBER1_ID), _ids(1e18));
        require(callbackToken.callbackAttempts() == 2, "withdrawal callback attempted");
        callbackToken.setCallback(abi.encodeCall(
            groupJoin.addProviderQuotas, (address(callbackToken), GROUP_ID, GROUP_ID, _ids(MEMBER1_ID), _ids(1e18))
        ));
        vm.prank(address(callbackToken));
        groupJoin.removeProviderQuotas(address(callbackToken), GROUP_ID, GROUP_ID, _ids(MEMBER1_ID));
        require(callbackToken.callbackAttempts() == 3, "revocation callback attempted");
        require(callbackToken.balanceOf(address(callbackToken)) == 5e18, "principal refunded once");
        require(callbackToken.balanceOf(address(groupJoin)) == 0, "no remaining token liability");
        _assertNoQuota(address(callbackToken), GROUP_ID, GROUP_ID, MEMBER1_ID);
        require(!executor.isJoined(address(token), OTHER_ACTION, MEMBER1_ID), "revocation ended participation");
    }

    function _createOtherCommunity() private returns (address other) {
        other = address(new MockGroupActionToken());
        _createActionOn(other, ACTION_ID, _targetDataWith(address(joinToken), 0, PRECISION, 0));
        vote.setVotesNum(other, 2, 1000e18);
        vote.setVotesNumByProposalId(other, 2, ACTION_ID, 1000e18);
    }

    function _useOwnerQuota(address community, uint256 actionId, uint256 memberId) private {
        vm.prank(_memberAddress(memberId));
        groupJoin.join(community, actionId, GROUP_ID, memberId, 1e18, GROUP_ID, new string[](0));
    }

    function _ownerQuota(uint256 memberId) private view returns (ProviderQuotaInfo memory) {
        return groupJoin.providerQuota(address(joinToken), GROUP_ID, GROUP_ID, memberId);
    }

    function _assertRevoked(address community, uint256 memberId, uint256 amount) private view {
        require(!executor.isJoined(community, ACTION_ID, memberId), "membership ended");
        require(groupJoin.joinedAmountByActionId(community, 3, ACTION_ID) == 0, "current action amount cleared");
        (uint256[] memory groups, uint256 count) = executor.verificationGroupIdsByActionId(community, 2, ACTION_ID, 0, 1, false);
        require(count == 1 && groups[0] == GROUP_ID, "closed verification roster preserved");
        (groups, count) = executor.verificationGroupIdsByActionId(community, 3, ACTION_ID, 0, 1, false);
        require(count == 0 && groups.length == 0, "community verification roster cleared");
        _assertNoQuota(address(joinToken), GROUP_ID, GROUP_ID, memberId);
        JoinInfo memory info = groupJoin.joinInfo(community, 2, ACTION_ID, memberId);
        require(info.groupId == GROUP_ID && info.providerId == GROUP_ID && info.providerAmount == amount, "closed round preserved");
    }
}
