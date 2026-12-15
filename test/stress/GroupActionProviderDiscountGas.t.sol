// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {Vm} from "@forge-std/Vm.sol";
import {GroupActionExecutorTestBase} from "../GroupActionExecutorTestBase.sol";
import {GroupActionCreationParams} from "../../src/interfaces/IGroupActionExecutor.sol";
import {MAX_PROVIDER_LAYERS} from "../../src/ProviderIncentives.sol";

contract GroupActionProviderDiscountGasTest is GroupActionExecutorTestBase {
    uint256 private constant MEASURED_ACTION = ACTION_ID + 1;
    uint256 private constant ACTOR_COUNT = 100;
    uint256 private constant FIRST_ACTOR = 101;
    uint256 private constant FIRST_PROVIDER = 1_001;

    function _groupCreationParams() internal view override returns (GroupActionCreationParams memory params) {
        params = super._groupCreationParams();
        params.minJoinAmount = 1;
    }
    uint256 private constant ACTOR_AMOUNT = 2;
    uint256 private constant PROVIDER_OWN = 1;
    uint256 private constant ORIGIN_SCORE = 100;
    uint256 private constant VERIFY_BUDGET = 8_000_000;
    uint256 private constant DISTINCT_BATCH_SIZE = 6;
    // Stride 16 makes every Provider id share the same cache slot, so the fixture can
    // represent colliding memberIds instead of only consecutive (collision-free) ones.
    uint256 private providerStride = 1;

    event log_named_uint(
        string key,
        uint256 value
    );

    function testGasSharedProvidersFirstWritesAcrossAllSevenLayers() external {
        uint256 round = _prepareBenchmark(true);
        uint256[] memory scores = _scores(ACTOR_COUNT, ORIGIN_SCORE);
        _coolExecutor();
        vm.prank(VERIFIER);
        executor.submitOriginScores{gas: VERIFY_BUDGET}(address(token), MEASURED_ACTION, VERIFIER_ID, GROUP_ID, 0, scores);
        emit log_named_uint({key: "shared seven Providers, first 100 actor scores", value: Vm(address(vm)).lastFrameGas().gasTotalUsed});
        _checkDiscountedFirstWrites(round, true);
    }

    function testGasSharedProvidersWithCollidingIdsStayWithinBudget() external {
        providerStride = 16;
        uint256 round = _prepareBenchmark(true);
        uint256[] memory scores = _scores(ACTOR_COUNT, ORIGIN_SCORE);
        _coolExecutor();
        vm.prank(VERIFIER);
        // Gas-limited call: exceeding VERIFY_BUDGET reverts and fails the test, so this is a hard gate.
        executor.submitOriginScores{gas: VERIFY_BUDGET}(address(token), MEASURED_ACTION, VERIFIER_ID, GROUP_ID, 0, scores);
        emit log_named_uint({
            key: "shared seven Providers with colliding ids, first 100 actor scores",
            value: Vm(address(vm)).lastFrameGas().gasTotalUsed
        });
        _checkDiscountedFirstWrites(round, true);
    }

    function testGasDistinctProvidersFirstWritesAcrossAllSevenLayers() external {
        uint256 round = _prepareBenchmark(false);
        uint256[] memory scores = _scores(ACTOR_COUNT, ORIGIN_SCORE);
        _coolExecutor();
        vm.prank(VERIFIER);
        executor.submitOriginScores(address(token), MEASURED_ACTION, VERIFIER_ID, GROUP_ID, 0, scores);
        emit log_named_uint({key: "700 distinct Providers, first 100 actor scores", value: Vm(address(vm)).lastFrameGas().gasTotalUsed});
        _checkDiscountedFirstWrites(round, false);
    }

    function testDistinctProviderRosterFitsTheEightMillionBudgetInSmallerBatches() external {
        uint256 round = _prepareBenchmark(false);
        bytes memory callData = abi.encodeCall(
            executor.submitOriginScores,
            (address(token), MEASURED_ACTION, VERIFIER_ID, GROUP_ID, 0, _scores(ACTOR_COUNT, ORIGIN_SCORE))
        );
        _coolExecutor();
        vm.prank(VERIFIER);
        (bool fits, bytes memory revertData) = address(executor).call{gas: VERIFY_BUDGET}(callData);
        require(!fits && revertData.length == 0, "100 distinct chains exhaust the call budget");
        require(executor.verifiedMemberCount(address(token), round, MEASURED_ACTION, GROUP_ID) == 0, "exhaustion leaves the cursor unchanged");

        uint256 maxGas;
        for (uint256 cursor; cursor < ACTOR_COUNT; cursor += DISTINCT_BATCH_SIZE) {
            uint256 remaining = ACTOR_COUNT - cursor;
            uint256 size = remaining < DISTINCT_BATCH_SIZE ? remaining : DISTINCT_BATCH_SIZE;
            uint256[] memory scores = _scores(size, ORIGIN_SCORE);
            _coolExecutor();
            vm.prank(VERIFIER);
            executor.submitOriginScores{gas: VERIFY_BUDGET}(address(token), MEASURED_ACTION, VERIFIER_ID, GROUP_ID, cursor, scores);
            uint256 used = Vm(address(vm)).lastFrameGas().gasTotalUsed;
            if (used > maxGas) maxGas = used;
        }
        emit log_named_uint({key: "maximum gas for a distinct batch of six actors", value: maxGas});
        _checkDiscountedFirstWrites(round, false);
    }

    function testDistinctRosterSettlesTheWholeRoundWithinTheBudget() external {
        uint256 round = _prepareBenchmark(false);
        uint256 totalRows = ACTOR_COUNT + ACTOR_COUNT * MAX_PROVIDER_LAYERS;
        uint256 maxGas;
        uint256 totalGas;
        uint256 submissions;
        uint256 cursor;
        while (!executor.isRoundVerified(address(token), round, MEASURED_ACTION)) {
            uint256 remaining = totalRows - cursor;
            uint256 size = remaining < DISTINCT_BATCH_SIZE ? remaining : DISTINCT_BATCH_SIZE;
            _coolExecutor();
            vm.prank(VERIFIER);
            // Every submission is gated by the same budget, including the zero-score provider rows.
            executor.submitOriginScores{gas: VERIFY_BUDGET}(
                address(token), MEASURED_ACTION, VERIFIER_ID, GROUP_ID, cursor, _scores(size, ORIGIN_SCORE)
            );
            uint256 used = Vm(address(vm)).lastFrameGas().gasTotalUsed;
            if (used > maxGas) maxGas = used;
            totalGas += used;
            cursor += size;
            ++submissions;
        }
        require(executor.isRoundVerified(address(token), round, MEASURED_ACTION), "round settles inside the budget");
        emit log_named_uint({key: "distinct roster submissions to settle", value: submissions});
        emit log_named_uint({key: "distinct roster peak submission gas", value: maxGas});
        emit log_named_uint({key: "distinct roster total gas", value: totalGas});
    }

    function _prepareBenchmark(bool shared) private returns (uint256 round) {
        Vm forgeVm = Vm(address(vm));
        forgeVm.pauseGasMetering();
        forgeVm.pauseTracing();
        this.prepareProviderRoster(shared);
        forgeVm.resumeTracing();
        forgeVm.resumeGasMetering();
        round = shared ? CREATION_PHASE + 1 : CREATION_PHASE;
        _atPhase(round + 2);
        _setProposalReward(address(token), round, MEASURED_ACTION, PROPOSAL_REWARD);
        require(executor.verifiedMemberCount(address(token), round, MEASURED_ACTION, GROUP_ID) == 0, "first score writes");
    }

    // Set up the separate transactions in one Forge call to keep the setup cost out of the benchmark.
    function prepareProviderRoster(bool shared) external {
        _createActionWith(MEASURED_ACTION, _targetDataWithTraceDepth(MAX_PROVIDER_LAYERS));
        _fundVerifierStakeFor(VERIFIER);
        vm.prank(VERIFIER);
        executor.joinVerifierCandidate(address(token), MEASURED_ACTION, VERIFIER_ID, "benchmark verifier");
        vote.setVotesNum(address(token), CREATION_PHASE, 2000e18);
        vote.setVotesNumByProposalId(address(token), CREATION_PHASE, MEASURED_ACTION, 1000e18);
        _castVotesForActionAt(MEASURED_ACTION, MEMBER1_ID, VERIFIER_ID, 100e18, CREATION_PHASE);
        _atPhase(CREATION_PHASE + 1);
        if (shared) _castVotesForActionAt(MEASURED_ACTION, MEMBER1_ID, VERIFIER_ID, 100e18, CREATION_PHASE + 1);
        _fundTokenFor(GROUP_OWNER, 2 * ACTIVATION_STAKE);
        _activateBenchmarkAction(ACTION_ID);
        _activateBenchmarkAction(MEASURED_ACTION);
        _fundJoinTokenFor(GROUP_OWNER, 10_000);

        // Establish the permanent DAG in a separate action so the measured action can order
        // the 100 actors first while still including all of their providers in its round snapshot.
        uint256 chainCount = shared ? 1 : ACTOR_COUNT;
        for (uint256 chain; chain < chainCount; ++chain) _establishChain(chain);
        for (uint256 i; i < ACTOR_COUNT; ++i) {
            uint256 actorId = FIRST_ACTOR + i;
            memberNFT.setOwner(actorId, GROUP_OWNER);
            _grantAndSpend(_providerId(shared ? 0 : i, 0), actorId);
            _joinBenchmarkOwn(MEASURED_ACTION, actorId, ACTOR_AMOUNT);
        }
        for (uint256 chain; chain < chainCount; ++chain) {
            for (uint256 layer; layer < MAX_PROVIDER_LAYERS; ++layer) {
                _joinBenchmarkOwn(MEASURED_ACTION, _providerId(chain, layer), PROVIDER_OWN);
            }
        }
    }

    function _activateBenchmarkAction(uint256 actionId) private {
        vm.prank(GROUP_OWNER);
        groupManager.activateGroup(address(token), actionId, GROUP_ID, "benchmark");
    }

    function _establishChain(uint256 chain) private {
        for (uint256 layer = MAX_PROVIDER_LAYERS; layer != 0; --layer) {
            uint256 providerId = _providerId(chain, layer - 1);
            memberNFT.setOwner(providerId, GROUP_OWNER);
            if (layer == MAX_PROVIDER_LAYERS) {
                _joinBenchmarkOwn(ACTION_ID, providerId, PROVIDER_OWN);
            } else {
                uint256 upstreamId = _providerId(chain, layer);
                _grantAndSpend(upstreamId, providerId);
            }
        }
    }

    function _joinBenchmarkOwn(uint256 actionId, uint256 memberId, uint256 amount) private {
        vm.prank(GROUP_OWNER);
        executor.join(address(token), actionId, GROUP_ID, memberId, amount, 0, new string[](0));
    }

    function _grantAndSpend(uint256 providerId, uint256 memberId) private {
        vm.prank(GROUP_OWNER);
        executor.addProviderQuota(address(token), ACTION_ID, GROUP_ID, providerId, _ids(memberId), _ids(PROVIDER_OWN));
        vm.prank(GROUP_OWNER);
        executor.join(address(token), ACTION_ID, GROUP_ID, memberId, PROVIDER_OWN, providerId, new string[](0));
    }

    function _providerId(uint256 chain, uint256 layer) private view returns (uint256) {
        return FIRST_PROVIDER + (chain * MAX_PROVIDER_LAYERS + layer) * providerStride;
    }

    function _coolExecutor() private {
        Vm(address(vm)).cool(address(executor));
    }

    function _scores(uint256 count, uint256 score) private pure returns (uint256[] memory originScores) {
        originScores = new uint256[](count);
        for (uint256 i; i < count; ++i) originScores[i] = score;
    }

    function _checkDiscountedFirstWrites(uint256 round, bool shared) private {
        uint256 providers = shared ? MAX_PROVIDER_LAYERS : ACTOR_COUNT * MAX_PROVIDER_LAYERS;
        uint256 expectedScore = ACTOR_COUNT * ACTOR_AMOUNT * ORIGIN_SCORE;
        require(executor.verifiedMemberCount(address(token), round, MEASURED_ACTION, GROUP_ID) == ACTOR_COUNT);
        require(executor.totalActionFinalScore(address(token), round, MEASURED_ACTION) == expectedScore);
        (, uint256 indexedProviders) = executor.providerIdsWithPositiveScoreByActionIdByGroupId(
            address(token), round, MEASURED_ACTION, GROUP_ID, 0, 0, false
        );
        require(indexedProviders == providers + 1, "all positive providers and the owner are first-written");

        // Complete the provider rows at zero origin score so the amount and score views are available.
        for (uint256 i; i < providers; i += ACTOR_COUNT) {
            uint256 count = providers - i < ACTOR_COUNT ? providers - i : ACTOR_COUNT;
            vm.prank(VERIFIER);
            executor.submitOriginScores(address(token), MEASURED_ACTION, VERIFIER_ID, GROUP_ID, ACTOR_COUNT + i, _scores(count, 0));
        }
        require(executor.isRoundVerified(address(token), round, MEASURED_ACTION));
        _assertLayerScores(round, shared);
    }

    function _assertLayerScores(uint256 round, bool shared) private view {
        uint256 share = (shared ? ACTOR_COUNT : 1) * PROVIDER_OWN * ORIGIN_SCORE;
        for (uint256 layer; layer < MAX_PROVIDER_LAYERS; ++layer) {
            (uint256 score, uint256 groupScore) = executor.providerScoreAtLayer(address(token), round, MEASURED_ACTION, GROUP_ID, GROUP_ID, layer);
            require(score == ACTOR_COUNT * ORIGIN_SCORE && groupScore == 2 * score, "owner receives the other half on every layer");
            (score,) = executor.providerScoreAtLayer(address(token), round, MEASURED_ACTION, GROUP_ID, _providerId(0, layer), layer);
            require(score == share, "provider's own amount is strictly below actor amount");
        }
    }
}
