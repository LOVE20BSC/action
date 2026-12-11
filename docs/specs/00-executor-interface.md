# Proposal Executor 与 Action 接口

## Core 边界

Proposal 直接保存 `executor` 和 `executorMode`。内置 Action Executor 实现 Core 的 [`IProposalExecutor`](https://github.com/LOVE20BSC/core/blob/main/src/interfaces/IProposalExecutor.sol)：

| 模式 | 要求 | 行为 |
| --- | --- | --- |
| `NoCallback` | 地址非零，可以没有代码 | Core 只把它作为提案奖励的铸造授权地址，不调用回调 |
| `Callback` | 地址必须有代码 | Core 在创建、推举和投票时直接回调 Executor |

Mint 从 `Submit.proposalExecutor(tokenAddress, proposalId)` 返回值中取得 `executor`，校验 `msg.sender == executor`。内置 Executor 在自己的业务结算中调用 `Mint.mintProposalReward`，以自身为 `recipient`，再按成员或角色分配。其他 Executor 可指定非零接收地址。

回调成功表示该次 Core 操作中的业务调用成功。成员参与资格、资产托管和分配结算由 Executor 及其业务依赖管理。

## 内置 Executor 公共面

当前 `LpExecutor`、`GroupActionExecutor` 和 `GroupServiceExecutor` 继承 [`IActionExecutor`](../../src/interfaces/IActionExecutor.sol)，共享以下查询和依赖 getter：

- `MINT_ADDRESS()`、`SUBMIT_ADDRESS()`、`VOTE_ADDRESS()`、`STAKE_ADDRESS()`、`MEMBER_NFT_ADDRESS()`、`PHASE_ADDRESS()`。
- 当前投票、加入和铸造轮次。GroupAction 与 GroupService 另提供当前验证轮。
- `MemberRewardMinted` 成员级事件，以及成员结算错误、轮次错误和 `AlreadyCreated(address tokenAddress, uint256 actionId)` 已创建守卫。

三个内置 Executor 都以 `IActionExecutor` 作为基础接口，并共享同一个独立文件 [`IActionParticipation.sol`](../../src/interfaces/IActionParticipation.sol) 中 `IActionParticipationView` 声明的三项只读能力，即 `joinedAmountByActionId`、`joinedAmountByMemberId` 与 `joinTokenAddress`。`IActionParticipation` 继承该视图并增加 `exit`，因此只有 `LpExecutor` 与 `GroupActionExecutor` 继承完整接口并另行提供各自参与写入，`GroupServiceExecutor` 只实现共享只读能力，不提供服务参与写入。该文件可整体复制给调用方；复制完整的业务接口时，还需连同该接口文件声明的 imports 一并复制。

参与集合使用独立的 [`IActionParticipationIndexes.sol`](../../src/interfaces/IActionParticipationIndexes.sol)。`LpExecutor` 与 `GroupActionExecutor` 各自实现并维护文件中的两条按索引分页读取，不合并成跨 Executor 的公共成员表。该接口不依赖其他业务接口，可只复制这一个文件给调用方。`GroupServiceExecutor` 不实现这两条参与集合读取，继续使用 `IActionParticipationView` 的三项金额与计价代币查询。具体状态与历史口径见[行动参与](03-participation.md#参与索引)。

`tokenAddress` 定位行动所在社区，`joinTokenAddress` 是该行动使用的参与代币，GroupAction 可以采用流动性凭证。`joinedAmountByActionId` 和 `joinedAmountByMemberId` 分别表示该参与代币最小单位计的指定轮次行动总量和成员量。GroupAction 的成员量包含已投入的 Provider 额度，LP 返回 LP 凭证毛量，有效参与量需扣除按参与时长计算的扣减量，见 [LP Executor](04-lp-executor.md#时间权重)。`GroupService` 的 `actionTokenAddress` 定位来源社区代币。GroupService 用服务的 `serviceTokenAddress + serviceActionId` 定位自己的三项只读查询，`joinedAmountByActionId` 与 `joinedAmountByMemberId` 汇总共享 GroupManager 在来源社区的激活质押，以及绑定 GroupAction Executor 在该社区的验证者质押，按指定来源加入轮读取仍锁定金额。`memberId` 是普通成员身份，同一 MemberNFT 作为 `groupId` 的激活质押与作为 `verifierId` 的申请押金相加。两类资金都使用来源社区代币，GroupService 的 `joinTokenAddress` 返回该社区代币，不代表来源 GroupAction 的成员参与资产。前端要发现来源 GroupAction 的非同代币参与资产（例如 LP Pair），必须用来源社区 `tokenAddress` 与来源 `actionId` 调用来源 `GroupActionExecutor.joinTokenAddress`。创建链群行动时，参与资产须有合约代码并能返回 `totalSupply()`。ERC-20 的 `decimals()` 是可选元数据。前端可按读到的精度换算展示及估值。精度无法确认时，保留原始最小单位，避免用默认精度计算估值或 APY。

| Executor | 参与模型 |
| --- | --- |
| LP | `join` 存入 LP 凭证；`withdraw` 部分或全部撤回；`exit` 清仓。 |
| GroupAction | `join` 绑定链群并可混合自有与 Provider 额度；`withdraw` 减少自有量；`exit` 结清全部来源。 |
| GroupService | 没有独立 `join`/`exit` 或其他参与写入。角色资格由来源 GroupAction 的按轮结果形成。共享三项只读查询，其金额汇总来源社区锁定质押。 |

## 回调鉴权

三个内置 Executor 的提案回调只接受绑定 Core 合约的调用：创建和推举回调接受 Submit，投票回调接受 Vote。创建回调先完成 Submit 鉴权，再以本 Executor 的持久创建记录拒绝重复创建。三个 Executor 对同一 `(tokenAddress, actionId)` 的第二次创建回调都回滚 `AlreadyCreated(tokenAddress, actionId)`；该判定早于创建数据长度、地址编码和业务配置校验，因此重复创建不会因新 payload 非法而改报配置错误。只有实际调用创建记录守卫的业务入口才会回滚 `ActionNotCreated(tokenAddress, actionId)`，例如 LP 与 GroupAction 的 `join`；未加入的 LP/GroupAction `exit` 回 `NotJoined(tokenAddress, actionId, memberId)`，GroupService `setPartners` 对未创建的来源行动回 `UnknownSourceAction(sourceTokenAddress, sourceActionId)`。GroupManager 的激活入口先核对 Proposal 的 Callback 模式与代码地址，再收取所报质押并调用 Executor。GroupAction 的激活回调先解码、校验 GroupConfig，再对未初始化行动回滚 `GroupNotCreated(tokenAddress, actionId)`。各入口的错误顺序和完整边界见 [行动参与](03-participation.md)和[链群激活](05-group-action-executor.md#行动建立与链群管理)。

`ExecutorBase` 从 Mint 读取 Submit 与 Vote，从 Vote 读取 Stake，再从 Stake 读取 MemberNFT 与 Phase。这些地址在构造时固定，由部署脚本核对。

## 事件边界

创建事件由各 Executor 发出，例如 `LpActionCreated`、`GroupActionCreated` 和 `ServiceActionCreated`。参与事件由对应业务发出，例如 `LpJoined`、`GroupActionJoined`、`ProviderQuotaRestored`。成员领取由 `MemberRewardMinted` 记录。

Core 的 `ProposalRewardMinted` 是整笔提案奖励已经铸造的事实，由 Mint 发出。Action 不再发出同义的行动级奖励铸造事件，也不保存行动级铸造账本。

## 访问控制

成员参与、退出、申请人操作、角色领取和合伙配置，均以对应 MemberNFT 的 `ownerOf(memberId) == msg.sender` 为权限根。ERC721 的 `approve` 或 `setApprovalForAll` 不授予这些业务入口的处分权。回调入口按上节只接受 Submit 或 Vote。

GroupManager 的激活写入口和查询声明在 [`IGroupManager.sol`](../../src/interfaces/IGroupManager.sol)，Executor 的激活回调声明在 [`IGroupManagerExecutor.sol`](../../src/interfaces/IGroupManagerExecutor.sol)。永久首次关系声明在 [`IGroupMemberRelation.sol`](../../src/interfaces/IGroupMemberRelation.sol)。GroupAction 的 `providerAttribution` 和两条归属反查转发给固定的 GroupMemberRelation，`joined*` 当前参与索引保存在本 Executor。

完整 ABI 以本仓 [`src/interfaces/`](../../src/interfaces) 为准。
