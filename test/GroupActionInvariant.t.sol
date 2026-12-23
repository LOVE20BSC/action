// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupActionExecutor} from "../src/GroupActionExecutor.sol";
import {GroupManager} from "../src/GroupManager.sol";
import {JoinInfo, ProviderQuotaInfo} from "../src/interfaces/IGroupActionJoin.sol";
import {MockGroupActionToken} from "./mocks/GroupActionExecutorMocks.sol";
import {MockGroupActionPhase} from "./mocks/GroupActionMocks.sol";
import {GroupActionExecutorTestBase, GroupActionExecutorVm} from "./GroupActionExecutorTestBase.sol";

contract GroupActionHandler {
    GroupActionExecutorVm internal constant vm =
        GroupActionExecutorVm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 internal constant ACTION_ID = 21;
    uint256 internal constant GROUP_ID = 5;
    uint256 internal constant MEMBER2_ID = 2;
    uint256 internal constant PROVIDER_ID = 4;
    uint256 internal constant PHASE_BLOCKS = 1000;
    uint256 internal constant ACTIVATION_STAKE = 100e18;
    uint256 internal constant MIN_JOIN_AMOUNT = 1e18;

    address public executor;
    address public token;
    address public joinToken;
    address public member1;
    address public member2;
    address public provider;

    mapping(uint256 => uint256) public ownModel;
    mapping(uint256 => uint256) public providerModel;
    uint256 public quotaModel;
    uint256 public grantModel;

    uint256 public ownJoinCalls;
    uint256 public providerJoinCalls;
    uint256 public grantCalls;
    uint256 public removeQuotaCalls;
    uint256 public ownWithdrawCalls;
    uint256 public exitCalls;
    uint256 public quotaWithdrawCalls;

    constructor(
        address executor_,
        address phase_,
        address token_,
        address joinToken_,
        address groupOwner_,
        address member1_,
        address member2_,
        address provider_
    ) {
        executor = executor_;
        token = token_;
        joinToken = joinToken_;
        member1 = member1_;
        member2 = member2_;
        provider = provider_;

        MockGroupActionPhase(phase_).setCurrentPhase(3);
        vm.roll(3 * PHASE_BLOCKS);
        MockGroupActionToken(token_).mint(groupOwner_, ACTIVATION_STAKE);
        address groupManager = GroupActionExecutor(executor_).GROUP_MANAGER_ADDRESS();
        vm.prank(groupOwner_);
        MockGroupActionToken(token_).approve(groupManager, type(uint256).max);
        vm.prank(groupOwner_);
        GroupManager(groupManager).activateGroup(
            token_,
            ACTION_ID,
            GROUP_ID,
            "g"
        );

        _fund(member1_, 1e26);
        _fund(member2_, 1e26);
        _fund(provider_, 1e26);
        vm.prank(provider_);
        GroupActionExecutor(executor_).join(token_, ACTION_ID, GROUP_ID, PROVIDER_ID, 1e18, 0, new string[](0));
        vm.prank(provider_);
        GroupActionExecutor(executor_).exit(token_, ACTION_ID, PROVIDER_ID);
    }

    function joinOwn(uint256 seed) external {
        uint256 memberId = seed % 2 + 1;
        uint256 amount = ((seed >> 8) % 1e22) + 1e18;
        address actor = memberId == 1 ? member1 : member2;
        vm.prank(actor);
        try
            GroupActionExecutor(executor).join(token, ACTION_ID, GROUP_ID, memberId, amount, 0, new string[](0))
        {
            ownModel[memberId] += amount;
            ownJoinCalls++;
        } catch {}
    }

    function joinWithProvider(uint256 seed) external {
        uint256 minimum = providerModel[MEMBER2_ID] == 0 ? MIN_JOIN_AMOUNT : 1;
        if (quotaModel < minimum) return;
        uint256 amount = (seed % (quotaModel - minimum + 1)) + minimum;
        vm.prank(member2);
        try
            GroupActionExecutor(executor).join(
                token, ACTION_ID, GROUP_ID, MEMBER2_ID, amount, PROVIDER_ID, new string[](0)
            )
        {
            providerModel[MEMBER2_ID] += amount;
            quotaModel -= amount;
            providerJoinCalls++;
        } catch {}
    }

    function grantQuota(uint256 seed) external {
        uint256 amount = (seed % 1e22) + 1;
        vm.prank(provider);
        try GroupActionExecutor(executor).addProviderQuotas(joinToken, GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(amount)) {
            quotaModel += amount;
            grantModel += amount;
            grantCalls++;
        } catch {}
    }

    function removeQuota() external {
        if (grantModel == 0) return;
        vm.prank(provider);
        GroupActionExecutor(executor).removeProviderQuotas(joinToken, GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID));
        quotaModel = 0;
        grantModel = 0;
        providerModel[MEMBER2_ID] = 0;
        removeQuotaCalls++;
    }

    function withdrawOwn(uint256 seed) external {
        uint256 memberId = seed % 2 + 1;
        uint256 balance = ownModel[memberId];
        if (balance == 0) return;
        uint256 amount = (seed % balance) + 1;
        uint256 remaining = balance - amount;
        if (remaining != 0 && remaining < MIN_JOIN_AMOUNT) {
            amount = balance;
        }
        address actor = memberId == 1 ? member1 : member2;
        vm.prank(actor);
        GroupActionExecutor(executor).withdraw(token, ACTION_ID, memberId, amount);
        ownModel[memberId] -= amount;
        ownWithdrawCalls++;
    }

    function exitAll(uint256 seed) external {
        uint256 memberId = seed % 2 + 1;
        if (ownModel[memberId] + providerModel[memberId] == 0) return;
        address actor = memberId == 1 ? member1 : member2;
        vm.prank(actor);
        GroupActionExecutor(executor).exit(token, ACTION_ID, memberId);
        if (memberId == MEMBER2_ID) {
            quotaModel += providerModel[memberId];
            providerModel[memberId] = 0;
        }
        ownModel[memberId] = 0;
        exitCalls++;
    }

    function withdrawProviderQuotas(uint256 seed) external {
        if (quotaModel == 0) return;
        uint256 amount = (seed % quotaModel) + 1;
        vm.prank(provider);
        GroupActionExecutor(executor).withdrawProviderQuotas(joinToken, GROUP_ID, PROVIDER_ID, _ids(MEMBER2_ID), _ids(amount));
        quotaModel -= amount;
        grantModel -= amount;
        quotaWithdrawCalls++;
    }

    function _ids(uint256 value) private pure returns (uint256[] memory out) {
        out = new uint256[](1);
        out[0] = value;
    }

    function _fund(address account, uint256 amount) internal {
        MockGroupActionToken(joinToken).mint(account, amount);
        vm.prank(account);
        MockGroupActionToken(joinToken).approve(executor, type(uint256).max);
    }
}

contract GroupActionInvariantTest is GroupActionExecutorTestBase {
    GroupActionHandler internal handler;

    function setUp() public override {
        super.setUp();
        handler = new GroupActionHandler(
            address(executor),
            address(phase),
            address(token),
            address(joinToken),
            GROUP_OWNER,
            MEMBER1,
            MEMBER2,
            PROVIDER
        );
    }

    function targetContracts() public view returns (address[] memory targets) {
        targets = new address[](1);
        targets[0] = address(handler);
    }

    function testHandlerCoverage() external {
        handler.joinOwn(0);
        handler.joinOwn(1);
        handler.joinOwn(256);
        handler.grantQuota(0);
        handler.removeQuota();
        handler.grantQuota(0);
        handler.withdrawProviderQuotas(0);
        handler.grantQuota(1e18 - 1);
        handler.joinWithProvider(0);
        handler.withdrawOwn(0);
        handler.exitAll(0);
        require(handler.ownJoinCalls() > 0, "own join entry never succeeded");
        require(handler.providerJoinCalls() > 0, "provider join entry never succeeded");
        require(handler.grantCalls() > 0, "grant entry never succeeded");
        require(handler.removeQuotaCalls() > 0, "remove quota entry never succeeded");
        require(handler.ownWithdrawCalls() > 0, "withdraw entry never succeeded");
        require(handler.exitCalls() > 0, "exit entry never succeeded");
        require(handler.quotaWithdrawCalls() > 0, "quota withdraw entry never succeeded");
    }

    function invariant_JoinLedgersMatchModel() public view {
        require(
            executor.joinedAmountByMemberId(address(token), 2, ACTION_ID, MEMBER1_ID) == handler.ownModel(MEMBER1_ID),
            "member 1 amount matches model"
        );
        require(
            executor.joinedAmountByMemberId(address(token), 2, ACTION_ID, MEMBER2_ID)
                == handler.ownModel(MEMBER2_ID) + handler.providerModel(MEMBER2_ID),
            "member 2 amount matches model"
        );
        require(
            executor.joinedAmountByGroupId(address(token), 2, ACTION_ID, GROUP_ID)
                == handler.ownModel(MEMBER1_ID) + handler.ownModel(MEMBER2_ID) + handler.providerModel(MEMBER2_ID),
            "group total matches model"
        );
    }

    function invariant_ExecutorBalanceConserved() public view {
        require(
            joinToken.balanceOf(address(executor))
                == handler.ownModel(MEMBER1_ID) + handler.ownModel(MEMBER2_ID) + handler.providerModel(MEMBER2_ID)
                    + handler.quotaModel(),
            "balance equals deposits minus refunds"
        );
    }

    function invariant_MembershipMirrorsModel() public view {
        for (uint256 memberId = MEMBER1_ID; memberId <= MEMBER2_ID; memberId++) {
            bool expected = handler.ownModel(memberId) + handler.providerModel(memberId) > 0;
            require(executor.isGroupMember(GROUP_ID, memberId) == expected, "membership mirrors model");
        }
    }

    function invariant_ProviderLedgerMatchesModel() public view {
        uint256 invested = handler.providerModel(MEMBER2_ID);
        JoinInfo memory info = executor.joinInfo(address(token), 2, ACTION_ID, MEMBER2_ID);
        require(info.providerAmount == invested, "ledger matches model");
        require(info.providerId == (invested == 0 ? 0 : PROVIDER_ID), "provider follows usage");
    }

    function invariant_ProviderGrantMatchesModel() public view {
        (ProviderQuotaInfo[] memory grants, uint256 total) =
            executor.providerQuotasByProviderId(PROVIDER_ID, address(joinToken), GROUP_ID, 0, 10, false);
        uint256 grant = handler.grantModel();
        if (grant == 0) {
            require(total == 0, "no grant entries when ungranted");
        } else {
            require(total == 1 && grants[0].memberId == MEMBER2_ID, "grant listed");
            require(grants[0].quotaAmount == grant, "grant matches model");
            require(grants[0].usedAmount == handler.providerModel(MEMBER2_ID), "used matches model");
        }
    }

    function invariant_EachFundingBucketMeetsMinimum() public view {
        uint256 minimum = executor.minJoinAmount(address(token), ACTION_ID);

        for (uint256 memberId = MEMBER1_ID; memberId <= MEMBER2_ID; memberId++) {
            JoinInfo memory info = executor.joinInfo(address(token), 2, ACTION_ID, memberId);
            require(info.ownAmount == 0 || info.ownAmount >= minimum, "own bucket below minimum");
            require(
                info.ownAmount + info.providerAmount == 0 || info.ownAmount + info.providerAmount >= minimum,
                "member participation below minimum"
            );

            require(info.providerAmount == 0 || info.providerAmount >= minimum, "provider bucket below minimum");
        }
    }

    function invariant_MemberQuotasMatchUsage() public view {
        (ProviderQuotaInfo[] memory quotas, uint256 count) =
            executor.providerQuotasByMemberId(MEMBER2_ID, address(joinToken), GROUP_ID, 0, 10, false);
        require(count == (handler.grantModel() == 0 ? 0 : 1), "member quota index");
        (, uint256 memberTokens) = executor.quotaTokenAddressesByMemberId(MEMBER2_ID, 0, 0, false);
        (, uint256 providerTokens) = executor.quotaTokenAddressesByProviderId(PROVIDER_ID, 0, 0, false);
        (, uint256 memberGroups) = executor.quotaGroupIdsByMemberId(MEMBER2_ID, address(joinToken), 0, 0, false);
        (, uint256 providerGroups) = executor.quotaGroupIdsByProviderId(PROVIDER_ID, address(joinToken), 0, 0, false);
        require(memberTokens == count && providerTokens == count, "token indexes follow grant");
        require(memberGroups == count && providerGroups == count, "group indexes follow grant");
        if (count == 0) return;
        ProviderQuotaInfo memory quota = quotas[0];
        require(quota.groupId == GROUP_ID && quota.providerId == PROVIDER_ID, "grant parties");
        require(quota.quotaTokenAddress == address(joinToken), "grant token");
        require(quota.quotaAmount == handler.grantModel() && quota.unusedAmount == handler.quotaModel(), "grant amount");
        require(quota.usedAmount == handler.providerModel(MEMBER2_ID), "used amount");
        require(quota.quotaAmount == quota.usedAmount + quota.unusedAmount, "quota conserved");
        require((quota.boundTokenAddress != address(0)) == (quota.usedAmount != 0), "binding follows usage");
        require(quota.boundTokenAddress == (quota.boundTokenAddress != address(0) ? address(token) : address(0)), "bound community");
        require(quota.boundActionId == (quota.boundTokenAddress != address(0) ? ACTION_ID : 0), "bound action");
    }
}
