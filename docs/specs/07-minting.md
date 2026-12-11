# 行动铸造、事件与错误

## 铸造链路

```text
Proposal Executor -> Mint -> Executor -> member or role
```

Proposal Executor 是 Mint 的授权调用者。Executor 在成员或角色领取交易中检查目标轮、参与或验证结果、奖励分母、成员权重和结算状态，并调用 `Mint.mintProposalReward(tokenAddress, round, actionId, executorAddress)`。Mint 直接铸造给 Executor，Executor 按业务规则分配给成员或角色。具体检查与铸造的调用顺序由各 Executor 实现。领取交易中的任一步失败时，同笔 Core 铸造、本地账本、销毁、转账和事件全部回滚。

内置 Action 使用 `ProposalReward.settlement` 和 `ProposalReward.mintIfNeeded`：

- `settlement` 读取 Mint 的 `proposalRewardSettlement`。`Minted` 返回已铸金额和 `true`，`Unsettled` 返回理论金额和 `false`，`Burned` 映射为金额 `0`、状态 `false`。
- `mintIfNeeded` 只在金额非零且尚未铸造时调用 Mint。无效领取回滚整笔交易，提案奖励的铸造和结算状态也随之恢复。

行动级铸造金额与去重状态只由 Mint 保存。重复铸造回滚 `ProposalRewardAlreadyMinted(tokenAddress, round, proposalId)`。成员结算去重由各 Executor 自己的成员或角色状态位完成。

`mintMemberRewards(tokenAddress, rounds[], actionIds[], memberId)` 是三个内置 Executor 共用的成员批量入口。`rounds` 与 `actionIds` 必须等长、按下标配对。鉴权先于形状检查，形状检查先于数量检查。长度不等时回滚 `BatchLengthMismatch(actionIdsLength, roundsLength)`，超过 4 项时回滚 `TooManyMemberRewardActions(actual, 4)`。循环中的任一成员结算失败会让整笔交易回滚，成功时按输入顺序返回等长 `mintAmounts`。相关用例见 [成员奖励批量测试](../../test/MemberRewardBatchLimit.t.sol)。

## 懒铸造时点

| Executor | 何时铸造整笔提案奖励 |
| --- | --- |
| LP | 首次有效成员领取时 |
| GroupAction | 验证完成时只记录本轮 `generatedActionReward`；首次有效成员领取时才铸造 |
| GroupService | 首次成功角色领取交易中铸造，并完成相应角色分配或销毁 |

提案未达标时，Core 可按 `burnProposalReward` 释放其预留。达到门槛但 Executor 没有有效领取路径时，奖励保持未铸造，不会转给其他成员。

## 事件

| 层 | 事件 | 含义 |
| --- | --- | --- |
| Core | `ProposalRewardMinted` | 一笔提案奖励已按授权铸造给 Executor 指定的接收地址 |
| Action | `MemberRewardMinted` | Executor 已完成某成员或角色的业务结算 |
| LP | `LpJoined` / `LpWithdrawn` / `LpExited` | LP 参与和退出事实 |
| GroupAction | `GroupActionJoined` / `GroupActionWithdrawn` / `GroupActionExited` | 链群参与与退出事实 |
| GroupAction | `ProviderQuotaAdded` / `ProviderQuotaRemoved` / `ProviderQuotaRestored` | Provider 额度变化 |
| GroupService | `PartnerPaid` / `ProviderPaid` / `ServiceRewardsDistributed` | 服务角色分账事实 |

推举事实由 Core 的 `ProposalSubmitted` 记录，提案奖励铸造事实由 Mint 的 `ProposalRewardMinted` 记录。

## 关键错误

| 错误 | 条件 |
| --- | --- |
| `NotSubmit(caller)` / `NotVote(caller)` | 回调调用者不是对应 Core 合约 |
| `AlreadyCreated(tokenAddress, actionId)` | 三个 Executor 在 Submit 鉴权后、创建数据校验前，对同一 token/action 的重复创建回调 |
| `ActionNotCreated(tokenAddress, actionId)` | 该 Executor 没有创建此行动 |
| `JoinNotOpen(tokenAddress, actionId, currentRound, createdRound)` | LP 或 GroupAction 在当前轮尚未允许加入 |
| `NotMemberOwner(memberId)` | 调用者不是成员 NFT 当前持有人 |
| `RewardAlreadyMinted(tokenAddress, actionId, memberId, round)` | 成员或角色重复结算 |
| `MemberRewardPoolEmpty(tokenAddress, round)` | 轮级参与、验证、分母或提案预算为空 |
| `ZeroEffectiveJoinAmount(...)` | LP 成员有效参与额为零 |
| `ZeroFinalScore(...)` | GroupAction 已验证轮中成员最终得分为零 |
| `ZeroRewardWeight(...)` | GroupService 成员没有角色权重 |
| `MemberRewardRoundedToZero(...)` | 有非零理论份额，但向下取整后金额为零 |
| `BatchLengthMismatch(...)` / `TooManyMemberRewardActions(...)` | 批量成员结算参数非法 |
| `RoundNotStarted(...)` / `RoundBeforeActionCreated(...)` / `RoundAfterMintWindow(...)` | 结算轮次不在允许区间 |

每个 Executor 在自己的接口中声明业务错误。完整 ABI 以 action 仓库的 `src/interfaces/` 为准。

## 销毁面

LP 与 GroupService 在治理上限生效时可销毁理论份额与可分配份额之间的差额。成员汇总结算以 `MemberRewardMinted.burnAmount` 记录该次实际销毁量。LP 的 `rewardDetail` 返回实付量、销毁量和结算状态。GroupService 在群主角色结算时执行封顶销毁，并发出 `ServiceOwnerRewardBurned`。GroupAction 的 `MemberRewardMinted.burnAmount` 恒为 `0`，失职验证者押金的扣罚销毁由独立的质押结算流程处理。

三个内置 Executor 的 `memberReward` 都返回 `(pendingAmount, mintedAmount, MemberRewardStatus)`。两个金额表示待到账和已到账的成员奖励。`MemberRewardStatus` 的 ABI 枚举值依次为 `Unavailable = 0`、`Pending = 1`、`Settled = 2`。纯销毁结算可使两项金额均为零，由 `Pending` 与 `Settled` 区分领取进度。接口见 [`IMemberRewardExecutor.sol`](../../src/interfaces/IMemberRewardExecutor.sol)。
