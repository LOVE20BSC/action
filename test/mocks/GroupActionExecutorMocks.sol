// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IPhase} from "@core/interfaces/IPhase.sol";

// Simulates an executor callback that consumes all gas forwarded to it.
contract ExhaustedGroupCallbacks {
    fallback() external {
        assembly ("memory-safe") {
            invalid()
        }
    }
}

contract MockGroupActionExecutorStake {
    address public memberNFTAddress;
    address public phaseAddress;
    address public voteAddress;
    address public LAUNCH_ADDRESS;

    // tokenAddress => total valid gov govPowerAmount
    mapping(address => uint256) internal _totalGovPower;
    // tokenAddress => memberId => valid gov govPowerAmount
    mapping(address => mapping(uint256 => uint256)) internal _govPower;

    function setMemberNFTAddress(address memberNFTAddress_) external {
        memberNFTAddress = memberNFTAddress_;
    }

    function setPhaseAddress(address phaseAddress_) external {
        phaseAddress = phaseAddress_;
    }

    function setVoteAddress(address voteAddress_) external {
        voteAddress = voteAddress_;
    }

    function setLaunchAddress(address launchAddress) external {
        LAUNCH_ADDRESS = launchAddress;
    }

    function MEMBER_NFT_ADDRESS() external view returns (address) {
        return memberNFTAddress;
    }

    function PHASE_ADDRESS() external view returns (address) {
        return phaseAddress;
    }

    function VOTE_ADDRESS() external view returns (address) {
        return voteAddress;
    }

    function setTotalGovPower(address tokenAddress, uint256 govPowerAmount) external {
        _totalGovPower[tokenAddress] = govPowerAmount;
    }

    function setGovPower(address tokenAddress, uint256 memberId, uint256 govPowerAmount) external {
        _govPower[tokenAddress][memberId] = govPowerAmount;
    }

    // The real `Stake` is round-keyed; this double answers only the phase's current round (zero otherwise).
    function totalGovPower(address tokenAddress, uint256 round) external view returns (uint256) {
        if (round != IPhase(phaseAddress).currentPhase()) return 0;
        return _totalGovPower[tokenAddress];
    }

    function govPower(
        address tokenAddress,
        uint256 round,
        uint256 memberId
    ) external view returns (uint256) {
        if (round != IPhase(phaseAddress).currentPhase()) return 0;
        return _govPower[tokenAddress][memberId];
    }
}

contract MockGroupActionVote {
    address public stakeAddress;

    // tokenAddress => round => totalVoteAmount
    mapping(address => mapping(uint256 => uint256)) internal _totalVoteAmountByRound;
    // tokenAddress => round => proposalId => voteAmount
    mapping(address => mapping(uint256 => mapping(uint256 => uint256))) internal _voteAmountByProposalId;

    function setStakeAddress(address stakeAddress_) external {
        stakeAddress = stakeAddress_;
    }

    function STAKE_ADDRESS() external view returns (address) {
        return stakeAddress;
    }

    function setVotesNum(address tokenAddress, uint256 round, uint256 votes) external {
        _totalVoteAmountByRound[tokenAddress][round] = votes;
    }

    function setVotesNumByProposalId(address tokenAddress, uint256 round, uint256 proposalId, uint256 votes) external {
        _voteAmountByProposalId[tokenAddress][round][proposalId] = votes;
    }

    function totalVoteAmount(address tokenAddress, uint256 round) external view returns (uint256) {
        return _totalVoteAmountByRound[tokenAddress][round];
    }

    function voteAmountByProposalId(address tokenAddress, uint256 round, uint256 proposalId) external view returns (uint256) {
        return _voteAmountByProposalId[tokenAddress][round][proposalId];
    }
}

contract MockGroupActionToken {
    mapping(address => uint256) internal _balanceOf;
    mapping(address => mapping(address => uint256)) internal _allowance;
    uint256 internal _totalSupply;
    uint256 public transferFeeBps;

    function setTransferFeeBps(uint256 feeBps) external {
        transferFeeBps = feeBps;
    }

    function mint(address to, uint256 amount) external {
        _totalSupply += amount;
        _balanceOf[to] += amount;
    }

    function balanceOf(address account) external view returns (uint256) {
        return _balanceOf[account];
    }

    function burn(uint256 amount) external {
        _balanceOf[msg.sender] -= amount;
        _totalSupply -= amount;
    }

    function totalSupply() external view returns (uint256) {
        return _totalSupply;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        _allowance[msg.sender][spender] = amount;
        return true;
    }

    function allowance(address owner, address spender) external view returns (uint256) {
        return _allowance[owner][spender];
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        uint256 fee = amount * transferFeeBps / 10_000;
        _balanceOf[msg.sender] -= amount;
        _balanceOf[to] += amount - fee;
        _totalSupply -= fee;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = _allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            _allowance[from][msg.sender] = allowed - amount;
        }
        uint256 fee = amount * transferFeeBps / 10_000;
        _balanceOf[from] -= amount;
        _balanceOf[to] += amount - fee;
        _totalSupply -= fee;
        return true;
    }
}
