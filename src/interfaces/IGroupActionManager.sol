// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

struct GroupConfig {
    string description;
    uint256 maxCapacity;
    uint256 minJoinAmount;
    uint256 maxJoinAmount;
    uint256 maxAccounts;
}

interface IGroupActionManagerEvents {
    event GroupActivated(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 round,
        uint256 indexed groupId,
        uint256 stakeAmount,
        uint256 maxCapacity,
        uint256 minJoinAmount,
        uint256 maxJoinAmount,
        uint256 maxAccounts,
        string description
    );
    event GroupConfigChanged(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 round,
        uint256 indexed groupId,
        uint256 maxCapacity,
        uint256 minJoinAmount,
        uint256 maxJoinAmount,
        uint256 maxAccounts,
        string description,
        uint256 prevMaxCapacity,
        uint256 prevMinJoinAmount,
        uint256 prevMaxJoinAmount,
        uint256 prevMaxAccounts,
        string prevDescription
    );
}

interface IGroupActionManagerErrors {
    error ZeroMinJoinAmount();
    error InvalidMaxJoinAmount(
        uint256 minAmount,
        uint256 maxAmount
    );
    error InsufficientActivationMinGovRatio(
        uint256 groupId,
        uint256 required,
        uint256 actual
    );
    error ZeroTotalGovPower(address tokenAddress);
    error TooManyVerificationEntries(
        uint256 count,
        uint256 maxCount
    );
    error VerificationKeyEmpty(uint256 index);
    error DuplicateVerificationKey(
        uint256 index,
        uint256 previousIndex
    );
    error VerificationKeyTooLong(
        uint256 index,
        uint256 length,
        uint256 maxLength
    );
    error VerificationDescriptionTooLong(
        uint256 index,
        uint256 length,
        uint256 maxLength
    );
}

interface IGroupActionManager is IGroupActionManagerEvents, IGroupActionManagerErrors {
    function setGroupConfig(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        GroupConfig calldata config
    ) external;

    function groupConfig(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId
    )
        external
        view
        returns (GroupConfig memory config);

    function descriptionByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 groupId
    ) external view returns (string memory);

    function maxJoinAmount(
        address tokenAddress,
        uint256 actionId
    ) external view returns (uint256);
}
