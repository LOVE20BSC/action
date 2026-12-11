# LOVE20BSC Action

Action 维护 LP、GroupAction 和 GroupService 三类 Proposal Executor，以及共享的 `GroupManager` 和 `GroupMemberRelation`，依赖 `core`。Proposal 直接绑定 Executor，各业务合约按其职责处理链上状态。

Core 的 Proposal 回调与提案字段以当前 [IProposalExecutor](https://github.com/LOVE20BSC/core/blob/main/src/interfaces/IProposalExecutor.sol) 和 [ISubmit](https://github.com/LOVE20BSC/core/blob/main/src/interfaces/ISubmit.sol) 为准。Action 的预期行为见[本仓 Action 规格](docs/specs/README.md)，本仓自有 ABI 见 `src/interfaces/`。

面向普通读者的说明见 [Action 白皮书](docs/DESIGN_WHITEPAPER.md)，涵盖行动运作、链群行动、链群服务和 LP 行动。

## 文档入口

| 目标 | 权威入口 |
| --- | --- |
| 面向社区的协议规则与术语 | [LOVE20 协议文档](https://github.com/LOVE20BSC/docs/blob/main/index.md) · [正式术语表](https://github.com/LOVE20BSC/docs/blob/main/GLOSSARY.md) |
| Action 参与者阅读路径 | [Action 白皮书](docs/DESIGN_WHITEPAPER.md)，从行动流程进入链群行动、链群服务或 LP 行动 |
| Action 合约的预期行为与验收 | [Action 开发规格](docs/specs/README.md) · [跨仓验收标准](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/acceptance.md) |
| Core Proposal 字段与回调 ABI | [ISubmit.sol](https://github.com/LOVE20BSC/core/blob/main/src/interfaces/ISubmit.sol) · [IProposalExecutor.sol](https://github.com/LOVE20BSC/core/blob/main/src/interfaces/IProposalExecutor.sol) |
| 合约工程、接口、事件与错误规范 | [合约开发规范](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/dev-standards.md) · [事件规范](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/event-standards.md) · [错误规范](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/error-standards.md) |
| 本仓实现、接口、测试与部署 | `src/`、`test/`、[`script/deploy/README.md`](script/deploy/README.md)；接口以本仓 `src/interfaces/` 为准 |


## 依赖

| 子模块 | 用途 |
| --- | --- |
| `lib/core` | Core 接口声明的唯一来源与测试夹具用的 Core 实现；本仓的 `libs` 与 OpenZeppelin 从该子模块的嵌套依赖解析 |
| `lib/forge-std` | 测试与脚本 |

Core 的接口以 `core` 代码库为准：生产代码通过 `@core/` 别名（指向 `lib/core/src/`）导入，例如 `@core/interfaces/...`；标准能力（如 ERC721 的 `ownerOf`）由 core 侧接口继承提供，因此本仓不另存 Core 接口副本。`lib/core` 须与 `core` 的 `main` 同步；本仓不直接声明 `libs` 与 OpenZeppelin，二者经 `lib/core` 的嵌套依赖解析，路径见 `remappings.txt`；升级 `lib/core` 时必须同步其嵌套子模块与 `core` 的 `foundry.lock`，并重跑本仓完整构建与测试。

`lib/core/docs/whitepaper-core.md` 等 Core 文档随 `lib/core` 的 Git 固定版本提供，是 `core` 仓库内容的依赖快照。Core 文档的权威维护位置是 [`core/docs/`](https://github.com/LOVE20BSC/core/tree/main/docs)；本仓更新 Core 内容时应升级 `lib/core` 指针。

依赖版本由子模块 gitlink 与 `foundry.lock` 在同一提交固定（lock 仅记录直接子模块，`libs`/OpenZeppelin 由 `lib/core` 的 commit 固定，`.gitmodules` 声明路径与 URL），跨仓解析路径固定在 `remappings.txt`；规则见 [合约开发规范](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/dev-standards.md) §3.2。

## 当前状态

- 仓库骨架与工具链已建立，编译基线为 Solidity `0.8.37`、Foundry `1.8.1`、`evm_version = "osaka"`，不使用 `via_ir`。
- Core 保存 Proposal 与 Executor 的绑定关系，负责创建、推举和投票回调，以及每轮提案奖励的铸造账本。各内置 Executor 在首次有效结算时铸造整笔提案激励，随后按各自规则分配。
- `GroupManager` 托管链群激活质押，维护激活状态及索引。`GroupMemberRelation` 维护跨行动的首次成员上游关系。LP 与 GroupAction 分别维护参与和退出状态。GroupService 按绑定 GroupAction 的成果计算角色奖励，并提供共享 Manager 激活质押与绑定 Executor 验证候选人质押的汇总查询。
- 当前集成验收由本仓的 [`ExecutorCoreIntegration.t.sol`](test/integration/ExecutorCoreIntegration.t.sol)（真实 Core 回调、下一阶段链群加入和结算授权）与 [`LpExecutorRealIntegration.t.sol`](test/integration/LpExecutorRealIntegration.t.sol)（LP 生命周期）覆盖。
- GroupAction 与 GroupService 的实现、接口、事件、边界、fuzz 和 invariant 测试已在本仓维护，`test/GroupService*.t.sol` 覆盖构造、来源结果结算、二次分配、事件与边界。
- 自有接口以本仓 `src/interfaces/` 为唯一来源；Core 接口直接使用 `lib/core/src/interfaces/`，不维护副本。

## 成员激励接口

三个内置 Executor 都实现 [`IMemberRewardExecutor`](src/interfaces/IMemberRewardExecutor.sol)。`memberReward` 按代币、轮次、行动和 `memberId` 返回待铸造到账金额、已铸造到账金额及状态。仍有金额待铸造或待销毁时为 `Pending`，结算完成为 `Settled`，其余为 `Unavailable`。待铸造和已铸造的到账金额都大于零时，前端可显示「已领取一部分」。`mintMemberReward` 返回本次实际到账。`mintMemberRewards` 每笔最多结算 4 项，返回各项实际到账。

按 `memberId` 查奖励时，链群行动用 `memberReward` 就能查到完整的个人奖励。需要额外信息时才加明细入口，单类用 `rewardDetail`，多类用 `xxxRewardDetail`。LP 的 `rewardDetail` 返回铸造量、销毁量和状态，待结算时返回预估量，结算后返回实际量。

`providerAttribution` 按链群和行动者返回首次归属身份和首次加入轮次 `joinedRound`。反查同一份记录用两条分页：`groupIdsWithAttributionByProviderId` 列出以该身份为归属来源的链群，`memberIdsWithAttributionByProviderIdByGroupId` 列出该链群下归属该身份的成员并按 `memberIds` 下标返回各自的 `joinedRounds`。归属只写一次、永不删除，退出或撤回都不移除，所以列表只增不减、`reverse` 就是首次归属的逆序，`offset` 可以跨调用缓存。归属记录里不存区块：验证只比较轮次。前端要显示时间，可查 `Phase.phaseInfo(joinedRound + 1)` 的起始区块再取其时间戳，那只是加入期的开始时间，无法还原精确的加入区块或时间。`providerScoreAtLayer` 返回指定 Provider 的该层得分和全群总分。`providerGeneratedActionRewardsByGroupId` 返回来源行动配置的追溯深度，以及指定 Provider 在协议支持范围内的各层归属激励。单层查询用 `providerGeneratedActionRewardByGroupIdByLayer`。`totalGeneratedActionRewardByGroupId` 返回链群整轮行动激励总额，`totalProviderGeneratedActionRewardsByGroupId` 返回指定 Provider 的整轮各层归属金额。查群主时同样传 `providerId = groupId`。 [IGroupActionExecutor](src/interfaces/IGroupActionExecutor.sol)

`memberRewardDetail` 按 `memberId` 返回群主、验证者、合伙人和 Provider 四组激励，以及治理上限前后的群主预算。`groupOwnerRewardBudget` 也可单独查询这两种预算，差额是应销毁的超额。群主只需销毁时，`groupOwnerReward` 的两个金额均为零，状态从 `Pending` 变为 `Settled`。 [IGroupServiceExecutor](src/interfaces/IGroupServiceExecutor.sol)

三个内置 Executor 在 [`IActionParticipation.sol`](src/interfaces/IActionParticipation.sol) 中共享 `IActionParticipationView` 的三项只读能力：`joinedAmountByActionId`、`joinedAmountByMemberId` 与 `joinTokenAddress`。`IActionParticipation` 继承该视图并增加 `exit`，因此只有 LP 与 GroupAction 继承完整接口并另行提供各自参与写入，GroupService 只实现共享的只读能力，不提供服务参与写入。

LP 与 GroupAction 各自通过 `IActionParticipationIndexes` 提供参与分页。`joinedActionIdsByMemberId` 返回成员在该社区仍有正余额的行动，包含本轮无票的行动。`memberIdsByActionId` 返回目标加入轮在该行动持有正余额的成员。GroupAction 覆盖该行动的所有链群，自有资金和 Provider 资金均计入。当前加入轮反映最新状态，已结束的轮次保留该轮结束时的快照。轮 0 为空，查询未来加入轮会回滚。 [IActionParticipationIndexes](src/interfaces/IActionParticipationIndexes.sol)

两种分页均返回真实总数，`limit = 0` 可只取总数，越界返回空页。`reverse` 按存储顺序反向读取。删除时可能将末尾元素移入空位。翻阅当前行动列表时固定在同一区块。翻阅按轮成员列表时可固定在同一区块，也可查询同一个已结束的加入轮。

`IGroupServiceExecutor` 的 `joinedAmountByActionId` 汇总来源社区全部 GroupAction 在来源加入轮仍未释放的链群激活质押和验证候选人质押。`joinedAmountByMemberId` 对传入的 `memberId` 汇总同一来源社区中角色身份为 `groupId` 的激活质押与角色身份为 `verifierId` 的候选人质押。`groupId` 与 `verifierId` 都是 MemberNFT 的 `memberId`，同一身份兼任两种角色或涉及多个来源行动时，实际锁定金额相加。

两类锁定资金都使用来源社区代币，也就是服务的 `actionTokenAddress`。`joinTokenAddress` 返回该社区代币，并非来源 GroupAction 的成员参与资产。来源行动若使用 LP token 等不同资产，须用来源社区 `tokenAddress` 与来源 `actionId` 调用来源 `IGroupActionExecutor.joinTokenAddress(sourceTokenAddress, sourceActionId)`，服务行动 ID 不能代替来源行动 ID。

GroupService 的两个金额查询按来源加入轮读取，输入 `round` 即 `phase - 1`。当前来源加入轮反映最新锁定余额，过去轮次保留该轮结束时快照。验证候选人质押按结算前的整笔金额计入，包括已退出候选名单或已失职的人。成功取回质押会从当前读数移除整笔金额，包括被销毁的部分。上述查询只暴露来源社区锁定金额，不创建服务成员、服务加入、服务退出或 Group Chat 资格，也不改变角色结算规则。

群主直接查询或领取分账后的奖励。权重按该链群当轮已验证的行动计算。合约先按整轮预算切出 Provider 激励，再按验证成果计算外部 Provider 份额和归属 owner 的部分。Provider 的取整尾差留在合约。

| 角色 | 按身份汇总查询与领取 | 细分查询与领取 | 查找细分来源 |
| --- | --- | --- | --- |
| 公共验证者 | `verifierReward`、`mintVerifierReward` | 按服务行动整轮结算 | 按服务行动整轮结算 |
| 链群 owner | `groupOwnerReward`、`mintGroupOwnerReward` | 按服务行动整轮结算 | 按服务行动整轮结算 |
| 合伙人 | `partnerReward`、`mintPartnerReward` | `partnerRewardBySourceActionIdByGroupId`、`mintPartnerRewardBySourceActionIdByGroupId` | `groupIdsWithPartnerRewardByPartnerId` → `actionIdsWithPartnerRewardByGroupIdByPartnerId`；`mintPartnerRewards` 可批量领取 |
| Provider | `providerReward`、`mintProviderReward` | `providerRewardBySourceActionIdByGroupId`、`mintProviderRewardBySourceActionIdByGroupId` | `groupIdsWithProviderRewardByProviderId` → `actionIdsWithProviderRewardByGroupIdByProviderId`；`mintProviderRewards` 可批量领取 |

四类角色的整轮查询均直接返回待铸造量、已铸造量和状态，与 `memberReward` 一致。按角色领取会跳过已领的份额。查历史来源时，先分页查询链群，再按链群分页查询来源行动。单笔查询返回金额和 `isMinted`。选定多笔后可用两组并行的来源行动 ID 和链群 ID 批量领取，每笔最多 32 项。

当前合作关系可单独查询。Provider 用 `groupIdsWithQuotaByProviderId` 和 `actionIdsWithQuotaByProviderIdByGroupId` 查询仍有额度的链群和行动，已投入行动的额度也计入。Partner 用 `groupIdsByPartnerId` 和 `actionIdsByGroupIdByPartnerId` 查询当前验证轮生效的链群和行动配置，用 `partnerRatio` 查看指定轮次的比例。

## 构建与测试

```sh
git submodule update --init --recursive
forge build --force --deny warnings
forge build --sizes
forge test
```
