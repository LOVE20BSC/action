// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IGroupJoinErrors} from "./interfaces/IGroupJoin.sol";
import {ParticipationIndexes} from "./ParticipationIndexes.sol";
import {RoundHistoryUint256} from "@libs/RoundHistoryUint256.sol";
import {RoundHistoryUint256Set} from "@libs/RoundHistoryUint256Set.sol";
import {AddressSet} from "@libs/AddressSet.sol";
import {Uint256Set} from "@libs/Uint256Set.sol";
import {RoundHistoryStringArray} from "@libs/RoundHistoryStringArray.sol";

// Linked by GroupJoin. All registration and member data live in GroupJoin's storage.
library GroupJoinStorage {
    using AddressSet for AddressSet.Storage;
    using Uint256Set for Uint256Set.Storage;
    using ParticipationIndexes for ParticipationIndexes.Storage;
    using RoundHistoryUint256 for RoundHistoryUint256.History;
    using RoundHistoryUint256Set for RoundHistoryUint256Set.Storage;
    using RoundHistoryStringArray for RoundHistoryStringArray.History;

    uint256 private constant MAX_VERIFICATION_ENTRIES = 16;
    uint256 private constant MAX_VERIFICATION_TEXT_BYTES = 1024;

    struct ActionState {
        address joinTokenAddress;
        uint8 callbackFlags;
        address executor;
        uint256 createdPhase;
        uint256 minJoinAmount;
        string[] verificationKeys;
        string[] verificationDescriptions;
        mapping(uint256 memberId => RoundHistoryStringArray.History) verificationValuesHistoryByMemberId;
    }

    struct MembershipState {
        // tokenAddress => actionId => memberId => joined round history
        mapping(address => mapping(uint256 => mapping(uint256 => RoundHistoryUint256.History))) joinedRoundHistoryByMemberId;
        // tokenAddress => actionId => memberId => group id history
        mapping(address => mapping(uint256 => mapping(uint256 => RoundHistoryUint256.History))) groupIdHistoryByMemberId;
        // tokenAddress => actionId => groupId => member ids per round
        mapping(address => mapping(uint256 => mapping(uint256 => RoundHistoryUint256Set.Storage)))
            memberIdsByGroupId;
        // tokenAddress => actionId => group ids per round
        mapping(address => mapping(uint256 => RoundHistoryUint256Set.Storage)) groupIdsByActionId;
        // groupId => memberId => count of actions the member currently joins in the group
        mapping(uint256 => mapping(uint256 => uint256)) membershipCountByGroupIdByMemberId;
        // groupId => memberId => tokenAddress => count of actions of the token the member currently joins in the group
        mapping(uint256 => mapping(uint256 => mapping(address => uint256))) membershipCountByTokenAddress;
        // groupId => memberId => token addresses of current membership
        mapping(uint256 => mapping(uint256 => AddressSet.Storage)) currentTokenAddressesByGroupIdByMemberId;
        Uint256Set.Storage currentGroupIds;
        // memberId => group ids the member currently belongs to
        mapping(uint256 => Uint256Set.Storage) currentGroupIdsByMemberId;
        Uint256Set.Storage currentMemberIds;
        // groupId => member ids currently in the group
        mapping(uint256 => Uint256Set.Storage) currentMemberIdsByGroupId;

        // tokenAddress => groupId => actions with members in the group, by join round
        mapping(address => mapping(uint256 => RoundHistoryUint256Set.Storage)) actionIdsByGroupId;
        ParticipationIndexes.Storage participationIndexes;
    }

    struct QuotaIndexState {
        AddressSet.Storage quotaTokenAddresses;
        mapping(address => Uint256Set.Storage) groupIdsByQuotaTokenAddress;
        // Quota token => group => providers for a member, or members for a provider.
        mapping(address => mapping(uint256 => Uint256Set.Storage)) counterpartyIdsByQuotaTokenAddressByGroupId;
    }

    function indexQuota(
        QuotaIndexState storage self,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 counterpartyId
    ) external {
        Uint256Set.Storage storage counterpartyIds =
            self.counterpartyIdsByQuotaTokenAddressByGroupId[quotaTokenAddress][groupId];
        counterpartyIds.add(counterpartyId);
        if (counterpartyIds.count() == 1) {
            Uint256Set.Storage storage groupIds = self.groupIdsByQuotaTokenAddress[quotaTokenAddress];
            groupIds.add(groupId);
            if (groupIds.count() == 1) {
                self.quotaTokenAddresses.add(quotaTokenAddress);
            }
        }
    }

    function unindexQuota(
        QuotaIndexState storage self,
        address quotaTokenAddress,
        uint256 groupId,
        uint256 counterpartyId
    ) external {
        Uint256Set.Storage storage counterpartyIds =
            self.counterpartyIdsByQuotaTokenAddressByGroupId[quotaTokenAddress][groupId];
        counterpartyIds.remove(counterpartyId);
        if (counterpartyIds.count() == 0) {
            Uint256Set.Storage storage groupIds = self.groupIdsByQuotaTokenAddress[quotaTokenAddress];
            groupIds.remove(groupId);
            if (groupIds.count() == 0) {
                self.quotaTokenAddresses.remove(quotaTokenAddress);
            }
        }
    }

    function registerMembership(
        MembershipState storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId
    ) external returns (bool firstMember) {
        self.joinedRoundHistoryByMemberId[tokenAddress][actionId][memberId].record(round, round);
        self.groupIdHistoryByMemberId[tokenAddress][actionId][memberId].record(round, groupId);
        self.participationIndexes.add(tokenAddress, round, actionId, memberId);
        self.memberIdsByGroupId[tokenAddress][actionId][groupId].add(round, memberId);
        firstMember = self.groupIdsByActionId[tokenAddress][actionId].add(round, groupId);
        if (firstMember) {
            self.actionIdsByGroupId[tokenAddress][groupId].add(round, actionId);
        }

        uint256 membershipCount = ++self.membershipCountByGroupIdByMemberId[groupId][memberId];
        if (membershipCount == 1) {
            self.currentMemberIdsByGroupId[groupId].add(memberId);
            self.currentGroupIdsByMemberId[memberId].add(groupId);
            self.currentMemberIds.add(memberId);
            self.currentGroupIds.add(groupId);
        }
        uint256 tokenCount = ++self.membershipCountByTokenAddress[groupId][memberId][tokenAddress];
        if (tokenCount == 1) {
            self.currentTokenAddressesByGroupIdByMemberId[groupId][memberId].add(tokenAddress);
        }
    }

    function clearMembership(
        MembershipState storage self,
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId,
        uint256 memberId
    ) external returns (bool lastMember) {
        self.joinedRoundHistoryByMemberId[tokenAddress][actionId][memberId].record(round, 0);
        self.groupIdHistoryByMemberId[tokenAddress][actionId][memberId].record(round, 0);
        self.participationIndexes.remove(tokenAddress, round, actionId, memberId);
        self.memberIdsByGroupId[tokenAddress][actionId][groupId].remove(round, memberId);
        lastMember = self.memberIdsByGroupId[tokenAddress][actionId][groupId].count() == 0;
        if (lastMember) {
            self.groupIdsByActionId[tokenAddress][actionId].remove(round, groupId);
            self.actionIdsByGroupId[tokenAddress][groupId].remove(round, actionId);
        }

        uint256 membershipCount = --self.membershipCountByGroupIdByMemberId[groupId][memberId];
        if (membershipCount == 0) {
            self.currentMemberIdsByGroupId[groupId].remove(memberId);
            self.currentGroupIdsByMemberId[memberId].remove(groupId);
            if (self.currentMemberIdsByGroupId[groupId].count() == 0) {
                self.currentGroupIds.remove(groupId);
            }
            if (self.currentGroupIdsByMemberId[memberId].count() == 0) {
                self.currentMemberIds.remove(memberId);
            }
        }
        uint256 tokenCount = --self.membershipCountByTokenAddress[groupId][memberId][tokenAddress];
        if (tokenCount == 0) {
            self.currentTokenAddressesByGroupIdByMemberId[groupId][memberId].remove(tokenAddress);
        }
    }

    function registerAction(
        ActionState storage self,
        address participationTokenAddress,
        uint256 minimumJoinAmount,
        uint256 createdPhase,
        string[] memory verificationKeys,
        string[] memory verificationDescriptions,
        uint8 callbackFlags
    ) external {
        _checkVerificationSchema(verificationKeys, verificationDescriptions);
        self.joinTokenAddress = participationTokenAddress;
        self.minJoinAmount = minimumJoinAmount;
        self.createdPhase = createdPhase;
        self.executor = msg.sender;
        self.callbackFlags = callbackFlags;
        self.verificationKeys = verificationKeys;
        self.verificationDescriptions = verificationDescriptions;
    }

    function verificationSchema(ActionState storage self)
        external
        view
        returns (string[] memory keys, string[] memory descriptions)
    {
        return (self.verificationKeys, self.verificationDescriptions);
    }

    function verificationInfosByRound(ActionState storage self, uint256 round, uint256 memberId)
        external
        view
        returns (string[] memory keys, string[] memory values)
    {
        keys = self.verificationKeys;
        values = self.verificationValuesHistoryByMemberId[memberId].values(round);
        if (values.length == 0) values = new string[](keys.length);
    }

    function recordVerificationInfo(
        ActionState storage self,
        uint256 round,
        uint256 memberId,
        string[] calldata verificationValues
    ) external {
        _checkVerificationValues(self, verificationValues);
        if (verificationValues.length != 0) {
            self.verificationValuesHistoryByMemberId[memberId].record(round, verificationValues);
        }
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _checkVerificationValues(ActionState storage self, string[] calldata verificationValues)
        private
        view
    {
        if (verificationValues.length > MAX_VERIFICATION_ENTRIES) {
            revert IGroupJoinErrors.TooManyVerificationValues(verificationValues.length, MAX_VERIFICATION_ENTRIES);
        }
        if (verificationValues.length != self.verificationKeys.length) {
            revert IGroupJoinErrors.VerificationInfoLengthMismatch(
                self.verificationKeys.length, verificationValues.length
            );
        }
        for (uint256 i = 0; i < verificationValues.length; ++i) {
            uint256 length = bytes(verificationValues[i]).length;
            if (length == 0) revert IGroupJoinErrors.VerificationValueEmpty(i);
            if (length > MAX_VERIFICATION_TEXT_BYTES) {
                revert IGroupJoinErrors.VerificationValueTooLong(i, length, MAX_VERIFICATION_TEXT_BYTES);
            }
        }
    }

    function _checkVerificationSchema(
        string[] memory keys,
        string[] memory descriptions
    ) private pure {
        if (keys.length != descriptions.length) {
            revert IGroupJoinErrors.VerificationInfoLengthMismatch(keys.length, descriptions.length);
        }
        if (keys.length > MAX_VERIFICATION_ENTRIES) {
            revert IGroupJoinErrors.TooManyVerificationEntries(
                keys.length, MAX_VERIFICATION_ENTRIES
            );
        }
        for (uint256 i = 0; i < keys.length; i++) {
            uint256 keyLength = bytes(keys[i]).length;
            if (keyLength == 0) {
                // forge-lint: disable-next-item(require-revert-in-loop)
                revert IGroupJoinErrors.VerificationKeyEmpty(i);
            }
            if (keyLength > MAX_VERIFICATION_TEXT_BYTES) {
                // forge-lint: disable-next-item(require-revert-in-loop)
                revert IGroupJoinErrors.VerificationKeyTooLong(
                    i, keyLength, MAX_VERIFICATION_TEXT_BYTES
                );
            }
            uint256 descriptionLength = bytes(descriptions[i]).length;
            if (descriptionLength > MAX_VERIFICATION_TEXT_BYTES) {
                // forge-lint: disable-next-item(require-revert-in-loop)
                revert IGroupJoinErrors.VerificationDescriptionTooLong(
                    i, descriptionLength, MAX_VERIFICATION_TEXT_BYTES
                );
            }
            for (uint256 j = 0; j < i; j++) {
                if (keccak256(bytes(keys[i])) == keccak256(bytes(keys[j]))) {
                    // forge-lint: disable-next-item(require-revert-in-loop)
                    revert IGroupJoinErrors.DuplicateVerificationKey(i, j);
                }
            }
        }
    }
}
