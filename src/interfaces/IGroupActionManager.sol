// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

interface IGroupActionManagerErrors {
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

interface IGroupActionManager is IGroupActionManagerErrors {
    function maxJoinAmount(
        address tokenAddress,
        uint256 actionId
    ) external view returns (uint256);
}
