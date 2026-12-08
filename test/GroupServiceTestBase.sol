// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupServiceExecutor} from "../src/GroupServiceExecutor.sol";
import {GroupManager} from "../src/GroupManager.sol";
import {MemberRewardStatus} from "../src/interfaces/IMemberRewardExecutor.sol";
import {
    GroupServiceCreationParams,
    MemberRewardSummary
} from "../src/interfaces/IGroupServiceExecutor.sol";
import {ProposalRewardStatus} from "@core/interfaces/IMint.sol";

struct TestServiceRewardDetails {
    MemberRewardSummary owner;
    MemberRewardSummary verifier;
    MemberRewardSummary partner;
    MemberRewardSummary provider;
    uint256 ownerBudget;
    uint256 ownerBudgetBeforeCap;
}
import {
    MockGroupServicePhase,
    MockGroupServiceMemberNFT,
    MockGroupServiceStake,
    MockGroupServiceLaunch,
    MockGroupServiceGroupActionExecutor,
    MockGroupServiceToken
} from "./mocks/GroupServiceMocks.sol";
import {MockMint} from "./mocks/MockMint.sol";
import {MockStakeLocator} from "./mocks/StakeLocator.sol";

interface GroupServiceVm {
    struct Log {
        bytes32[] topics;
        bytes data;
        address emitter;
    }

    function prank(address sender) external;
    function expectRevert(bytes calldata data) external;
    function expectRevert() external;
    function expectCall(address callee, bytes calldata data, uint64 count) external;
    function mockCallRevert(address callee, bytes calldata data, bytes calldata revertData) external;
    function expectEmit(bool checkTopic1, bool checkTopic2, bool checkTopic3, bool checkData) external;
    function expectEmit(bool checkTopic1, bool checkTopic2, bool checkTopic3, bool checkData, address emitter) external;
    function recordLogs() external;
    function getRecordedLogs() external returns (Log[] memory logs);
    function pauseGasMetering() external;
    function resumeGasMetering() external;
}

/// @dev Executor-level suite: deploys the real GroupServiceExecutor with thin
///      mocks for the Mint / Stake / GroupActionExecutor / Launch
///      periphery. The phase model follows the spec: the service action is
///      created at vote round R (SERVICE_ROUND), joins at R+1, configures
///      partners at R+2 (verify round) and settles at R+3 (mint round), while
///      the served GroupAction round R has already been verified at R+2.
abstract contract GroupServiceTestBase {
    GroupServiceVm internal constant vm = GroupServiceVm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 internal constant PRECISION = 1e18;
    uint256 internal constant MAX_PARTNERS_PER_ACTION = 8;

    uint256 internal constant CREATION_PHASE = 2;
    uint256 internal constant JOIN_PHASE = 3;
    uint256 internal constant VERIFY_PHASE = 4;
    uint256 internal constant MINT_PHASE = 5;
    /// @dev The round being settled: the service action's creation/vote round.
    uint256 internal constant SERVICE_ROUND = CREATION_PHASE;

    uint256 internal constant SERVICE_ACTION_ID = 31;
    uint256 internal constant SERVICE_ACTION_ID_B = 32;
    uint256 internal constant GROUP_ACTION_ID = 21;
    uint256 internal constant GROUP_ACTION_ID_B = 22;

    uint256 internal constant MEMBER1_ID = 1;
    uint256 internal constant MEMBER2_ID = 2;
    uint256 internal constant GROUP_ID = 5;
    uint256 internal constant VERIFIER_ID = 6;
    uint256 internal constant GROUP_OWNER_B_ID = 7;

    address internal constant MEMBER1 = address(0x1001);
    address internal constant MEMBER2 = address(0x1002);
    address internal constant GROUP_OWNER = address(0x1005);
    address internal constant VERIFIER = address(0x1006);
    address internal constant GROUP_OWNER_B = address(0x1007);

    uint256 internal constant GROUP_REWARD = 100e18;
    uint256 internal constant SERVICE_REWARD = 900e18;

    GroupServiceExecutor internal executor;
    MockGroupServicePhase internal phase;
    uint256 internal _currentPhase;
    MockGroupServiceMemberNFT internal memberNFT;
    MockGroupServiceStake internal stake;
    MockGroupServiceLaunch internal launch;
    MockMint internal mint;
    MockStakeLocator internal submit;
    MockGroupServiceGroupActionExecutor internal groupAction;
    GroupManager internal groupManager;
    MockGroupServiceToken internal token;
    MockGroupServiceToken internal childToken;
    MockGroupServiceToken internal grandChildToken;

    function setUp() public virtual {
        phase = new MockGroupServicePhase();
        memberNFT = new MockGroupServiceMemberNFT();
        stake = new MockGroupServiceStake();
        launch = new MockGroupServiceLaunch();
        mint = new MockMint();
        submit = new MockStakeLocator(address(stake));
        groupAction = new MockGroupServiceGroupActionExecutor();
        groupAction.setMintAddress(address(mint));
        mint.setMemberNFTAddress(address(memberNFT));
        mint.setPhaseAddress(address(phase));
        mint.setSubmitAddress(address(submit));
        stake.setMemberNFTAddress(address(memberNFT));
        stake.setPhaseAddress(address(phase));
        stake.setLaunchAddress(address(launch));
        groupManager = new GroupManager(address(mint));
        groupAction.setGroupManagerAddress(address(groupManager));
        token = new MockGroupServiceToken();
        childToken = new MockGroupServiceToken();
        grandChildToken = new MockGroupServiceToken();

        memberNFT.setOwner(MEMBER1_ID, MEMBER1);
        memberNFT.setOwner(MEMBER2_ID, MEMBER2);
        memberNFT.setOwner(GROUP_ID, GROUP_OWNER);
        memberNFT.setOwner(VERIFIER_ID, VERIFIER);
        memberNFT.setOwner(GROUP_OWNER_B_ID, GROUP_OWNER_B);

        stake.setMemberNFTAddress(address(memberNFT));
        stake.setPhaseAddress(address(phase));
        stake.setLaunchAddress(address(launch));
        mint.setMemberNFTAddress(address(memberNFT));
        mint.setPhaseAddress(address(phase));
        mint.setSubmitAddress(address(submit));
        mint.setVoteAddress(address(new MockStakeLocator(address(stake))));

        launch.setParentToken(address(childToken), address(token));
        launch.setParentToken(address(grandChildToken), address(childToken));

        // The source GroupAction actions exist in the mock's eyes; `setPartners` now refuses
        // configurations keyed to actions this executor never created.
        groupAction.setJoinTokenAddress(address(token), GROUP_ACTION_ID, address(token));
        groupAction.setJoinTokenAddress(address(token), GROUP_ACTION_ID_B, address(token));
        groupAction.setJoinTokenAddress(address(childToken), GROUP_ACTION_ID, address(childToken));

        executor = _deployExecutor();
        _atPhase(CREATION_PHASE);
    }

    function _deployExecutor() internal returns (GroupServiceExecutor) {
        return new GroupServiceExecutor(address(groupAction));
    }


    function _atPhase(uint256 currentPhase) internal {
        _currentPhase = currentPhase;
        phase.setCurrentPhase(currentPhase);
    }

    function _memberAddress(uint256 memberId) internal pure returns (address) {
        if (memberId == MEMBER1_ID) return MEMBER1;
        if (memberId == MEMBER2_ID) return MEMBER2;
        if (memberId == GROUP_ID) return GROUP_OWNER;
        if (memberId == VERIFIER_ID) return VERIFIER;
        if (memberId == GROUP_OWNER_B_ID) return GROUP_OWNER_B;
        if (memberId == 8) return address(0x1008);
        if (memberId == 9) return address(0x1009);
        if (memberId == 10) return address(0x1010);
        revert("unknown member");
    }

    function _ids(uint256 a) internal pure returns (uint256[] memory out) {
        out = new uint256[](1);
        out[0] = a;
    }

    function _ids(uint256 a, uint256 b) internal pure returns (uint256[] memory out) {
        out = new uint256[](2);
        out[0] = a;
        out[1] = b;
    }

    function _ids(uint256 a, uint256 b, uint256 c) internal pure returns (uint256[] memory out) {
        out = new uint256[](3);
        out[0] = a;
        out[1] = b;
        out[2] = c;
    }

    function _ids(uint256 a, uint256 b, uint256 c, uint256 d, uint256 e, uint256 f, uint256 g)
        internal
        pure
        returns (uint256[] memory out)
    {
        out = new uint256[](7);
        out[0] = a;
        out[1] = b;
        out[2] = c;
        out[3] = d;
        out[4] = e;
        out[5] = f;
        out[6] = g;
    }

    function _amounts(uint256 a) internal pure returns (uint256[] memory out) {
        out = new uint256[](1);
        out[0] = a;
    }

    function _amounts(uint256 a, uint256 b) internal pure returns (uint256[] memory out) {
        out = new uint256[](2);
        out[0] = a;
        out[1] = b;
    }

    function _ratios(uint256 a) internal pure returns (uint256[] memory out) {
        out = new uint256[](1);
        out[0] = a;
    }

    function _ratios(uint256 a, uint256 b) internal pure returns (uint256[] memory out) {
        out = new uint256[](2);
        out[0] = a;
        out[1] = b;
    }

    function _ratios(uint256 a, uint256 b, uint256 c) internal pure returns (uint256[] memory out) {
        out = new uint256[](3);
        out[0] = a;
        out[1] = b;
        out[2] = c;
    }

    function _serviceTargetData(address actionTokenAddress, uint256 govRatioMultiplier, uint256 publicVerifierRatio)
        internal
        pure
        returns (bytes memory)
    {
        return _serviceTargetData(actionTokenAddress, govRatioMultiplier, publicVerifierRatio, new uint256[](0));
    }

    function _serviceTargetData(
        address actionTokenAddress,
        uint256 govRatioMultiplier,
        uint256 publicVerifierRatio,
        uint256[] memory providerIncentiveRatios
    ) internal pure returns (bytes memory) {
        return abi.encode(
            GroupServiceCreationParams(actionTokenAddress, govRatioMultiplier, publicVerifierRatio, providerIncentiveRatios)
        );
    }

    /// @dev Creates the service proposal through the Submit creation callback.
    function _createServiceActionOn(
        address serviceTokenAddress,
        address actionTokenAddress,
        uint256 actionId,
        uint256 govRatioMultiplier,
        uint256 publicVerifierRatio
    ) internal {
        _createServiceActionOn(
            serviceTokenAddress, actionTokenAddress, actionId, govRatioMultiplier, publicVerifierRatio, new uint256[](0)
        );
    }

    function _createServiceActionOn(
        address serviceTokenAddress,
        address actionTokenAddress,
        uint256 actionId,
        uint256 govRatioMultiplier,
        uint256 publicVerifierRatio,
        uint256 providerIncentiveRatio
    ) internal {
        _createServiceActionOn(
            serviceTokenAddress, actionTokenAddress, actionId, govRatioMultiplier, publicVerifierRatio,
            _ratios(providerIncentiveRatio)
        );
    }

    function _createServiceActionOn(
        address serviceTokenAddress,
        address actionTokenAddress,
        uint256 actionId,
        uint256 govRatioMultiplier,
        uint256 publicVerifierRatio,
        uint256[] memory ratios
    ) internal {
        vm.prank(address(submit));
        executor.onProposalCreated(
            serviceTokenAddress,
            actionId,
            _serviceTargetData(actionTokenAddress, govRatioMultiplier, publicVerifierRatio, ratios)
        );
    }

    function _createServiceAction(uint256 actionId, uint256 govRatioMultiplier, uint256 publicVerifierRatio)
        internal
    {
        _createServiceActionOn(address(token), address(token), actionId, govRatioMultiplier, publicVerifierRatio);
    }

    function _createServiceAction(
        uint256 actionId,
        uint256 govRatioMultiplier,
        uint256 publicVerifierRatio,
        uint256 providerIncentiveRatio
    ) internal {
        _createServiceActionOn(
            address(token), address(token), actionId, govRatioMultiplier, publicVerifierRatio, providerIncentiveRatio
        );
    }

    function _qualifyGroupOwner(uint256 memberId) internal {
        groupAction.setHasActiveGroups(address(token), memberId, true);
    }

    function _qualifyVerifier(uint256 memberId) internal {
        groupAction.setVerifierApplication(address(token), memberId, CREATION_PHASE);
    }

    function _setGroupLedger(uint256 actionId, uint256[] memory groupIds, uint256[] memory rewards, uint256 verifierId)
        internal
    {
        groupAction.setGroupLedger(address(token), SERVICE_ROUND, actionId, groupIds, rewards, verifierId);
    }

    /// @dev Programs the service reward and funds the executor the way a
    ///      successful Mint proposal settlement does.
    function _armServiceReward(uint256 amount) internal {
        _armServiceRewardOn(SERVICE_ACTION_ID, amount);
    }

    function _armServiceRewardOn(uint256 actionId, uint256 amount) internal {
        _setProposalReward(SERVICE_ROUND, actionId, amount);
        mint.setMintReturnAmount(amount);
        token.mint(address(executor), amount);
    }

    function _setProposalReward(
        uint256 round,
        uint256 actionId,
        uint256 amount
    ) internal {
        mint.setProposalReward(
            address(token), round, actionId, amount, ProposalRewardStatus.Unsettled
        );
    }

    function _setProposalReward(
        address serviceTokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 amount
    ) internal {
        mint.setProposalReward(
            serviceTokenAddress, round, actionId, amount, ProposalRewardStatus.Unsettled
        );
    }

    function _settleService(uint256 memberId) internal returns (uint256 mintAmount, uint256 burnAmount) {
        return _settleServiceOn(SERVICE_ACTION_ID, memberId);
    }

    function _settleServiceOn(uint256 actionId, uint256 memberId)
        internal
        returns (uint256 mintAmount, uint256 burnAmount)
    {
        uint256 previouslyBurned = token.burnedTotal();
        vm.prank(_memberAddress(memberId));
        mintAmount = executor.mintMemberReward(address(token), SERVICE_ROUND, actionId, memberId);
        uint256 currentBurned = token.burnedTotal();
        burnAmount = currentBurned - previouslyBurned;
    }

    function _memberAccounting(address serviceToken, uint256 round, uint256 actionId, uint256 memberId)
        internal view returns (uint256 amount, uint256 burn, bool settled)
    {
        (uint256 pending, uint256 paid, MemberRewardStatus status) = executor.memberReward(serviceToken, round, actionId, memberId);
        settled = status == MemberRewardStatus.Settled;
        (uint256 ownerBudget, uint256 ownerBudgetBeforeCap) =
            executor.groupOwnerRewardBudget(serviceToken, round, actionId, memberId);
        (amount, burn) = settled ? (paid, ownerBudgetBeforeCap - ownerBudget) : (pending, ownerBudgetBeforeCap - ownerBudget);
    }

    function _primaryAccounting(address serviceToken, uint256 round, uint256 actionId, uint256 memberId)
        internal view returns (uint256 verifier, uint256 budget, uint256 burn, uint256 distributed, uint256 owner, bool settled)
    {
        TestServiceRewardDetails memory details = _serviceRewardDetail(serviceToken, round, actionId, memberId);
        verifier = details.verifier.pendingAmount + details.verifier.mintedAmount;
        budget = details.ownerBudget;
        burn = details.ownerBudgetBeforeCap - details.ownerBudget;
        owner = details.owner.pendingAmount + details.owner.mintedAmount;
        distributed = budget - owner;
        settled = details.owner.status == MemberRewardStatus.Settled || details.verifier.status == MemberRewardStatus.Settled;
    }

    function _serviceRewardDetail(address serviceToken, uint256 round, uint256 actionId, uint256 memberId)
        internal
        view
        returns (TestServiceRewardDetails memory details)
    {
        MemberRewardSummary memory verifier;
        MemberRewardSummary memory owner;
        (verifier, owner, details.partner, details.provider, details.ownerBudget, details.ownerBudgetBeforeCap) =
            executor.memberRewardDetail(serviceToken, round, actionId, memberId);
        details.owner = owner;
        details.verifier = verifier;
    }

    function _claimPartner(uint256 sourceActionId, uint256 partnerId) internal returns (uint256) {
        return _claimPartnerOn(SERVICE_ACTION_ID, sourceActionId, partnerId);
    }

    function _claimPartnerOn(uint256 serviceActionId, uint256 sourceActionId, uint256 partnerId)
        internal
        returns (uint256)
    {
        vm.prank(_memberAddress(partnerId));
        return executor.mintPartnerRewardBySourceActionIdByGroupId(
            address(token), SERVICE_ROUND, serviceActionId, sourceActionId, GROUP_ID, partnerId
        );
    }

    function _setPartners(
        uint256 groupId,
        uint256 sourceActionId,
        uint256[] memory partnerIds,
        uint256[] memory ratios
    ) internal {
        string[] memory remarks = new string[](partnerIds.length);
        for (uint256 i = 0; i < partnerIds.length; i++) {
            remarks[i] = "";
        }
        _setPartners(groupId, sourceActionId, partnerIds, ratios, remarks);
    }

    function _setPartners(
        uint256 groupId,
        uint256 sourceActionId,
        uint256[] memory partnerIds,
        uint256[] memory ratios,
        string[] memory remarks
    ) internal {
        vm.prank(_memberAddress(groupId));
        executor.setPartners(address(token), sourceActionId, groupId, partnerIds, ratios, remarks);
    }

    /// @dev The standard scenario: one community group action with a single
    ///      group, owner and public verifier both joined through their own
    ///      qualification branch, cap off, half of the service reward reserved
    ///      for public verifiers. Ends at the mint phase.
    function _standardScenario() internal {
        _atPhase(CREATION_PHASE);
        _createServiceAction(SERVICE_ACTION_ID, 0, PRECISION / 2);
        _atPhase(JOIN_PHASE);
        _qualifyGroupOwner(GROUP_ID);
        _qualifyVerifier(VERIFIER_ID);
        _setGroupLedger(GROUP_ACTION_ID, _ids(GROUP_ID), _amounts(GROUP_REWARD), VERIFIER_ID);
        _armServiceReward(SERVICE_REWARD);
        _atPhase(MINT_PHASE);
    }
}
