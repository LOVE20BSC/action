// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {GroupJoinStorage} from "./GroupJoinStorage.sol";
import {IGroupJoinEvents} from "./interfaces/IGroupJoin.sol";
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
    uint8 internal constant ALL = JOIN | WITHDRAW | EXIT | VERIFICATION_INFO_UPDATE | PROVIDER_QUOTA;

    uint256 private constant NOTIFICATION_GAS = 150_000;

    function dispatchJoin(
        GroupJoinStorage.ActionState storage self,
        GroupJoinContext memory context,
        string[] calldata verificationValues
    ) internal {
        if (self.callbackFlags & JOIN != 0) {
            IGroupJoinCallback(self.executor).onGroupActionJoined(context, verificationValues);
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
        bool fullWithdrawal
    ) internal {
        if (self.callbackFlags & WITHDRAW == 0) return;
        if (fullWithdrawal) {
            _notify(self.executor, context, abi.encodeCall(IGroupWithdrawCallback.onGroupActionWithdrawn, (context)));
        } else {
            IGroupWithdrawCallback(self.executor).onGroupActionWithdrawn(context);
        }
    }

    function notifyExit(GroupJoinStorage.ActionState storage self, GroupJoinContext memory context) internal {
        if (self.callbackFlags & EXIT != 0) {
            _notify(self.executor, context, abi.encodeCall(IGroupExitCallback.onGroupActionExited, (context)));
        }
    }

    function notifyProviderQuotaChange(
        GroupJoinStorage.ActionState storage self,
        GroupJoinContext memory context,
        uint256 quotaAmountBefore,
        uint256 quotaAmountAfter
    ) internal {
        if (self.callbackFlags & PROVIDER_QUOTA != 0) {
            _notify(
                self.executor,
                context,
                abi.encodeCall(
                    IProviderQuotaCallback.onProviderQuotaChanged, (context, quotaAmountBefore, quotaAmountAfter)
                )
            );
        }
    }

    // Refunds must remain possible even if the registered executor stops responding.
    function _notify(address executor, GroupJoinContext memory context, bytes memory payload) private {
        bool success;
        uint256 errorLength;
        bytes32 errorPrefix;
        assembly ("memory-safe") {
            // CALL overwrites only the bytes returned. Zero the word to pad short errors on the right.
            mstore(0, 0)
            success := call(NOTIFICATION_GAS, executor, 0, add(payload, 0x20), mload(payload), 0, 0x20)
            errorLength := returndatasize()
            errorPrefix := mload(0)
        }
        if (!success) {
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
