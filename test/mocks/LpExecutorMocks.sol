// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {RoundHistoryUint256} from "@libs/RoundHistoryUint256.sol";

import {IPhase} from "@core/interfaces/IPhase.sol";

import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

contract MockLpPhase {
    error PhaseInfoNotConfigured(uint256 phase);

    struct PhaseInfo {
        uint256 startBlock;
        uint256 phaseBlocks;
    }

    uint256 internal _currentPhase;
    mapping(uint256 => PhaseInfo) internal _phaseInfoByPhase;

    function setCurrentPhase(uint256 currentPhase_) external {
        _currentPhase = currentPhase_;
    }

    function setPhaseInfo(uint256 phase, uint256 startBlock, uint256 phaseBlocks) external {
        _phaseInfoByPhase[phase] = PhaseInfo(startBlock, phaseBlocks);
    }

    function currentPhase() external view returns (uint256) {
        return _currentPhase;
    }

    function phaseInfo(uint256 phase) external view returns (uint256 startBlock, uint256 phaseBlocks) {
        PhaseInfo memory info = _phaseInfoByPhase[phase];
        if (info.phaseBlocks == 0) {
            revert PhaseInfoNotConfigured(phase);
        }
        return (info.startBlock, info.phaseBlocks);
    }
}

contract MockLpStake {
    using RoundHistoryUint256 for RoundHistoryUint256.History;
    address public memberNFTAddress;
    address public phaseAddress;
    address public pairFactoryAddress;

    // tokenAddress => total valid gov govPowerAmount
    mapping(address => RoundHistoryUint256.History) internal _totalGovPower;
    // tokenAddress => memberId => valid gov govPowerAmount
    mapping(address => mapping(uint256 => RoundHistoryUint256.History)) internal _govPower;

    function setMemberNFTAddress(address memberNFTAddress_) external {
        memberNFTAddress = memberNFTAddress_;
    }

    function setPhaseAddress(address phaseAddress_) external {
        phaseAddress = phaseAddress_;
    }

    function setPairFactoryAddress(address pairFactoryAddress_) external {
        pairFactoryAddress = pairFactoryAddress_;
    }

    function MEMBER_NFT_ADDRESS() external view returns (address) {
        return memberNFTAddress;
    }

    function PHASE_ADDRESS() external view returns (address) {
        return phaseAddress;
    }

    function PAIR_FACTORY_ADDRESS() external view returns (address) {
        return pairFactoryAddress;
    }

    function setTotalGovPower(address tokenAddress, uint256 govPowerAmount) external {
        _totalGovPower[tokenAddress].record(IPhase(phaseAddress).currentPhase(), govPowerAmount);
    }

    function setGovPower(address tokenAddress, uint256 memberId, uint256 govPowerAmount) external {
        _govPower[tokenAddress][memberId].record(IPhase(phaseAddress).currentPhase(), govPowerAmount);
    }

    function setTotalGovPower(address tokenAddress, uint256 round, uint256 govPowerAmount) external {
        _totalGovPower[tokenAddress].record(round, govPowerAmount);
    }

    function setGovPower(address tokenAddress, uint256 round, uint256 memberId, uint256 govPowerAmount) external {
        _govPower[tokenAddress][memberId].record(round, govPowerAmount);
    }

    function totalGovPower(address tokenAddress, uint256 round) external view returns (uint256) {
        return _totalGovPower[tokenAddress].value(round);
    }

    function govPower(
        address tokenAddress,
        uint256 round,
        uint256 memberId
    ) external view returns (uint256) {
        return _govPower[tokenAddress][memberId].value(round);
    }
}

contract MockLpMemberNFT {
    mapping(uint256 => address) internal _owners;

    function setOwner(uint256 memberId, address owner) external {
        _owners[memberId] = owner;
    }

    function ownerOf(uint256 memberId) external view returns (address) {
        address owner = _owners[memberId];
        if (owner == address(0)) {
            revert IERC721Errors.ERC721NonexistentToken(memberId);
        }
        return owner;
    }
}

contract MockRevertingPair {
    error TokenReverted();

    function token0() external pure returns (address) {
        revert TokenReverted();
    }

    function token1() external pure returns (address) {
        revert TokenReverted();
    }
}

contract MockRevertingPairToken1 {
    error Token1Reverted();

    address internal immutable _token0;

    constructor(address token0_) {
        _token0 = token0_;
    }

    function token0() external view returns (address) {
        return _token0;
    }

    function token1() external pure returns (address) {
        revert Token1Reverted();
    }
}

contract MockRevertingPairFactory {
    error GetPairReverted();

    function getPair(address, address) external pure returns (address) {
        revert GetPairReverted();
    }
}

contract MockERC20 {
    mapping(address => uint256) internal _balanceOf;
    uint256 internal _totalSupply;

    bool public failTransfer;
    uint256 public transferCalls;
    uint256 public burnCalls;
    uint256 public lastBurnAmount;

    function setFailTransfer(bool failTransfer_) external {
        failTransfer = failTransfer_;
    }

    function mint(address to, uint256 amount) external {
        _totalSupply += amount;
        _balanceOf[to] += amount;
    }

    function burn(uint256 amount) external {
        burnCalls++;
        lastBurnAmount = amount;
        _balanceOf[msg.sender] -= amount;
        _totalSupply -= amount;
    }

    function balanceOf(address account) external view returns (uint256) {
        return _balanceOf[account];
    }

    function totalSupply() external view returns (uint256) {
        return _totalSupply;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        transferCalls++;
        if (failTransfer) {
            return false;
        }
        _balanceOf[msg.sender] -= amount;
        _balanceOf[to] += amount;
        return true;
    }
}
