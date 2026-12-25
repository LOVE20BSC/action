// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupJoinStorage} from "./GroupJoinStorage.sol";
import {MIN_NOTIFICATION_GAS, NOTIFICATION_GAS_RESERVE} from "./GroupCallbackGas.sol";
import {IGroupJoinErrors, IGroupJoinEvents} from "./interfaces/IGroupJoin.sol";
import {
    GroupJoinContext,
    IGroupJoinCallback,
    IGroupWithdrawCallback,
    IGroupExitCallback,
    IVerificationInfoCallback,
    IProviderQuotaCallback
} from "./interfaces/IGroupJoinExecutor.sol";

// An executor selects callbacks per action when it registers with GroupJoin.
library GroupJoinCallbacks {
    uint8 internal constant JOIN = 1 << 0;
    uint8 internal constant WITHDRAW = 1 << 1;
    uint8 internal constant EXIT = 1 << 2;
    uint8 internal constant VERIFICATION_INFO_UPDATE = 1 << 3;
    uint8 internal constant PROVIDER_QUOTA = 1 << 4;
    // The narrower subscriptions reuse the same callbacks, at most once per operation.
    uint8 internal constant FIRST_MEMBER_JOIN = 1 << 5;
    uint8 internal constant LAST_MEMBER_EXIT = 1 << 6;
    uint8 internal constant ALL =
        JOIN | WITHDRAW | EXIT | VERIFICATION_INFO_UPDATE | PROVIDER_QUOTA | FIRST_MEMBER_JOIN | LAST_MEMBER_EXIT;

    struct Notification {
        address executor;
        GroupJoinContext context;
        bytes payload;
    }

    function dispatchJoin(
        GroupJoinStorage.ActionState storage self,
        GroupJoinContext memory context,
        bool firstMember,
        string[] calldata verificationValues
    ) internal {
        uint8 flags = self.callbackFlags;
        if (flags & JOIN != 0 || (firstMember && flags & FIRST_MEMBER_JOIN != 0)) {
            IGroupJoinCallback(self.executor).onGroupActionJoined(context, firstMember, verificationValues);
        }
    }

    function dispatchVerificationInfoUpdate(
        GroupJoinStorage.ActionState storage self,
        GroupJoinContext memory context,
        string[] calldata verificationValues
    ) internal {
        if (self.callbackFlags & VERIFICATION_INFO_UPDATE != 0) {
            IVerificationInfoCallback(self.executor).onVerificationInfoUpdated(context, verificationValues);
        }
    }

    function dispatchWithdrawal(
        GroupJoinStorage.ActionState storage self,
        GroupJoinContext memory context,
        bool fullWithdrawal,
        bool lastMember
    ) internal {
        if (self.callbackFlags & WITHDRAW == 0) return;
        if (fullWithdrawal) {
            bool exitFollows = context.providerAmountBefore == 0 && shouldNotifyExit(self, lastMember);
            bytes memory payload = abi.encodeCall(IGroupWithdrawCallback.onGroupActionWithdrawn, (context));
            _notify(Notification(self.executor, context, payload), exitFollows ? 2 : 1);
        } else {
            IGroupWithdrawCallback(self.executor).onGroupActionWithdrawn(context);
        }
    }

    function shouldNotifyExit(GroupJoinStorage.ActionState storage self, bool lastMember) internal view returns (bool) {
        uint8 flags = self.callbackFlags;
        return flags & EXIT != 0 || (lastMember && flags & LAST_MEMBER_EXIT != 0);
    }

    function exitNotification(
        GroupJoinStorage.ActionState storage self,
        GroupJoinContext memory context,
        bool lastMember
    ) internal view returns (Notification memory) {
        return Notification(
            self.executor, context, abi.encodeCall(IGroupExitCallback.onGroupActionExited, (context, lastMember))
        );
    }

    function quotaNotification(
        GroupJoinStorage.ActionState storage self,
        GroupJoinContext memory context,
        uint256 quotaAmountBefore,
        uint256 quotaAmountAfter
    ) internal view returns (Notification memory) {
        return Notification(
            self.executor,
            context,
            abi.encodeCall(IProviderQuotaCallback.onProviderQuotaChanged, (context, quotaAmountBefore, quotaAmountAfter))
        );
    }

    // Batch preparation leaves only subscribed calls, with a bounded amount of work between them.
    function notifyBatch(Notification[] memory notifications, uint256 count) internal {
        for (uint256 i = 0; i < count; ++i) {
            _notify(notifications[i], count - i);
        }
    }

    function notifyExit(
        GroupJoinStorage.ActionState storage self,
        GroupJoinContext memory context,
        bool lastMember
    ) internal {
        if (shouldNotifyExit(self, lastMember)) _notify(exitNotification(self, context, lastMember), 1);
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    function _notify(Notification memory item, uint256 remainingNotifications) private {
        address executor = item.executor;
        bytes memory payload = item.payload;
        bool success;
        uint256 errorLength;
        bytes32 errorPrefix;
        // Reuse any unspent gas from earlier calls while reserving each notification's cleanup.
        uint256 requiredGas = (MIN_NOTIFICATION_GAS + NOTIFICATION_GAS_RESERVE) * remainingNotifications;
        uint256 availableGas = gasleft();
        if (availableGas < requiredGas) revert IGroupJoinErrors.InsufficientCallbackGas(requiredGas, availableGas);
        uint256 callbackGas = availableGas / remainingNotifications - NOTIFICATION_GAS_RESERVE;
        assembly ("memory-safe") {
            // CALL overwrites only the bytes returned. Zero the word to pad short errors on the right.
            mstore(0, 0)
            success := call(callbackGas, executor, 0, add(payload, 0x20), mload(payload), 0, 0x20)
            errorLength := returndatasize()
            errorPrefix := mload(0)
        }
        if (!success) {
            GroupJoinContext memory context = item.context;
            // abi.encodeCall puts the callback selector in the first four bytes.
            // forge-lint: disable-next-line(unsafe-typecast)
            bytes4 selector = bytes4(payload);
            emit IGroupJoinEvents.GroupJoinCallbackFailed({
                tokenAddress: context.tokenAddress,
                actionId: context.actionId,
                memberId: context.memberId,
                round: context.round,
                callbackSelector: selector,
                errorLength: errorLength,
                errorPrefix: errorPrefix
            });
        }
    }
}
