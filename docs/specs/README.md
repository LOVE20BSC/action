# Action 规格

Action 实现 LP、GroupAction 和 GroupService 三类社群行动 Proposal。当前规格以本仓 `56a8e09` 的 Solidity 实现与锁定的 Core 依赖为核对基准。按下表从组件、接口和轮次开始阅读。

| 文档 | 职责 |
| --- | --- |
| [00-components.md](00-components.md) | Executor、依赖和职责边界 |
| [00-executor-interface.md](00-executor-interface.md) | Proposal Executor 回调授权与内置 Executor 公共面 |
| [02-phase-model.md](02-phase-model.md) | 阶段、Round 和服务验证复用 |
| [03-participation.md](03-participation.md) | 参与资产来源、Provider 额度与撤回 |
| [04-lp-executor.md](04-lp-executor.md) | LP 时间权重和激励上限 |
| [05-group-action-executor.md](05-group-action-executor.md) | GroupAction 索引、历史、验证者申请和验证 |
| [06-service-executor.md](06-service-executor.md) | 服务聚合与二次分配 |
| [07-minting.md](07-minting.md) | 铸造链路、事件和错误 |
| [08-testing.md](08-testing.md) | 验收 |

Core 使用 `proposalId`，Executor 使用 `actionId` 业务别名，二者数值相同。Proposal 直接绑定 Executor。LP 与 GroupAction 各自持有参与状态，GroupManager 与 GroupMemberRelation 分别持有共享激活账本和永久关系。

[跨仓领域上下文](https://github.com/LOVE20BSC/matt-gov/blob/main/CONTEXT.md) · [历史迁移差异](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/specs/CHANGES-action.md)

完整 ABI 以本仓 [`src/interfaces/`](../../src/interfaces) 为准。当前行为、测试与部署分别从本目录、[`test/`](../../test) 和[部署手册](../../script/deploy/README.md)进入。
