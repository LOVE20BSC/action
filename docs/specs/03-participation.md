# 行动参与

## 资产来源与身份

参与资产按来源记账，主体统一使用 `memberId`；钱包仅为当前控制者：

| 来源 | 归属及记账 |
| --- | --- |
| 自有资产 | 参与成员自己的代币，归其 MemberNFT；来源键 `providerId = 0` |
| Provider 额度资产 | Provider MemberNFT 提供，归 Provider；按 `tokenAddress + actionId + memberId + providerId` 独立记账 |

只有 LP 与 GroupAction 提供 `join` 写入，也只有这两类 Executor 实现完整 `IActionParticipation` 的 `exit`。GroupService 没有服务参与写入，只共享 `IActionParticipationView` 的三项只读查询。GroupService 的金额查询汇总共享 GroupManager 的来源社区激活质押，以及绑定 GroupAction Executor 的来源社区验证者质押。来源加入轮为 `phase - 1`，当前轮反映最新锁定余额，过去轮次保留轮末快照。完整口径见 [GroupService Executor](06-service-executor.md#参与查询)。

GroupAction `join` 的资产来源由 `providerId` 决定：`0` 表示成员自有代币，非零表示从该 Provider 已存入合约的额度中扣减。同一成员可在同一行动上混合多个来源，重复 `join` 按来源分别追加；成员总参与量、行动总参与量和链群总参与量都包含全部来源。`ownAmount = 0` 且 `providerAmount > 0` 的 Provider-only 成员仍是当前参与成员，参与索引与 Group Chat 资格不要求自有金额。

Provider 提供的是额度：Provider 授予、追加或收回额度，成员在额度内自行决定使用多少（部分或全部）。额度授予即存入合约，只有被 `join` 使用的部分才进入行动，未使用的额度始终留在合约内可退还给 Provider。

合约内的 Provider 资金只有**可用额度**与**已投入**两种状态，成员侧动作只在两者之间移动，不转出合约：`exit` 把该 Provider 的已投入恢复为可用额度，`withdrawProviderQuota` 按链群撤回尚未使用的额度（可部分撤回，不改变参与量）。Provider 自己的 `removeProviderQuota` 收回整笔授权：可用额度与已投入一并转出，已投入部分同额减少该成员的参与量（总参与量归零时自动退出）。

可复用的行动轮次状态至少按 `tokenAddress + actionId + round` 隔离；NFT 转移不改写投票、快照、验证或已结算结果。

## 参与索引

`LpExecutor` 与 `GroupActionExecutor` 各自维护 [`IActionParticipationIndexes.sol`](../../src/interfaces/IActionParticipationIndexes.sol) 声明的两条分页查询。列表只在当前 Executor 与指定 `tokenAddress` 内读取，不跨 Executor 合并。两个索引在参与余额跨过零值时增量维护，不通过扫描全体链群、行动或成员生成。

- `joinedActionIdsByMemberId` 返回指定成员当前参与余额为正的行动。LP 以该行动的 LP 余额判断；GroupAction 以自有量与全部已投入 Provider 额度之和判断，只有 Provider 投入也算。余额归零时移除行动，部分撤回仍有余额时保留。结果按当前余额维护，与行动在当前治理轮是否有票无关。
- `memberIdsByActionId` 返回指定行动在目标加入轮的真实参与成员集合。LP 以 LP 余额为正判断。GroupAction 汇总该行动下成员的自有与 Provider 投入，Provider-only 成员也计入。同一加入轮反映查询时的余额。首个正余额加入集合，部分撤回不删除，最后一份余额归零后删除。目标轮结束后集合作为快照保留。目标轮没有写入时继承最近历史，显式归零仍使后续轮为空。

两条查询都是只读定长页，使用标准 `(offset, limit, reverse)` 分页并返回真实 `totalCount`。`offset` 达到或超过总数、`limit` 为 `0` 时返回空数组与总数。结果长度为 `min(limit, remaining)`，其中 `remaining` 是 `offset` 后的条数；`limit` 由调用方按请求和区块状态自定，协议不设固定上限。集合采用 swap-and-pop 删除，因此 `reverse` 只承诺逆序遍历当前存储顺序，不代表加入逆序或获得票序。不同状态快照的调用（包括 `eth_call`）即使使用同一 `offset` 也可能得到不同内容。调用方读取完整分页时，必须为所有页固定同一区块，以同一状态快照读取各页与 `totalCount`，不能按首页加增量页拼接。两条参与索引中，只有 `memberIdsByActionId` 在目标加入轮结束后形成可按该轮读取的历史快照，调用方可显式指定该已结束加入轮并固定读取。`joinedActionIdsByMemberId` 与未结束的目标加入轮按调用所在区块读取当前状态。`memberIdsByActionId` 的未来轮错误边界见[行动阶段与 Round](02-phase-model.md#阶段映射)。

## 授权口径与资产转移

**ERC721 授权不授予 action 写权限**：全部入口只认 `ownerOf(memberId) == msg.sender`。ERC721 的 `approve` / `setApprovalForAll` 让操作者能转让 NFT，但不让操作者调用 action 的写入口；与 core 卷 `G-02` 的 ERC721 授权口径同源，action 层按更严的一侧执行。

**资产随 NFT 转移（三处口径）**：① LP 仓位与已存入代币按 `memberId` 归属，撤回与退出付给当前持有人；② GroupAction 的 Provider 额度按 `providerId` 当前持有人退还，GroupManager 托管的激活质押按 `groupId` 当前持有人退还；③ GroupService 二次分配的转账对象是结算时的接收 NFT 持有人。NFT 转让即转移对应经济权益，不需要链上登记变更；旧持有人在同一笔转移后立即失去处分权，新持有人立即取得。

## 撤回与退出

- 自有资产与各 Provider 额度资产可同时存在，撤回只能撤回自己那份：`withdraw` 只减少自有账本，由成员当前持有人调用；`withdrawProviderQuota` 只撤回指定链群内该 Provider 的未使用额度，由该 Provider 当前持有人调用，不影响任何参与量。两者不互相抵扣，也不影响其他来源；成员总参与量（自有 + 全部 Provider）归零时才自动退出行动。LP 的部分撤回规则见 [LP Executor](04-lp-executor.md#部分撤回与退出)。
- `withdrawProviderQuota` 代币始终返还该 Provider 当前持有人，成员参与量不变。Provider 侧只有 `removeProviderQuota` 减少参与量。已投入部分随整笔授权一并撤回，撤回后该行动与成员总参与量为零时，GroupAction Executor 移除该行动与成员的当前索引项并更新群归属计数。其他行动或社区的关系保持不变。
- 成员 `exit` 结清全部来源。GroupAction Executor 先清自有账本并返还自有资产。混合来源成员在退款代币的只读回调中仍可见尚未恢复的 Provider 已投入余额，两条参与分页与群归属计数继续保留。退款成功后立即发一条 `GroupActionWithdrawn(providerId = 0)`，再逐个更新 Provider 来源余额并发 `ProviderQuotaRestored`。逐来源恢复不改成员分页或群归属。全部 Provider 来源恢复后，如该行动与成员归零，移除其当前索引项并更新群归属计数，最后发不带金额的 `GroupActionExited`。事件顺序见[事件规范 §4.4](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/event-standards.md#44-正常退出与仓位生命周期)。
- 仅自有且归零时，该行动与成员的当前索引项和群归属计数须在退款外呼前更新，退款成功后先发 `GroupActionWithdrawn`，再发 `GroupActionExited`。Provider-only 的 `exit` 没有自有退款回调，逐个恢复 Provider 余额并发 `ProviderQuotaRestored`，全部恢复后归零时更新索引与关系计数，最后发 `GroupActionExited`。Provider 来源恢复为可用额度后仍留在合约内，Provider 可用 `removeProviderQuota` 取回。普通自有 `withdraw` 每笔发一条 `GroupActionWithdrawn`，该行动与成员归零时再发 `GroupActionExited`，仍有 Provider 余额时不退出。`withdrawProviderQuota` 只撤回未使用额度、不改参与量，只发 `ProviderQuotaRemoved`（`quotaTotal` 为后置授权额度）。
- 同一成员已归属其他链群回 `AlreadyInOtherGroup(memberId, existingGroupId, requestedGroupId)`；未加入时退出回 `NotJoined(tokenAddress, actionId, memberId)`。
- 加入阶段内撤回更新当轮参与权；阶段结束后不得回写该 Round 历史。
- 不同 Executor 分别定义正常加入和退出规则。GroupAction 的资产与链群归属都由自身处理，不存在跨 Executor 的注册表或强制清理入口。

退款外呼前，参与金额、两条参与分页与该行动对应的群归属计数须与清除自有账本后的尚存余额一致。仅自有归零时外呼前移除该行动与成员的索引项并更新关系计数，混合来源保留尚存的 Provider 记录。其他行动或社区的关系不变。已结束加入轮的参与快照保持冻结，不因当前退出改写。任一退款外呼失败时，当前参与金额、两名单、关系计数和其他受影响状态整笔回滚。

## Provider 额度接口

以下接口与额度规则属于 GroupAction Executor；LP 不实现 Provider 额度业务。

Provider 额度接口见 [`IGroupActionJoin.sol`](../../src/interfaces/IGroupActionJoin.sol)。

额度按 `tokenAddress + actionId + groupId + providerId + memberId` 记录，只有 Provider 当前持有人可改。**`groupId` 与 `memberId` 只是记录定位键，权限主体只有 `providerId` 的当前持有人**——成员身份是业务对象，不是调用者判据。成员身份须存在且不同于 Provider（`memberId == providerId` 回 `QuotaMemberIsProvider(providerId)`，成员为 0 由 `ownerOf` 回 `ERC721NonexistentToken`），成员不能是本链群 owner（回 `QuotaMemberIsGroupOwner(groupId)`），两个数组等长，额度为正。同一成员重复授予是追加额度，不再回滚。

**可观测顺序**：`onlyMemberOwner(providerId)` → `ZeroGroupId()` → 链群身份不存在 `GroupNotExist(groupId)` → 链群未激活 `GroupNotActive(groupId)` → 数组等长 `QuotaArrayLengthMismatch(len0, len1)` → 空 `memberIds` 早退（不触发资格校验）→ 逐项的 `QuotaMemberIsProvider` / `QuotaMemberIsGroupOwner` / `ZeroQuotaAmount` / 接收方 `ownerOf` → **资格门禁**。任一项失败整笔回滚，代币外呼在循环之后。

**资格门禁（`ProviderNotInGroup(groupId, providerId, actionId)`）**：当被资助者在该链群的原始首次归属为零（这次授额可能建立一条新归属边）时，Provider 必须已在该链群有过首次归属；链群主豁免。被资助者已有归属（含入群后退出）时不做此检查，因此同一 Provider 给多个未入群成员授额时每个元素都单独校验。**授额本身从不建立归属**，本门禁只是禁止「从没在本群入过群的人」成为某条新边的上游。

本错误是「批量入口的元素错误必须能定位失败元素」规则的**显式例外**：它描述的是 Provider 的资格状态（与哪个收款元素无关），因此载荷不携带 `memberId` 或元素下标；同一批里多个元素同时不合格时返回同一个三元组。需要定位具体元素时，用 `providerQuotas` 或逐项复核。`addProviderQuota` 与 `removeProviderQuota` 的批次大小由调用方自行决定，协议不设固定上限。批次列表和交易 gas 预算由调用者控制，任一项失败时整笔交易回滚，调用者可缩小输入后重试。该批次长度不会成为第三方必须完整遍历或完成的后续流程。该例外仅适用于这两个授权的外层入口。`withdrawProviderQuota` 的 `amount == 0` 是显式错误（`ZeroQuotaAmount(memberId)`），不是「按 0 撤回」的空操作。批量入口保持严格模式，任一元素失败整笔回滚，不做跳过。

额度授予即存入合约。`addProviderQuota` 把对应代币从 Provider 当前持有人转入合约托管并追加授权额度，逐项写入后发 `ProviderQuotaAdded`。`removeProviderQuota` 按 `memberIds` 输入顺序写账。每项先清零授权额度并减少已投入参与量，已投入额度为正时立即发 `GroupActionWithdrawn(providerId = 该 Provider 的 memberId, amount = 已投入额度)`，随后发 `ProviderQuotaRemoved(amount = 本项收回总额, quotaTotal = 0)`。全部项写完后，仅对真正归零的成员移除该行动与成员的当前索引项并更新群归属计数，其他关系保持不变。随后只向 Provider 当前持有人做一次汇总退款。退款成功后，仅为本批真正归零的成员按输入顺序发 `GroupActionExited`。`ProviderQuotaRemoved` 只记录额度变化，`GroupActionExited` 才是成员退出终态。任一项或汇总退款失败时整笔交易回滚。成员 `join` 使用额度时只消耗可用额度、不再转移代币。`withdrawProviderQuota` 按链群撤回尚未使用的额度（支持部分撤回），授权额度同额扣减并发 `ProviderQuotaRemoved`，成员参与量不变。托管资金不按来源隔离存放，额度和已投入部分都由 Executor 按来源账本核算。

额度入口按三态分开：`groupId == 0` 报 `ZeroGroupId()`（参数缺省），链群非零但身份不存在报 `GroupNotExist(groupId)`；两者不再归一，链下可据此区分「漏传参数」与「链群已被删除」。`removeProviderQuota` 的空 `memberIds` 在链群存在时是空操作。

**未知行动的本地错误边界**：LP `join` 在金额校验后、轮次校验前读取本 Executor 的创建记录，未创建回 `ActionNotCreated(tokenAddress, actionId)`。GroupAction `join` 的可观测顺序为 `onlyMemberOwner`（先解析 `ownerOf(memberId)`）→ `amount == 0` 回 `ZeroParticipationAmount()` → `groupId == 0` 回 `ZeroGroupId()` → 本地 `createdRound` 为 `0` 回 `ActionNotCreated(tokenAddress, actionId)` → 加入窗口未开回 `JoinNotOpen(tokenAddress, actionId, currentPhase, createdRound)` → 链群身份不存在回 `GroupNotExist(groupId)` → 成员已归属其他链群回 `AlreadyInOtherGroup(memberId, joinedGroupId, groupId)` → 链群未激活回 `GroupNotActive(groupId)` → 加入轮次未开始回 `RoundNotStarted(1, 0)` → **链群主本人使用非零 `providerId` 入群回 `GroupOwnerExternalQuotaRejected(groupId, providerId)`**。因此 `(tokenAddress, actionId)` 未创建时，即使传入的 `groupId` 不存在或对应链群未激活，也先命中 `ActionNotCreated`，不会改报 `GroupNotExist` 或 `GroupNotActive`；`GroupNotExist` 与 `GroupNotActive` 只在该行动已创建且加入窗口已开启后可达。成员结算和验证者候选人入列、恢复、说明更新对未创建行动回 `ActionNotCreated(tokenAddress, actionId)`。GroupManager 激活 GroupAction 时，经激活回调校验行动创建记录，缺失时回 `GroupNotCreated(tokenAddress, actionId)`，其前置配置检查与回调顺序见[链群激活与停用](05-group-action-executor.md#行动建立与链群管理)。GroupService 没有 `join`，`setPartners` 引用未创建来源行动时回 `UnknownSourceAction(sourceTokenAddress, sourceActionId)`。GroupActionMainManager（`am`）与 GroupActionGovManager（`ag`）对无效、非行动、错 Executor、错模式或未初始化行动统一回 `ActionNotExist(tokenAddress, actionId)`。这些错误分属不同模块，链下不得把一个 selector 当成全部未知行动的统一响应。

`withdrawProviderQuota` 金额须满足 `0 < amount <= 该链群内该 Provider 的可用额度（授权 − 已用）`，不影响任何参与量、自有或其他 Provider 账本。Provider 身份不授予成员 `exit` 权限，也不授予成员管理 Provider 额度的权限。历史零值按 RoundHistory 记录；无历史额度返回 0，空名单返回等长空数组。`providerQuotas` 按标准分页返回某 Provider 在某个链群的授权表（成员、授权额度、已使用额度与真实总数）：授权额度只由 Provider 动作变动——授予追加、`removeProviderQuota` 清零、`withdrawProviderQuota` 减去撤回的未使用额度；已使用额度取该成员在当前所属链群的已投入量（成员已不在该链群时为 0），可用额度 = 授权额度 − 已使用额度；名单保留到授权额度归零。`providerAmountsByMemberId` 按标准分页返回某成员在 `round` 轮有余额的来源及其金额（RoundHistory 懒继承：无记录继承最近历史）；成员在某轮的参与记录由 `joinInfo` 返回（`JoinInfo`：`joinedRound`、`groupId`、`ownAmount`、`providerAmount`）；`joinedAmountByMemberId` 给出聚合总量，`joinInfo` 不重复计算。

验收见 [Action 验收](08-testing.md)。

## 状态口径

- `providerQuotas` 的「已使用额度」取成员**当前所属链群**的已投入量：成员换链群或退出后，旧链群已用额度归零、可用额度回到全额；Provider 不得用「可用额度变小」推断资金仍被占用。
- `removeProviderQuota` 是批量整笔收回，`memberIds` 重复时第二次命中 `QuotaNotGranted` 并整批回滚；链下批量脚本必须先按 `memberId` 去重。`withdrawProviderQuota` 按成员逐笔退，两种批量语义不对称。
- 三个质押/额度计数器维度不同：`ownAmount` 是成员自身投入，`providerAmount` 是已投入的 Provider 额度，`GroupManager.activationStakeByGroupId` 是按 `groupId` 聚合的当前激活质押；`joinedAmount` 只由 `joinedAmountByMemberId` 给出，不得互相换算。

`ActionMaxJoinAmountExceeded(memberId, newTotal, 0)` 表示该成员新增后余额超过当前行动上限。加入轮尚未开始、该轮社区总票数为零、该行动无票、行动未配置参与代币或 `maxJoinAmountRatio = 0` 时，`maxJoinAmount` 返回零。上限公式与查询顺序见 [GroupAction 配置](05-group-action-executor.md#行动建立与链群管理)。

早期参与接口与错误审查记录见 [Matt-Gov 历史审查档案](https://github.com/LOVE20BSC/matt-gov/tree/main/review/action-error-review-2026-11)。
