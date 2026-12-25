# GroupManager · 链群管理

链群主的成员身份 NFT 编号即 `groupId`。同一链群可在多个社区和行动中分别激活，由 [GroupManager](../../src/GroupManager.sol) 托管质押。激活、停用、事件、回调和历史记录均用协议阶段编号。

## 激活

链群主身份的当前持有人可激活、停用链群，或在激活期间修改说明。同一行动中，已激活的链群不能重复激活。

1. 通过 Mint 确定 Submit、身份合约和阶段时钟。从 Submit 读取提案指定的回调模式执行器，核对合约代码、行动创建状态和质押要求。
2. 按要求收取社区代币，到账量须等于质押量。零质押跳过转账。
3. 记录执行器、质押量、阶段和说明，更新索引及历史，发出 `GroupActivated`。说明可空，最多 1,024 字节。
4. 回调执行器，失败则整笔回滚。

## 停用与退款

最早可在激活后的下一阶段停用，过早调用回滚 `DeactivationLockedInActivatedPhase`。停用时记录阶段、移除激活状态、扣减锁定额，将质押退给身份当前持有人，再通知原执行器。重新激活须重新核验条件，更新激活阶段并清零停用阶段。

退款前余额须覆盖本次退款和该代币的其他锁定额，实际扣款和到账量均须等于应退额。余额不足、转账失败或金额不符时，整笔回滚。

通知前剩余 gas 低于 850,000 时，整笔回滚 `InsufficientCallbackGas`。预留 50,000 gas 收尾，其余供执行器使用。通知失败时停用和退款仍生效，`GroupDeactivationCallbackFailed` 最多记录错误数据的前 256 字节。

## 当前状态、阶段历史与边界

可从行动查激活链群，也可从链群查社区和行动。零质押也计入索引。最后一个链群停用后，行动移出活跃列表。

`groupDescription` 返回当前说明。按阶段可查三项历史记录。

- `groupDescriptionByPhase` 查指定行动下的链群说明。
- `totalActivationStakeByPhase` 查社区总锁定额。
- `activationStakeByPhaseByGroupId` 查链群在该社区跨行动的锁定额。

同阶段多次变更取最后一次，无变更则沿用前值。已结束阶段的记录固定。首次写入前（含阶段 0）返回零或空字符串。即使没有记录，查询未来阶段也会回滚 `PhaseNotStarted`。

内置行动查询加入轮 `r` 的质押时，读取第 `r + 1` 阶段。加入轮 0 表示尚未开放加入，第 1 阶段可能已有质押。其他执行器按各自规则换算。

[管理接口](../../src/interfaces/IGroupManager.sol) · [执行器回调](../../src/interfaces/IGroupManagerExecutor.sol) · [链群成员关系](04-group-member-relation.md) · [规格目录](README.md)
