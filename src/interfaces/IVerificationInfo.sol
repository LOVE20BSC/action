// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

interface IVerificationInfo {
    function verificationSchema(
        address tokenAddress,
        uint256 actionId
    )
        external
        view
        returns (string[] memory keys, string[] memory descriptions);

    function verificationInfosByRound(
        address tokenAddress,
        uint256 round,
        uint256 actionId,
        uint256 memberId
    ) external view returns (string[] memory keys, string[] memory values);
}
