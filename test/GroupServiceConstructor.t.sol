// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IActionExecutorErrors} from "../src/interfaces/IActionExecutor.sol";
import {IGroupServiceExecutor, IGroupServiceExecutorErrors} from "../src/interfaces/IGroupServiceExecutor.sol";
import {GroupServiceStorage} from "../src/GroupServiceStorage.sol";
import {MAX_PROVIDER_LAYERS} from "../src/ProviderIncentives.sol";
import {MockGroupServiceToken} from "./mocks/GroupServiceMocks.sol";
import {GroupServiceTestBase} from "./GroupServiceTestBase.sol";

contract MockGroupManagerStakeReader {
    mapping(address tokenAddress => mapping(uint256 round => uint256)) private _totalActivationStakeByRound;
    mapping(address tokenAddress => mapping(uint256 round => mapping(uint256 groupId => uint256)))
        private _activationStakeByGroupIdByRound;

    function setTotalActivationStakeByRound(address tokenAddress, uint256 round, uint256 amount) external {
        _totalActivationStakeByRound[tokenAddress][round] = amount;
    }

    function setActivationStakeByGroupIdByRound(
        address tokenAddress,
        uint256 round,
        uint256 groupId,
        uint256 amount
    ) external {
        _activationStakeByGroupIdByRound[tokenAddress][round][groupId] = amount;
    }

    function totalActivationStakeByRound(address tokenAddress, uint256 round) external view returns (uint256) {
        return _totalActivationStakeByRound[tokenAddress][round];
    }

    function activationStakeByGroupIdByRound(address tokenAddress, uint256 round, uint256 groupId)
        external
        view
        returns (uint256)
    {
        return _activationStakeByGroupIdByRound[tokenAddress][round][groupId];
    }
}

contract GroupServiceConstructorTest is GroupServiceTestBase {
    function testSubmitCreationPayloadStoresOrderedProviderRatios() external {
        uint256[] memory ratios = _ratios(PRECISION / 5, 0, PRECISION / 10);
        // Encode one dynamic tuple: outer offset, four fields, then the array tail.
        bytes memory creationData = abi.encode(
            uint256(32), address(token), uint256(0), PRECISION / 2, uint256(128), ratios.length, ratios[0], ratios[1], ratios[2]
        );

        vm.prank(address(submit));
        executor.onProposalCreated(address(token), SERVICE_ACTION_ID, creationData);

        uint256[] memory stored = executor.providerIncentiveRatios(address(token), SERVICE_ACTION_ID);
        require(keccak256(abi.encode(stored)) == keccak256(abi.encode(ratios)), "ratio positions are preserved");
    }

    function testConstructorStoresAddressesAndDerivesDependencies() external view {
        require(executor.MINT_ADDRESS() == address(mint), "mint stored");
        require(executor.SUBMIT_ADDRESS() == address(submit), "submit derived");
        require(executor.VOTE_ADDRESS() == mint.voteAddress(), "vote derived");
        require(executor.GROUP_ACTION_EXECUTOR_ADDRESS() == address(groupAction), "group action executor stored");
        // Derived dependencies are read back through the round getters: they
        // only answer when phaseAddress is wired.
        require(executor.currentVoteRound() == CREATION_PHASE, "vote round derives phase");
    }

    function testRoundGetters() external {
        _atPhase(0);
        _expectCurrentVoteRoundRevert();
        _expectCurrentJoinRoundRevert();
        _expectCurrentVerifyRoundRevert();
        _expectCurrentMintRoundRevert();

        _atPhase(1);
        require(executor.currentVoteRound() == 1, "vote round is the phase");
        _expectCurrentJoinRoundRevert();
        _expectCurrentVerifyRoundRevert();
        _expectCurrentMintRoundRevert();

        _atPhase(2);
        require(executor.currentVoteRound() == 2, "vote round tracks the phase");
        require(executor.currentJoinRound() == 1, "join round is the phase - 1");
        _expectCurrentVerifyRoundRevert();
        _expectCurrentMintRoundRevert();

        _atPhase(3);
        require(executor.currentJoinRound() == 2, "join round follows the phase");
        require(executor.currentVerifyRound() == 1, "verify round is the phase - 2");
        _expectCurrentMintRoundRevert();

        _atPhase(4);
        require(executor.currentVerifyRound() == 2, "verify round follows the phase");
        require(executor.currentMintRound() == 1, "mint round is the phase - 3");

        _atPhase(5);
        require(executor.currentMintRound() == 2, "mint round follows the phase");
    }

    function testConstants() external view {
        require(executor.PRECISION() == PRECISION, "precision");
        require(executor.MAX_PARTNERS_PER_ACTION() == MAX_PARTNERS_PER_ACTION, "max partners");
        require(
            executor.MAX_PARTNER_ACTIONS_PER_TOKEN_GROUP()
                == GroupServiceStorage.MAX_PARTNER_ACTIONS_PER_TOKEN_GROUP,
            "max partner actions"
        );
    }

    function testOnProposalCreatedStoresConfiguration() external {
        _atPhase(CREATION_PHASE);
        _createServiceAction(SERVICE_ACTION_ID, 3e18, PRECISION / 4);

        require(
            executor.actionTokenAddress(address(token), SERVICE_ACTION_ID) == address(token), "action token bound"
        );
        require(
            executor.joinTokenAddress(address(token), SERVICE_ACTION_ID) == address(token),
            "joined amount token bound"
        );
        require(executor.govRatioMultiplier(address(token), SERVICE_ACTION_ID) == 3e18, "multiplier bound");
        require(
            executor.publicVerifierRatio(address(token), SERVICE_ACTION_ID) == PRECISION / 4,
            "verifier ratio bound"
        );
        require(
            executor.providerIncentiveRatios(address(token), SERVICE_ACTION_ID).length == 0,
            "empty Provider configuration is stored"
        );

    }

    function testOnProposalCreatedAtPhaseZeroGuardsDuplicateWithPersistentConfig() external {
        _atPhase(0);
        _createServiceAction(SERVICE_ACTION_ID_B, 3e18, PRECISION / 4);

        require(phase.currentPhase() == 0, "phase zero retained");
        require(
            executor.actionTokenAddress(address(token), SERVICE_ACTION_ID_B) == address(token),
            "phase-zero action token stored"
        );
        require(
            executor.joinTokenAddress(address(token), SERVICE_ACTION_ID_B) == address(token),
            "phase-zero alias stored"
        );
        require(
            executor.govRatioMultiplier(address(token), SERVICE_ACTION_ID_B) == 3e18,
            "phase-zero multiplier stored"
        );

        vm.prank(address(submit));
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.AlreadyCreated.selector,
                address(token),
                SERVICE_ACTION_ID_B
            )
        );
        executor.onProposalCreated(address(token), SERVICE_ACTION_ID_B, "");

        bytes memory replacement =
            _serviceTargetData(address(childToken), 0, PRECISION - 1);
        vm.prank(address(submit));
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.AlreadyCreated.selector,
                address(token),
                SERVICE_ACTION_ID_B
            )
        );
        executor.onProposalCreated(address(token), SERVICE_ACTION_ID_B, replacement);

        require(
            executor.actionTokenAddress(address(token), SERVICE_ACTION_ID_B) == address(token),
            "phase-zero action token retained"
        );
        require(
            executor.joinTokenAddress(address(token), SERVICE_ACTION_ID_B) == address(token),
            "phase-zero alias retained"
        );
        require(
            executor.govRatioMultiplier(address(token), SERVICE_ACTION_ID_B) == 3e18,
            "phase-zero multiplier retained"
        );
        require(
            executor.publicVerifierRatio(address(token), SERVICE_ACTION_ID_B) == PRECISION / 4,
            "phase-zero verifier ratio retained"
        );
    }

    function testOnProposalCreatedRejectsDuplicateBeforeConfigValidation() external {
        _createServiceAction(SERVICE_ACTION_ID, 3e18, PRECISION / 4);

        address outsider = address(0xBEEF);
        vm.prank(outsider);
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotSubmit.selector, outsider));
        executor.onProposalCreated(address(token), SERVICE_ACTION_ID, "");

        vm.prank(address(submit));
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.AlreadyCreated.selector,
                address(token),
                SERVICE_ACTION_ID
            )
        );
        executor.onProposalCreated(address(token), SERVICE_ACTION_ID, "");

        bytes memory replacement = _serviceTargetData(address(childToken), 0, PRECISION - 1);
        vm.prank(address(submit));
        vm.expectRevert(
            abi.encodeWithSelector(
                IActionExecutorErrors.AlreadyCreated.selector,
                address(token),
                SERVICE_ACTION_ID
            )
        );
        executor.onProposalCreated(address(token), SERVICE_ACTION_ID, replacement);

        require(
            executor.actionTokenAddress(address(token), SERVICE_ACTION_ID) == address(token),
            "original action token retained"
        );
        require(
            executor.govRatioMultiplier(address(token), SERVICE_ACTION_ID) == 3e18,
            "original multiplier retained"
        );
        require(
            executor.publicVerifierRatio(address(token), SERVICE_ACTION_ID) == PRECISION / 4,
            "original verifier ratio retained"
        );
        require(
            executor.providerIncentiveRatios(address(token), SERVICE_ACTION_ID).length == 0,
            "original Provider configuration retained"
        );
    }

    function testInterfaceExposesSourceCommunityStakeReads() external {
        MockGroupManagerStakeReader stakeReader = new MockGroupManagerStakeReader();
        stakeReader.setTotalActivationStakeByRound(address(childToken), SERVICE_ROUND, 123);
        stakeReader.setActivationStakeByGroupIdByRound(address(childToken), SERVICE_ROUND, GROUP_ID, 45);
        groupAction.setGroupManagerAddress(address(stakeReader));
        executor = _deployExecutor();
        _createServiceActionOn(
            address(token),
            address(childToken),
            SERVICE_ACTION_ID,
            0,
            PRECISION / 2
        );
        _atPhase(JOIN_PHASE);

        IGroupServiceExecutor service = IGroupServiceExecutor(address(executor));
        require(
            service.joinTokenAddress(address(token), SERVICE_ACTION_ID) == address(childToken),
            "source community token exposed"
        );
        require(
            service.joinedAmountByActionId(address(token), SERVICE_ROUND, SERVICE_ACTION_ID) == 123,
            "source community total stake exposed"
        );
        require(
            service.joinedAmountByMemberId(
                address(token),
                SERVICE_ROUND,
                SERVICE_ACTION_ID,
                GROUP_ID
            ) == 45,
            "source community group stake exposed"
        );
    }

    function testProviderRatioRejectsAValueAbovePrecisionAtAnyLayer() external {
        _expectCreateRevert(
            address(token),
            _serviceTargetData(address(token), 0, PRECISION / 2, _ratios(PRECISION + 1)),
            abi.encodeWithSelector(IGroupServiceExecutorErrors.ProviderIncentiveRatioExceeded.selector, 0, PRECISION + 1, PRECISION)
        );
        _expectCreateRevert(
            address(token),
            _serviceTargetData(address(token), 0, PRECISION / 2, _ratios(PRECISION / 3, type(uint256).max)),
            abi.encodeWithSelector(
                IGroupServiceExecutorErrors.ProviderIncentiveRatioExceeded.selector, 1, type(uint256).max, PRECISION
            )
        );
    }

    function testProviderRatiosCanAllocateTheWholeOwnerBudget() external {
        uint256[] memory ratios = _ratios(PRECISION / 5, PRECISION - PRECISION / 5);
        _createServiceActionOn(address(token), address(token), SERVICE_ACTION_ID, 0, PRECISION / 2, ratios);
        uint256[] memory stored = executor.providerIncentiveRatios(address(token), SERVICE_ACTION_ID);
        require(stored.length == 2 && stored[0] == ratios[0] && stored[1] == ratios[1], "full budget allocated");
    }

    function testProviderRatioArraySupportsZeroAndTheLayerLimit() external {
        require(executor.MAX_PROVIDER_LAYERS() == MAX_PROVIDER_LAYERS, "shared layer limit");
        uint256[] memory emptyRatios = new uint256[](0);
        vm.prank(address(submit));
        executor.onProposalCreated(
            address(token), SERVICE_ACTION_ID, _serviceTargetData(address(token), 0, PRECISION / 2, emptyRatios)
        );
        require(executor.providerIncentiveRatios(address(token), SERVICE_ACTION_ID).length == 0, "empty configuration");

        uint256[] memory ratios = new uint256[](MAX_PROVIDER_LAYERS);
        uint256 ratio = PRECISION / MAX_PROVIDER_LAYERS;
        for (uint256 i = 0; i < ratios.length; ++i) ratios[i] = ratio;
        vm.prank(address(submit));
        executor.onProposalCreated(
            address(token), SERVICE_ACTION_ID + 1, _serviceTargetData(address(token), 0, PRECISION / 2, ratios)
        );
        uint256[] memory storedRatios = executor.providerIncentiveRatios(address(token), SERVICE_ACTION_ID + 1);
        require(storedRatios.length == MAX_PROVIDER_LAYERS, "maximum configuration stored");
        for (uint256 i = 0; i < storedRatios.length; ++i) {
            require(storedRatios[i] == ratio, "ratio stored by layer");
        }
    }

    function testProviderRatioArrayRejectsMoreThanTheLayerLimitAndCombinedBudgetOverflow() external {
        uint256[] memory tooManyRatios = new uint256[](MAX_PROVIDER_LAYERS + 1);
        _expectCreateRevert(
            address(token),
            _serviceTargetData(address(token), 0, PRECISION / 2, tooManyRatios),
            abi.encodeWithSelector(
                IGroupServiceExecutorErrors.TooManyProviderIncentiveRatios.selector, tooManyRatios.length, MAX_PROVIDER_LAYERS
            )
        );

        uint256[] memory ratios = new uint256[](3);
        ratios[0] = PRECISION / 2;
        ratios[1] = PRECISION / 3;
        ratios[2] = PRECISION / 4;
        _expectCreateRevert(
            address(token),
            _serviceTargetData(address(token), 0, PRECISION / 2, ratios),
            abi.encodeWithSelector(
                IGroupServiceExecutorErrors.TotalProviderIncentiveRatioExceeded.selector, PRECISION + PRECISION / 12, PRECISION
            )
        );
    }

    function testProviderRatiosAllowAZeroOrFullSingleLayer() external {
        _createServiceAction(SERVICE_ACTION_ID, 0, PRECISION / 2, 0);
        _createServiceAction(SERVICE_ACTION_ID + 1, 0, PRECISION / 2, PRECISION);
        uint256[] memory zeroRatio = executor.providerIncentiveRatios(address(token), SERVICE_ACTION_ID);
        uint256[] memory fullRatio = executor.providerIncentiveRatios(address(token), SERVICE_ACTION_ID + 1);
        require(zeroRatio.length == 1 && zeroRatio[0] == 0, "zero ratio is valid");
        require(fullRatio.length == 1 && fullRatio[0] == PRECISION, "full ratio is valid");
    }

    function testOnProposalCreatedAcceptsDirectParentToken() external {
        _atPhase(CREATION_PHASE);
        // The service token is the community token's direct parent.
        _createServiceActionOn(address(token), address(childToken), SERVICE_ACTION_ID, 0, PRECISION - 1);
        require(
            executor.actionTokenAddress(address(token), SERVICE_ACTION_ID) == address(childToken),
            "child community token bound"
        );

        _atPhase(3);
        _createServiceActionOn(address(token), address(token), SERVICE_ACTION_ID + 1, 0, PRECISION - 1);
        require(
            executor.actionTokenAddress(address(token), SERVICE_ACTION_ID + 1) == address(token), "same token bound"
        );
    }

    function testOnProposalCreatedRejectsInvalidCreationData() external {
        _expectCreateRevert(
            address(token),
            new bytes(191),
            abi.encodeWithSelector(IGroupServiceExecutorErrors.InvalidCreationDataLength.selector, 191, 192)
        );

        uint256 invalidTokenWord = (uint256(1) << 160) | uint160(address(token));
        bytes memory malformedTuple = abi.encode(uint256(32), invalidTokenWord, 0, PRECISION / 2, uint256(128), 0);
        vm.prank(address(submit));
        vm.expectRevert();
        executor.onProposalCreated(address(token), SERVICE_ACTION_ID, malformedTuple);

        _expectCreateRevert(
            address(token),
            _serviceTargetData(address(0), 0, PRECISION),
            abi.encodeWithSelector(IGroupServiceExecutorErrors.ZeroActionTokenAddress.selector)
        );
        _expectCreateRevert(
            address(token),
            _serviceTargetData(address(token), 0, PRECISION + 1),
            abi.encodeWithSelector(IGroupServiceExecutorErrors.InvalidRatioForPublicVerifier.selector, PRECISION + 1)
        );
        _expectCreateRevert(
            address(token),
            _serviceTargetData(address(token), 0, PRECISION),
            abi.encodeWithSelector(IGroupServiceExecutorErrors.InvalidRatioForPublicVerifier.selector, PRECISION)
        );
        _expectCreateRevert(
            address(token),
            _serviceTargetData(address(token), 0, 0),
            abi.encodeWithSelector(IGroupServiceExecutorErrors.InvalidRatioForPublicVerifier.selector, 0)
        );
    }

    function testOnProposalCreatedRejectsNonDirectTokenRelations() external {
        // Grandchild community token: only its direct parent may serve it.
        _expectCreateRevert(
            address(token),
            _serviceTargetData(address(grandChildToken), 0, PRECISION - 1),
            abi.encodeWithSelector(
                IGroupServiceExecutorErrors.ActionTokenParentMismatch.selector,
                address(grandChildToken),
                address(token),
                address(childToken)
            )
        );
        // A child service token cannot serve its own parent community.
        _expectCreateRevert(
            address(grandChildToken),
            _serviceTargetData(address(token), 0, PRECISION - 1),
            abi.encodeWithSelector(
                IGroupServiceExecutorErrors.ActionTokenParentMismatch.selector,
                address(token),
                address(grandChildToken),
                address(0)
            )
        );
        // Unrelated tokens in both directions.
        MockGroupServiceToken stranger = new MockGroupServiceToken();
        _expectCreateRevert(
            address(token),
            _serviceTargetData(address(stranger), 0, PRECISION - 1),
            abi.encodeWithSelector(
                IGroupServiceExecutorErrors.ActionTokenParentMismatch.selector,
                address(stranger),
                address(token),
                address(0)
            )
        );
        _expectCreateRevert(
            address(childToken),
            _serviceTargetData(address(stranger), 0, PRECISION - 1),
            abi.encodeWithSelector(
                IGroupServiceExecutorErrors.ActionTokenParentMismatch.selector,
                address(stranger),
                address(childToken),
                address(0)
            )
        );
    }

    function testOnProposalCreatedRejectsUnauthorizedCaller() external {
        _atPhase(CREATION_PHASE);
        vm.prank(address(0xBEEF));
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotSubmit.selector, address(0xBEEF)));
        executor.onProposalCreated(address(token), SERVICE_ACTION_ID, "");
    }

    function testOnProposalSubmittedChecksCallerOnly() external {
        vm.prank(address(0xBEEF));
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotSubmit.selector, address(0xBEEF)));
        executor.onProposalSubmitted(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, GROUP_ID, "");

        vm.prank(address(submit));
        executor.onProposalSubmitted(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, GROUP_ID, "");
    }

    function testOnProposalVotedChecksCallerAndData() external {
        bytes memory voteData = abi.encode(uint256(1));
        vm.prank(address(0xBEEF));
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.NotVote.selector, address(0xBEEF)));
        executor.onProposalVoted(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, GROUP_ID, 1, voteData);

        vm.prank(address(mint.voteAddress()));
        vm.expectRevert(abi.encodeWithSelector(IGroupServiceExecutorErrors.UnexpectedVoteData.selector));
        executor.onProposalVoted(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, GROUP_ID, 1, voteData);

        vm.prank(address(mint.voteAddress()));
        executor.onProposalVoted(address(token), SERVICE_ROUND, SERVICE_ACTION_ID, GROUP_ID, 1, "");
    }

    function _expectCreateRevert(
        address serviceTokenAddress,
        bytes memory creationData,
        bytes memory expectedRevert
    ) internal {
        _atPhase(CREATION_PHASE);
        vm.prank(address(submit));
        vm.expectRevert(expectedRevert);
        executor.onProposalCreated(serviceTokenAddress, SERVICE_ACTION_ID, creationData);
    }

    function _expectCurrentVoteRoundRevert() internal {
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, 1, 0));
        executor.currentVoteRound();
    }

    function _expectCurrentJoinRoundRevert() internal {
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, 1, 0));
        executor.currentJoinRound();
    }

    function _expectCurrentVerifyRoundRevert() internal {
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, 1, 0));
        executor.currentVerifyRound();
    }

    function _expectCurrentMintRoundRevert() internal {
        vm.expectRevert(abi.encodeWithSelector(IActionExecutorErrors.RoundNotStarted.selector, 1, 0));
        executor.currentMintRound();
    }
}
