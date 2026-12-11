# 行动阶段与 Round

Action Executor 共享 Core 投票轴，但参与、验证和铸币生命周期由各自定义。LP 与 GroupAction 有加入写入口，GroupService 没有独立加入或退出写入口，只按来源加入轮读取来源社区锁定质押。各 Executor 从 `Phase.currentPhase()` 计算所需业务 Round，不把当前 Phase 号直接当作所有阶段的 Round。

## 阶段映射

令 `p = currentPhase()`，下表保留当前 Action 规格的映射：

| Executor | 投票 Round | 加入 Round | 验证 Round | 铸币 Round |
| --- | --- | --- | --- | --- |
| LP（三阶段） | p | p - 1 | 无独立验证阶段 | p - 2 |
| GroupAction（四阶段） | p | p - 1 | p - 2 | p - 3 |
| GroupService | p | p - 1，只读来源参与 | p - 2，复用行动结果 | p - 3 |

计算结果小于 1 时，要求当前阶段已开始的 Round getter 和操作回滚 `RoundNotStarted(1, 0)`（`requiredRound` 为 1，`currentRound` 为推导出的 0）。结果有效只表示阶段已开始，实际参与或铸币条件仍由 Executor 校验。获得票的 LP 或 GroupAction Proposal 在全局 Phase 增加一后开放加入；此时加入 Round 为当前全局 Phase 减一。GroupService 没有加入写入口，两个金额查询按同一来源加入 Round 读取。

投票、加入、铸币 Round 见 [`IActionExecutor.sol`](../../src/interfaces/IActionExecutor.sol)。GroupAction 和 GroupService 额外提供 `currentVerifyRound()`；LP 不提供虚构的验证接口。只有 LP 与 GroupAction 的加入类写操作写当前加入 Round。GroupService 的 `currentJoinRound()` 与 `joinedAmount*` 不形成服务成员、服务加入或服务退出状态，它们提供来源加入轮和来源社区锁定质押的只读视图。三个内置 Executor 共享 [`IActionParticipationView`](00-executor-interface.md#内置-executor-公共面)，只有 LP 与 GroupAction 另实现该文件中的 `exit`。验证只接受当前验证 Round，历史铸造允许 `1 <= round <= currentMintRound()`。

**按加入轮读取历史**。令 `joinRound = ActionRoundAxis.joinRound(PHASE_ADDRESS)`。下列查询在 `round > joinRound` 时统一回滚 `RoundNotStarted(round, joinRound)`，两个载荷分别为请求轮次和当前加入轮。即使没有行动或成员记录，也先检查轮次。`phase` 为 0/1 时，任何正轮次都尚未开始。`round = 0` 是可直接查询的历史起点，可包含 Phase 1 锁定的激活质押和验证者押金。没有记录时，金额与加入标记返回 `0` / `false`，成员等名单为空，验证资料按模板返回空字符串值。分页 `offset` 越界仍返回空列表与真实总数。

| 范围 | 受此边界约束的查询 |
| --- | --- |
| `joinedAmount*` 查询（LP/GroupAction 参与量，GroupService 来源社区锁定质押） | `joinedAmountByActionId`、`joinedAmountByMemberId` |
| LP / GroupAction 参与快照 | `memberIdsByActionId` |
| GroupAction 参与历史 | `joinInfo`、`joinedAmountByGroupId`、`groupIdsByRound`、`memberIdsByGroupId`、`providerAmountsByMemberId`、`verificationInfosByRound` |
| GroupManager 激活质押历史 | `totalActivationStakeByRound`、`activationStakeByGroupIdByRound`（快照键为激活/停用时的 `phase - 1`） |
| GroupAction 验证者押金历史 | `totalVerifierStakeByRound`、`totalVerifierStakeByRoundByVerifierId`（快照键为候选人质押变化时的 `phase - 1`） |

激活质押变动由 GroupManager 记录，验证者质押变动由 GroupAction 记录。两者使用交易流程中已读取的 Phase，经 `ActionRoundAxis.joinRoundAtPhase(phase)` 得到历史键。查询当前来源加入轮时反映最新余额，较早轮次保留该轮结束时快照。GroupService 的两个金额查询分别读取两类来源历史的社区总量和 `memberId` 总量后相加。

**轴库分层**。内置 Executor 共用的 `ActionRoundAxis.joinRoundAtPhase` 定义加入轮（`phase < 2 ? 0 : phase - 1`）。`ActionRoundAxis.joinRound` 从 Phase 合约读取阶段后复用该换算。`GroupActionRoundAxis` 定义 `verifyRound`（`phase - 2`）和 `mintRound`（`phase - 3`），`LpRoundAxis` 定义 LP 的 `mintRound`（`phase - 2`）。要求阶段已开始的加入与验证入口分别复用 `ActionRoundAxis.currentJoinRound` 与 `GroupActionRoundAxis.currentVerifyRound` 的守卫，二者使用 `RoundNotStarted(1, 0)`。

冷启动示例：

| 当前 Phase | 已开始的最早业务 |
| --- | --- |
| 1 | 治理轮 1 / LP 行动轮 1 / 链群行动轮 1 / 链群服务轮 1 投票 |
| 2 | LP 行动轮 1、链群行动轮 1 加入；治理轮 2 投票。GroupService 按加入轮 1 读取来源社区锁定质押，没有加入写入口 |
| 3 | LP 行动轮 1 铸币及链群行动轮 1、链群服务轮 1 验证；LP 行动轮 2、链群行动轮 2 加入 |
| 4 | 链群行动轮 1、链群服务轮 1 与 LP 行动轮 2 铸币；其他轮次继续流水运行 |

例：Phase 5 时，LP 行动轮与链群行动轮的加入轮为 4；GroupService 的参与查询也读取来源加入轮 4。LP 行动轮铸币轮为 3，链群行动轮、链群服务轮铸币轮为 2。GroupService 没有独立的服务加入写入口。

## 服务验证复用

服务 Proposal 面向整个 `actionTokenAddress` 社区的 GroupAction。来源行动在 Phase `N + 2` 完成 Round N 验证时累计社区总激励和验证者权重。Phase `N + 3` 开放同轮的服务结算，直接使用这两个累计值。Owner 权重只计算 Round N 产出行动中的链群切片。源行动完成验证即可计入，无需先铸造其成员激励。公式见 [服务 Executor](06-service-executor.md)。

GroupManager 的 `activateGroup`、`deactivateGroup` 用投票轮 `IPhase.currentPhase()` 保存激活与停用轮，激活当轮的停用回滚。GroupAction 的激活回调与 `setGroupConfig` 按同一投票轮保存描述历史。激活质押余额另按来源加入轮保存。激活可以在行动创建后、加入开放前进行。

实现与组织上下文一致：LP 为三阶段，GroupAction 和 GroupService 为四阶段。

## 轴库与哨兵

- `ExecutorBase._joinRound()` 与 GroupAction 的加入模块通过 `ActionRoundAxis` 读取加入轮。铸币轮由各类型轴派生（GroupAction `phase < 4`、GroupService `phase < 4`、LP `phase < 3` 时为 `0`）。当前阶段计算用 `0` 表示「阶段未开始」，业务轮次从 `1` 起。
- 内部轴函数在阶段尚未开始时返回 `0`。公开 `currentVoteRound()`、`currentJoinRound()`、`currentVerifyRound()` 和 `currentMintRound()` 要求对应轮次已开始，失败回滚 `RoundNotStarted(1, 0)`。历史参与查询以内部加入轮作为上界，允许读取 `round = 0`。
- 同一 `round` 在各 Executor 的可结算时点相差一个 Phase（LP 三阶段、GroupAction/GroupService 四阶段），链下必须按 Executor 分窗口取数，不能按统一 `mintRound` 聚合。
- LP 与 GroupAction 的加入入口直接读取本 Executor 的创建记录，并在当前投票轮不大于创建轮时回滚 `JoinNotOpen`。GroupService 没有加入或退出入口，只共享 `IActionParticipationView` 的三项只读查询。

早期轮次与错误审查记录见 [Matt-Gov 历史审查档案](https://github.com/LOVE20BSC/matt-gov/tree/main/review/action-error-review-2026-11)。
