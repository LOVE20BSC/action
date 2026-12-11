# Action 组件与依赖

## 组件

| 组件 | 职责与状态归属 |
| --- | --- |
| `LpExecutor` | Proposal 回调、LP 托管参与、时间扣减、参与索引和成员奖励 |
| `GroupManager` | 链群激活与停用、激活质押托管、当前激活索引和按加入轮保存的质押历史 |
| `GroupMemberRelation` | 以 `groupId + memberId` 保存永久首次上游关系、关系建立轮和反向分页索引 |
| `GroupActionExecutor` | Proposal 回调、行动配置、链群业务配置、成员参与、Provider 额度、验证者选举与质押、评分和奖励 |
| `GroupServiceExecutor` | Proposal 回调、来源社区锁定质押视图、来源 GroupAction 成果聚合及服务角色分账 |

`GroupManager` 与 `GroupMemberRelation` 是独立部署合约。GroupAction 的业务库通过 delegatecall 读写该 Executor 的 `GroupActionStorage.Layout`。GroupManager 的激活账本与 GroupMemberRelation 的永久关系分别保存在各自合约中。GroupService 的本地配置与结算账本保存在 `GroupServiceStorage.Layout`。

`GroupActionStorage` 定义共享数据结构、常量，以及参与量、得分和链群激励切片的内部读辅助。`GroupServiceStorage` 定义本地布局、常量和按服务创建轮解析来源代币的内部辅助。两个 Storage 库的内部函数由编译器内联。

## Core 依赖

| 依赖 | 用途 |
| --- | --- |
| MemberNFT | 身份与当前控制者 |
| Stake | 治理权、MemberNFT、Phase、Pair Factory 与 Launch 地址查询 |
| Submit | Proposal 创建、推举及回调，GroupManager 读取 Proposal 绑定的 Executor |
| Vote | 轮次投票与回调 |
| Mint | Proposal 激励铸造 |
| Phase | 当前阶段和业务轮次映射 |
| Launch | GroupService 检查来源代币与服务代币的直接父子关系 |

Core 在提案创建时保存 Executor 地址与模式。`Callback` 模式下，Core 直接调用该 Executor 的创建、推举和投票回调。`NoCallback` 模式下，该地址承担提案奖励铸造授权。验证者申请、链群配置、LP、托管和服务分配由对应业务合约处理。主体与术语见 [组织上下文](https://github.com/LOVE20BSC/matt-gov/blob/main/CONTEXT.md)。

LP 与 GroupAction 分别维护参与写入、退出规则和业务索引。三个内置 Executor 实现 `IActionParticipationView` 的三项只读查询。GroupService 的金额视图按来源社区和加入轮汇总共享 GroupManager 的激活质押和绑定 GroupAction Executor 的验证者质押。`ExecutorBase` 从 Mint 读取 Submit 和 Vote，从 Vote 读取 Stake，再从 Stake 读取 MemberNFT 和 Phase。第三方接入边界以 Core 的 `IProposalExecutor` 为准。

## 构造函数与固定绑定

| 合约 | 完整构造签名 | 依赖来源 |
| --- | --- | --- |
| `LpExecutor` | `LpExecutor(address mintAddress)` | 从 Mint 派生 Submit、Vote、Stake、MemberNFT、Phase，再从 Stake 派生 Pair Factory |
| `GroupManager` | `GroupManager(address mintAddress)` | 从 Mint 读取 Submit、MemberNFT 与 Phase |
| `GroupMemberRelation` | `GroupMemberRelation(address groupManagerAddress)` | 从 GroupManager 读取 MemberNFT 与 Phase |
| `GroupActionExecutor` | `GroupActionExecutor(address mintAddress, address groupManagerAddress, address groupMemberRelationAddress)` | 通过 ExecutorBase 派生 Core 依赖，并固定 Manager 与 Relation 地址 |
| `GroupServiceExecutor` | `GroupServiceExecutor(address groupActionExecutorAddress)` | 从 GroupAction 读取 Mint 与 GroupManager 地址，通过 ExecutorBase 派生 Core 依赖，再从 Stake 派生 Launch |

部署顺序与地址复核见 [部署手册](../../script/deploy/README.md)。Manager 的 Core 绑定、Relation 的 Manager 绑定、两个 Executor 的共享 Manager 绑定应一致。ABI 见 [`src/interfaces/`](../../src/interfaces)。
