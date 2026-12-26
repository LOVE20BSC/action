# Action 开发规格

[行动模型](00-action-model.md)说明一项提案怎样关联到行动、贡献与激励。各篇描述本仓当前实现，适合独立开发和复核。开发其他执行器时可按需选用[已有能力](../developing-an-action.md)。

## 从合约查规则

| 实现 | 行为规格 | 主要接口 |
| --- | --- | --- |
| [ExecutorBase](../../src/ExecutorBase.sol) | [回调、身份、轮次与铸造](01-executor-base.md) | [行动](../../src/interfaces/IActionExecutor.sol) · [成员铸造](../../src/interfaces/IMemberRewardExecutor.sol) |
| [LpExecutor](../../src/LpExecutor.sol) | [LP 行动](02-lp-executor.md) | [流动性凭证参与](../../src/interfaces/ILpExecutor.sol) |
| [GroupManager](../../src/GroupManager.sol) | [链群管理](03-group-manager.md) | [管理](../../src/interfaces/IGroupManager.sol) · [回调](../../src/interfaces/IGroupManagerExecutor.sol) |
| [GroupMemberRelation](../../src/GroupMemberRelation.sol) | [链群成员关系](04-group-member-relation.md) | [成员关系](../../src/interfaces/IGroupMemberRelation.sol) |
| [GroupJoin](../../src/GroupJoin.sol) | [链群参与](07-group-join.md) · [名单查询](07-group-join.md#参与名单查询) | [加入与资助](../../src/interfaces/IGroupJoin.sol) · [回调](../../src/interfaces/IGroupJoinExecutor.sol) |
| [GroupActionExecutor](../../src/GroupActionExecutor.sol) | [链群行动](05-group-action-executor.md) | [行动与贡献](../../src/interfaces/IGroupActionExecutor.sol) · [验证](../../src/interfaces/IGroupActionVerify.sol) |
| [GroupServiceExecutor](../../src/GroupServiceExecutor.sol) | [链群服务](06-group-service-executor.md) | [服务](../../src/interfaces/IGroupServiceExecutor.sol) · [合伙分账](../../src/interfaces/IGroupPartners.sol) |

## 按问题阅读

- **何时可以铸造，谁有权操作？** 先看[共同规则](01-executor-base.md)，再看对应执行器的计算方式。
- **中途加入或撤回会改变哪一轮的激励？** [LP 行动](02-lp-executor.md)按存入时间扣减，[链群行动](05-group-action-executor.md)使用加入阶段结束时的参与量。
- **提供代币后，谁能取回资产，谁获得贡献？** 见[资助额度与退出](07-group-join.md#资助额度与退出)和[分层贡献](05-group-action-executor.md#分层贡献)。
- **如何复算四类服务角色的激励？** 先根据[链群行动](05-group-action-executor.md)确定计入贡献，再代入[链群服务](06-group-service-executor.md)的预算和分账公式。

[仓库首页](../../README.md) · [开发新行动](../developing-an-action.md) · [Core 开发规格](https://love20bsc.github.io/core/specs/)
