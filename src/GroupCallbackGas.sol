// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

// Keep notification-only callbacks in the RPC estimate while allowing larger transactions.
uint256 constant MIN_NOTIFICATION_GAS = 800_000;
uint256 constant NOTIFICATION_GAS_RESERVE = 50_000;
