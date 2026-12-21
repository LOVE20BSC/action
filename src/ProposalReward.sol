// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IMint, ProposalRewardStatus} from "@core/interfaces/IMint.sol";

library ProposalReward {
    function settlement(
        address mintAddress,
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    ) internal view returns (uint256 amount, bool minted) {
        ProposalRewardStatus status;
        (amount, status) = IMint(mintAddress).proposalRewardSettlement(tokenAddress, round, proposalId);
        if (status == ProposalRewardStatus.Cancelled) {
            // forge-lint: disable-next-line(boolean-cst)
            return (0, false);
        }
        minted = status == ProposalRewardStatus.Minted;
    }

    function mintIfNeeded(
        address mintAddress,
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    ) internal returns (uint256 amount) {
        bool minted;
        (amount, minted) = settlement(mintAddress, tokenAddress, round, proposalId);
        if (minted || amount == 0) return amount;
        return mint(mintAddress, tokenAddress, round, proposalId);
    }

    function mint(
        address mintAddress,
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    ) internal returns (uint256 amount) {
        return IMint(mintAddress).mintProposalReward(tokenAddress, round, proposalId, address(this));
    }

    function cancel(
        address mintAddress,
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    ) internal {
        IMint(mintAddress).cancelProposalReward(tokenAddress, round, proposalId);
    }
}
