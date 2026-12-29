// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupJoin} from "../src/GroupJoin.sol";
import {GroupActionExecutor} from "../src/GroupActionExecutor.sol";
import {MAX_PROVIDER_LAYERS} from "../src/ProviderIncentives.sol";
import {GroupActionExecutorTestBase, GroupActionExecutorVm} from "./GroupActionExecutorTestBase.sol";
import {MockGroupActionPhase} from "./mocks/GroupActionMocks.sol";

contract GroupActionProviderVerificationHandler {
    GroupActionExecutorVm private constant vm =
        GroupActionExecutorVm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant ACTION_ID = 21;
    uint256 private constant GROUP_ID = 5;
    uint256 private constant PROVIDER_ID = 4;
    uint256 private constant VERIFIER_ID = 6;
    uint256 private constant LAST_ROUND = 8;
    address private constant PROVIDER = address(0x1004);
    address private constant VERIFIER = address(0x1006);

    struct RoundScore {
        uint256 weighted;
        uint256 direct;
    }

    GroupActionExecutor private immutable _executor;
    GroupJoin private immutable _groupJoin;
    MockGroupActionPhase private immutable _phase;
    address private immutable _token;
    address private immutable _vote;
    mapping(uint256 round => RoundScore) private _scoreByRound;
    uint256 private _closedOwn = 1e18;
    uint256 private _nextOwn = 1e18;

    uint256 public round = 2;
    uint256 public verifiedCount;

    constructor(
        GroupActionExecutor executor,
        MockGroupActionPhase phase,
        address token,
        address vote
    ) {
        _executor = executor;
        _groupJoin = GroupJoin(executor.GROUP_JOIN_ADDRESS());
        _phase = phase;
        _token = token;
        _vote = vote;
    }

    function changeNextRoundOwn(uint256 seed) external {
        uint256 target = (seed % 9) * 1e18;
        if (target == _nextOwn) return;
        vm.prank(PROVIDER);
        if (target < _nextOwn) {
            _groupJoin.withdraw(_token, ACTION_ID, PROVIDER_ID, _nextOwn - target);
        } else {
            _groupJoin.join(_token, ACTION_ID, GROUP_ID, PROVIDER_ID, target - _nextOwn, 0, new string[](0));
        }
        _nextOwn = target;
    }

    function submitVerificationBatch(uint256 lengthSeed, uint256 scoreSeed) external {
        if (verifiedCount == 3) return;
        uint256 length = 1 + lengthSeed % (3 - verifiedCount);
        uint256[] memory scores = new uint256[](length);
        RoundScore storage expected = _scoreByRound[round];
        for (uint256 i; i < length; ++i) {
            uint256 index = verifiedCount + i;
            if (index == 0) continue; // This provider's score is zero, while its own collateral still counts.
            uint256 score = (scoreSeed >> (i * 8)) % 101;
            uint256 amount = index == 1 ? 3e18 : 4e18;
            uint256 credited = amount > _closedOwn ? _closedOwn : amount;
            scores[i] = score;
            expected.weighted += amount * score;
            expected.direct += credited * score;
        }
        vm.prank(VERIFIER);
        _executor.submitOriginScores(_token, ACTION_ID, VERIFIER_ID, GROUP_ID, verifiedCount, scores, round);
        verifiedCount += length;
    }

    function advanceVerifiedRound() external {
        if (verifiedCount != 3 || round == LAST_ROUND) return;
        vm.prank(_vote);
        _executor.onProposalVoted(_token, round + 2, ACTION_ID, 1, 100e18, abi.encode(VERIFIER_ID));
        ++round;
        uint256 phase = round + 2;
        _phase.setCurrentPhase(phase);
        vm.roll(phase * 1000);
        _closedOwn = _nextOwn;
        verifiedCount = 0;
    }

    function expectedScore(uint256 verifiedRound) external view returns (RoundScore memory) {
        return _scoreByRound[verifiedRound];
    }
}

contract GroupActionProviderAttributionInvariantTest is GroupActionExecutorTestBase {
    GroupActionProviderVerificationHandler private _handler;

    function setUp() public override {
        super.setUp();
        _openJoinPhase();
        _fundJoinTokenFor(GROUP_OWNER, 1e18);
        _fundJoinTokenFor(PROVIDER, 16e18);
        _grantQuota(GROUP_ID, PROVIDER_ID, 1e18);
        _join(PROVIDER_ID, 1e18, GROUP_ID);
        _join(PROVIDER_ID, 1e18, 0);
        _grantQuota(PROVIDER_ID, MEMBER1_ID, 3e18);
        _grantQuota(PROVIDER_ID, MEMBER2_ID, 4e18);
        _join(MEMBER1_ID, 3e18, PROVIDER_ID);
        _join(MEMBER2_ID, 4e18, PROVIDER_ID);
        for (uint256 r = CREATION_PHASE; r <= 9; ++r) {
            vote.setVotesNum(address(token), r, 1000e18);
            vote.setVotesNumByProposalId(address(token), r, ACTION_ID, 1000e18);
            _setProposalReward(address(token), r, ACTION_ID, PROPOSAL_REWARD);
        }
        _castVotesForAt(VERIFIER_ID, 100e18, CREATION_PHASE + 1);
        _atPhase(4);
        _handler = new GroupActionProviderVerificationHandler(executor, phase, address(token), address(vote));
    }

    function targetContracts() public view returns (address[] memory targets) {
        targets = new address[](1);
        targets[0] = address(_handler);
    }

    function testOracleExercisesSplitVerificationAndTwoRounds() external {
        _handler.changeNextRoundOwn(0);
        _handler.submitVerificationBatch(1, 100 << 8);
        _handler.submitVerificationBatch(0, 75);
        _handler.advanceVerifiedRound();
        _handler.submitVerificationBatch(2, (100 << 8) | (75 << 16));
        require(_handler.round() == 3 && _handler.verifiedCount() == 3);
        invariant_VerifiedBatchesMatchTheClosedRoundModel();
    }

    function invariant_VerifiedBatchesMatchTheClosedRoundModel() public view {
        uint256 round = _handler.round();
        uint256 verifiedCount = _handler.verifiedCount();
        require(executor.verifiedMemberCount(address(token), round, ACTION_ID, GROUP_ID) == verifiedCount, "batch cursor matches");
        uint256 lastClosed = verifiedCount == 3 ? round : round - 1;
        for (uint256 r = CREATION_PHASE; r <= lastClosed; ++r) {
            GroupActionProviderVerificationHandler.RoundScore memory expected = _handler.expectedScore(r);
            require(executor.totalActionFinalScore(address(token), r, ACTION_ID) == expected.weighted, "weighted actor scores match");
            for (uint256 layer; layer < MAX_PROVIDER_LAYERS; ++layer) {
                (uint256 direct,) = executor.providerScoreAtLayer(address(token), r, ACTION_ID, GROUP_ID, PROVIDER_ID, layer);
                (uint256 owner, uint256 total) = executor.providerScoreAtLayer(address(token), r, ACTION_ID, GROUP_ID, GROUP_ID, layer);
                require(direct == (layer == 0 ? expected.direct : 0), "closed round's provider score");
                require(owner + direct == total && total == expected.weighted, "each layer conserves its round's weighted score");
            }
        }
    }
}
