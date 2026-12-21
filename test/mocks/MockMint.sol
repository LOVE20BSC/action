// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IMintErrors, ProposalRewardStatus} from "@core/interfaces/IMint.sol";

contract MockMint {
    error MintProposalRewardReverted();
    error ZeroRecipientAddress();

    address public memberNFTAddress;
    address public phaseAddress;
    address public submitAddress;
    address public voteAddress;

    mapping(bytes32 => uint256) internal _rewardAmount;
    mapping(bytes32 => ProposalRewardStatus) internal _rewardStatus;

    bool public revertMint;
    bool public mintReturnAmountConfigured;
    uint256 public mintReturnAmount;
    uint256 public mintRewardCalls;
    uint256 public cancelRewardCalls;
    address public lastMintTokenAddress;
    uint256 public lastMintRound;
    uint256 public lastMintProposalId;
    address public lastMintRecipient;
    address public lastCancelCaller;
    address public lastCancelTokenAddress;
    uint256 public lastCancelRound;
    uint256 public lastCancelProposalId;

    function setMemberNFTAddress(address memberNFTAddress_) external {
        memberNFTAddress = memberNFTAddress_;
    }

    function setPhaseAddress(address phaseAddress_) external {
        phaseAddress = phaseAddress_;
    }

    function setSubmitAddress(address submitAddress_) external {
        submitAddress = submitAddress_;
    }

    function setVoteAddress(address voteAddress_) external {
        voteAddress = voteAddress_;
    }

    function MEMBER_NFT_ADDRESS() external view returns (address) {
        return memberNFTAddress;
    }

    function PHASE_ADDRESS() external view returns (address) {
        return phaseAddress;
    }

    function SUBMIT_ADDRESS() external view returns (address) {
        return submitAddress;
    }

    function VOTE_ADDRESS() external view returns (address) {
        return voteAddress;
    }

    function setRevertMint(bool revertMint_) external {
        revertMint = revertMint_;
    }

    function setMintReturnAmount(uint256 mintReturnAmount_) external {
        mintReturnAmountConfigured = true;
        mintReturnAmount = mintReturnAmount_;
    }

    function setProposalReward(
        address tokenAddress,
        uint256 round,
        uint256 proposalId,
        uint256 amount,
        ProposalRewardStatus status
    ) public {
        bytes32 key = _key(tokenAddress, round, proposalId);
        _rewardAmount[key] = amount;
        _rewardStatus[key] = status;
    }

    function proposalRewardSettlement(
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    ) external view returns (uint256 amount, ProposalRewardStatus status) {
        bytes32 key = _key(tokenAddress, round, proposalId);
        return (_rewardAmount[key], _rewardStatus[key]);
    }

    function mintProposalReward(
        address tokenAddress,
        uint256 round,
        uint256 proposalId,
        address recipient
    ) external returns (uint256 amount) {
        if (revertMint) revert MintProposalRewardReverted();
        if (recipient == address(0)) revert ZeroRecipientAddress();

        bytes32 key = _key(tokenAddress, round, proposalId);
        if (_rewardStatus[key] == ProposalRewardStatus.Minted) {
            revert IMintErrors.ProposalRewardAlreadyMinted(tokenAddress, round, proposalId);
        }

        mintRewardCalls++;
        lastMintTokenAddress = tokenAddress;
        lastMintRound = round;
        lastMintProposalId = proposalId;
        lastMintRecipient = recipient;

        amount = mintReturnAmountConfigured ? mintReturnAmount : _rewardAmount[key];
        _rewardAmount[key] = amount;
        _rewardStatus[key] = ProposalRewardStatus.Minted;
    }

    function cancelProposalReward(
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    ) external {
        bytes32 key = _key(tokenAddress, round, proposalId);
        if (_rewardStatus[key] == ProposalRewardStatus.Minted) {
            revert IMintErrors.ProposalRewardAlreadyMinted(tokenAddress, round, proposalId);
        }
        if (_rewardStatus[key] == ProposalRewardStatus.Cancelled) return;

        cancelRewardCalls++;
        lastCancelCaller = msg.sender;
        lastCancelTokenAddress = tokenAddress;
        lastCancelRound = round;
        lastCancelProposalId = proposalId;
        _rewardStatus[key] = ProposalRewardStatus.Cancelled;
    }

    function _key(
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    ) private pure returns (bytes32) {
        return keccak256(abi.encode(tokenAddress, round, proposalId));
    }
}
