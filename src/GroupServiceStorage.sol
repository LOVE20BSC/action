// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {RoundHistoryUint256Array} from "@libs/RoundHistoryUint256Array.sol";
import {RoundHistoryUint256Set} from "@libs/RoundHistoryUint256Set.sol";

library GroupServiceStorage {
    uint256 constant PRECISION = 1e18;
    uint256 constant MAX_PARTNERS_PER_ACTION = 8;
    uint256 constant MAX_PARTNER_ACTIONS_PER_TOKEN_GROUP = 16;
    uint256 constant MAX_REWARDS_PER_BATCH = 32;

    struct Protocol {
        address memberNFTAddress;
        address groupActionExecutorAddress;
        address mintAddress;
        address stakeAddress;
    }

    struct MemberRewardKey {
        address tokenAddress;
        uint256 round;
        uint256 actionId;
        uint256 memberId;
    }

    struct VotedServiceAction {
        address serviceTokenAddress;
        uint256 serviceActionId;
    }

    struct Layout {
        // serviceTokenAddress => serviceActionId => action token address
        mapping(address => mapping(uint256 => address)) actionTokenAddressByActionId;
        // serviceTokenAddress => serviceActionId => gov ratio multiplier for the group owner (1e18 precision)
        mapping(address => mapping(uint256 => uint256)) govRatioMultiplierByActionId;
        // serviceTokenAddress => serviceActionId => ratio for the public verifier (1e18 precision)
        mapping(address => mapping(uint256 => uint256)) publicVerifierRatioByActionId;
        // serviceTokenAddress => serviceActionId => Provider ratios in layer order (1e18 precision)
        mapping(address => mapping(uint256 => uint256[])) providerIncentiveRatiosByActionId;
        // serviceTokenAddress => serviceActionId => creation vote round
        mapping(address => mapping(uint256 => uint256)) createdRoundByActionId;
        // serviceTokenAddress => serviceActionId => round => memberId => settled verifier reward
        mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => uint256))))
            verifierRewardByMemberId;
        // serviceTokenAddress => serviceActionId => round => groupId => owner overflow already burned
        mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => uint256)))) ownerBurnByGroupId;
        // serviceTokenAddress => serviceActionId => round => memberId => owner reward retained by the member
        mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => uint256))))
            ownerRemainingByMemberId;

        // sourceTokenAddress => sourceActionId => groupId => round => partner ids
        mapping(address => mapping(uint256 => mapping(uint256 => RoundHistoryUint256Array.History)))
            partnerIdsHistory;
        // sourceTokenAddress => sourceActionId => groupId => round => ratios
        mapping(address => mapping(uint256 => mapping(uint256 => RoundHistoryUint256Array.History))) ratiosHistory;
        // sourceTokenAddress => groupId => round => source action ids with partners
        mapping(address => mapping(uint256 => RoundHistoryUint256Set.Storage)) actionIdsWithPartners;
        // serviceTokenAddress => serviceActionId => round => groupId => sourceActionId => memberId
        mapping(
            address
                => mapping(
                uint256 => mapping(uint256 => mapping(uint256 => mapping(uint256 => mapping(uint256 => uint256))))
            )
        ) mintedPartnerRewardByMemberId;

        // sourceTokenAddress => partnerId => groups with configured rewards by round
        mapping(address => mapping(uint256 => RoundHistoryUint256Set.Storage)) partnerGroupIdsByPartnerId;
        // sourceTokenAddress => partnerId => groupId => source action ids by round
        mapping(address => mapping(uint256 => mapping(uint256 => RoundHistoryUint256Set.Storage)))
            partnerActionIdsByGroupIdByPartnerId;

        // sourceTokenAddress => round => groupId => positive source reward total (zero if uncached)
        mapping(address => mapping(uint256 => mapping(uint256 => uint256))) totalSourceRewardByGroupId;

        // serviceTokenAddress => serviceActionId => round => groupId => sourceActionId => memberId
        mapping(
            address
                => mapping(
                uint256 => mapping(uint256 => mapping(uint256 => mapping(uint256 => mapping(uint256 => uint256))))
            )
        ) mintedProviderRewardByMemberId;

        // actionTokenAddress => round => service actions in first-positive-vote order
        mapping(address => mapping(uint256 => VotedServiceAction[])) votedServiceActionsByActionTokenAddress;
        // serviceTokenAddress => serviceActionId => latest indexed positive vote round
        mapping(address => mapping(uint256 => uint256)) lastVotedRoundByActionId;
    }

    function sourceTokenAddressForRound(
        Layout storage self,
        address serviceTokenAddress,
        uint256 round,
        uint256 serviceActionId
    ) internal view returns (address) {
        if (round < self.createdRoundByActionId[serviceTokenAddress][serviceActionId]) return address(0);
        return self.actionTokenAddressByActionId[serviceTokenAddress][serviceActionId];
    }
}
