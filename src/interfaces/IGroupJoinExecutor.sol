// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

// Callbacks see the updated GroupJoin ledger and completed token transfers. The context
// preserves the prior amounts. On join, providerId identifies the deposit (zero for
// self-funding). Other callbacks carry the provider immediately before the change.
struct GroupJoinContext {
    address tokenAddress;
    uint256 actionId;
    uint256 round;
    uint256 groupId;
    uint256 memberId;
    uint256 providerId;
    uint256 ownAmountBefore;
    uint256 providerAmountBefore;
}

interface IGroupJoinExecutorErrors {
    error NotGroupJoin(address caller);
}

interface IGroupJoinExecutor is IGroupJoinExecutorErrors {
    function GROUP_JOIN_ADDRESS() external view returns (address groupJoinAddress);
}

interface IGroupJoinCallback {
    // Reverting rejects the join or append. An append carries an empty array.
    function onGroupActionJoined(GroupJoinContext calldata context, string[] calldata verificationValues) external;
}

interface IGroupWithdrawCallback {
    // Reverting rejects a partial withdrawal. A full withdrawal is notification-only.
    function onGroupActionWithdrawn(GroupJoinContext calldata context) external;
}

interface IGroupExitCallback {
    // Notification-only, after membership ends and any used quota has been released.
    function onGroupActionExited(GroupJoinContext calldata context) external;
}

interface IVerificationInfoCallback {
    // Reverting rolls back the replacement values.
    function onVerificationInfoUpdated(
        GroupJoinContext calldata context,
        string[] calldata verificationValues
    ) external;
}

interface IProviderQuotaCallback {
    // Only a provider changing the total of an already bound grant triggers this notification.
    // Notifications follow the batch transfer in input order. For repeated members the
    // arguments describe each item, while the ledger already shows the batch result.
    // Joining and exiting only change the used amount and have their own callbacks.
    function onProviderQuotaChanged(
        GroupJoinContext calldata context,
        uint256 quotaAmountBefore,
        uint256 quotaAmountAfter
    ) external;
}
