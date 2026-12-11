# GroupAction Executor

GroupAction 使用 MemberNFT 身份，`groupId` 是链群主体的 `memberId`，不是钱包地址。参与资产见 [共同模型](03-participation.md)，四阶段映射见 [阶段模型](02-phase-model.md)。

## 配置与参与接口

GroupAction 是服务多个社区和 Proposal 的单例 Executor。配置按 `tokenAddress + actionId` 隔离。构造函数为 `GroupActionExecutor(address mintAddress, address groupManagerAddress, address groupMemberRelationAddress)`。构造时经 ExecutorBase 派生 Core 依赖，同时固定外部 `GroupManager` 与 `GroupMemberRelation` 地址。`DeployAction` 在广播前核对依赖代码与派生地址，`21_check.sh` 回读已部署的绑定地址。验证者按每轮投票选出唯一当选者。Executor 调用 Mint 完成提案奖励结算。[依赖与构造签名](00-components.md#构造函数与固定绑定)

**创建写入的唯一性与部署期不变量**：创建回调先完成 Submit 鉴权，再检查本 Executor 的持久创建记录。同一 `(tokenAddress, actionId)` 的重复创建回滚 `AlreadyCreated(tokenAddress, actionId)`，该检查早于创建数据解码和业务配置校验，因此新 payload 非法也不会把重复创建误报为配置错误。`activationStakeAmount`、验证信息模板与 `createdRound` 等行动配置只写一次。Core 不维护 Executor 白名单，提案创建者选择本 Executor 并承担相应业务风险。

参与、链群配置和历史查询接口见 [`IGroupActionExecutor.sol`](../../src/interfaces/IGroupActionExecutor.sol)。激活接口和首次上游关系接口分别见 [`IGroupManager.sol`](../../src/interfaces/IGroupManager.sol) 与 [`IGroupMemberRelation.sol`](../../src/interfaces/IGroupMemberRelation.sol)。

### 行动建立与链群管理

`GroupActionManager` 是运行在 `GroupActionExecutor` 存储上下文中的业务库。它负责行动创建回调、链群配置回调、`setGroupConfig`、配置查询、描述快照和行动参与上限查询。它不拥有链群激活账本，也不负责收取或退还激活质押。

独立部署的 `GroupManager` 负责 `activateGroup`、`deactivateGroup`、激活质押托管、当前激活集合和按加入轮保存的质押历史。激活时确认链群 NFT 持有人及尚未激活状态，再检查 Proposal 绑定的是 `Callback` Executor 且目标地址有代码，从所绑定的 Executor 读取 `requiredGroupActivationStakeAmount`，收取社区代币、记录激活并调用 `onGroupActivated`。GroupAction Executor 先核对 `msg.sender == GROUP_MANAGER_ADDRESS`，再由 `GroupActionManager.onGroupActivated` 解码并校验 `GroupConfig`、行动存在及治理下限，然后保存配置与描述快照。激活回调失败时整笔激活回滚。停用时 GroupManager 在独立账本中标记停用、调用 `onGroupDeactivated`（回调失败发 `GroupDeactivationCallbackFailed`，继续退款流程），再把押金退给 `groupId` 当前持有人。GroupAction Executor 的停用回调只验证调用者为固定 GroupManager。激活当轮停用回滚 `DeactivationLockedInActivatedRound`。

独立部署的 `GroupMemberRelation` 负责 `groupId + memberId` 的永久首次上游关系。只有当前激活行动的绑定 Executor 可以调用 `setParent`，关系只在首次设置时写入，退出、撤回或 NFT 转移后继续保留。群主是关系树的根，`parentId(groupId, groupId)` 返回零值，`hasRelation(groupId, groupId)` 返回 `true`。普通成员的上游须为群主或该链群中已建立首次上游关系的成员。`parentId` 返回上游身份与首次建立关系的加入轮，`parentPath` 返回两个长度为 `maxDepth` 的数组及实际填充项数 `count`，从直接上游开始，至多追溯到链群 owner，客户端读取数组前 `count` 项。反向分页接口为 `groupIdsWithChildrenByParentId` 和 `memberIdsByParentId`。

Submit 的内层创建数据传 `abi.encode(GroupActionCreationParams(...))`。`providerTraceDepth` 的取值范围是 0 至 `MAX_PROVIDER_LAYERS`，该上限由 GroupAction 和 GroupService 共同使用。直接 Provider 的层索引为 0，之后每层是上一层 Provider 在同一链群的首次归属。深度为 0 时，各层行动激励均按本群总分归属链群 owner。鉴权与重复创建守卫后验证编码，无法解码时回滚 `InvalidGroupActionCreationData`，追溯深度越界时回滚 `ProviderTraceDepthExceeded`。参与代币的 `totalSupply()` 调用回滚时报告 `InvalidJoinTokenAddress(joinTokenAddress)`。调用成功但返回值无法按 `uint256` 解码时，由 ABI 解码回滚。`maxJoinAmountRatio` 和 `activationMinGovRatio` 最高为 `1e18`，`verifierPunishmentRatio` 必须严格位于 `(0, 1e18)`。`verifierStakeAmount = 0` 表示入列时免押金。`GroupActionCreated` 记录完整创建配置，包括追溯深度和验证模板。

创建成功时只解码一次。创建出错时单独复验编码，编码有效则原样传出创建失败的原因，包括 Phase 的错误。

链群配置中，`maxCapacity`、`maxJoinAmount` 和 `maxAccounts` 分别约束该链群参与总量、单个成员参与量和成员数量，取零时关闭对应链群级上限。`minJoinAmount` 必须为正，非零最大加入量须大于或等于最小加入量。链群描述与验证候选人说明各限 1024 字节。`descriptionByRound` 按**投票轮**读取链群描述，与 `GroupActivated` 和 `GroupConfigChanged` 的轮次一致。空缺轮继承最近一次记录，从未设置时返回空串。

行动级单成员参与上限通过 `maxJoinAmount(tokenAddress, actionId)` 读取。它使用当前加入轮的社区总票数 `totalVoteAmount`、行动票数 `actionVoteAmount` 以及参与代币当前的 `totalSupply()`，按两次向下取整计算。

```text
baseAmount = floor(totalSupply × maxJoinAmountRatio / 1e18)
maxJoinAmount = floor(baseAmount × actionVoteAmount / totalVoteAmount)
```

当前加入轮未开始、社区总票数为零、该行动票数为零、尚无配置的参与代币时按上述顺序提前返回零。每次加入或追加均检查加入后的成员参与总量不超过该上限，另检查链群配置适用的容量、金额及人数约束。首次加入还须满足最小加入量。

**验证信息**：由 [`IGroupActionVerify.sol`](../../src/interfaces/IGroupActionVerify.sol) 继承 [`IVerificationInfo`](../../src/interfaces/IVerificationInfo.sol)，`IGroupActionExecutor` 再继承 `IGroupActionVerify`。验证信息分为两层：

- **Action 级别模板**：由行动创建者在提交提案时定义，通过 `verificationSchema(tokenAddress, actionId)` 查询，返回 `(keys[], descriptions[])`，说明加入者需要提交哪些验证字段（如 `["twitter_handle", "tweet_url"]`）及其含义（如 `["你的推特账号", "转发推文链接"]`）。
- **Member 级别实例**：由成员在加入行动时提交具体值，只按轮读取：`verificationInfosByRound(tokenAddress, round, actionId, memberId)` 返回模板键与该成员在指定 round 的值（历史继承：该轮无记录时取最近一条）。值只在 `join` 写入、写入轮就是当时的加入轮，所以传当前加入轮即「最新值」，尚无加入轮时传 `0` 得等长空串；不设「只取最新值」的并行入口，也不设按键单值读，调用方按 `keys[]` 下标取需要的字段。

验证模板使用 `GroupActionCreationParams` 内的 `verificationKeys` 和 `verificationDescriptions`，无需模板时两者均传空数组。模板在行动创建时确定。两数组不等长回滚 `VerificationInfoLengthMismatch`，超过 16 项回滚 `TooManyVerificationEntries`，名称或说明超过 1024 字节分别回滚 `VerificationKeyTooLong` 或 `VerificationDescriptionTooLong`。名称须非空并按原始字节去重，违规分别回滚 `VerificationKeyEmpty` 或 `DuplicateVerificationKey`。完整创建数据也受 `Submit` 的 16 KiB 上限约束。见 [Submit](https://github.com/LOVE20BSC/core/blob/main/docs/specs/05-submit.md)。

成员在加入或追加时可写入验证值。项数须匹配模板，最多 16 项，每项最多 1024 字节。`GroupActionJoined.verificationValues` 为空数组表示本次未提供新值，索引器应延续既有值。

管理操作要求持有 `groupId`，自有参与操作要求持有 `memberId`。链群激活由独立的 `GroupManager` 执行。它从 GroupAction Executor 读取固定的 `activationStakeAmount`，并把激活记录、当前集合和历史质押保存在自身存储中。GroupAction 的 `onGroupActivated` 回调只负责校验行动配置、治理下限和描述快照。`groupId` 即链群主体的 `memberId`，同一 `(tokenAddress, actionId, groupId)` 同时只能有一个激活记录。`GroupManager.isGroupActive`、`activeGroupIds`、`actionIdsByGroupId`、`actionIdsWithActiveGroups` 和 `tokenAddressesByGroupId` 读取当前激活状态，`groupActivation` 读取激活轮、停用轮和授权 Executor，`activationStakeByActionId`、`totalActivationStake`、`activationStakeByGroupId` 读取当前托管余额，两个 `*ByRound` 查询读取加入轮历史。`hasActiveGroups(tokenAddress, groupId)` 判断该链群主体在该社区是否存在当前激活行动，不是普通成员资格或 GroupService 加入判据。

同一行动中成员只能归属一个 Group，追加不得改链群；换链群须先正常退出。`join` 的资产来源由 `providerId` 决定：`0` 表示成员自有代币，非零表示从该 Provider 已存入合约的额度中扣减。同一成员可在同一行动上混合多个来源，重复 `join` 按来源分别追加；`joinInfo` 分列 `ownAmount` 与 `providerAmount`，聚合查询将两者相加。Provider-only 参与（`ownAmount = 0`、`providerAmount > 0`）也计入当前参与与 Group Chat 资格。`withdraw` 只减少自有账本，`withdrawProviderQuota` 只撤回指定链群内该 Provider 的未使用额度，成员总参与量归零时才清除当前参与关系。成员 `exit` 返还自有资产，并逐个把 Provider 已投入量恢复为可用额度；Provider 可再用 `removeProviderQuota` 取回托管代币。关系反查由独立 `GroupMemberRelation` 永久保留，参与索引和行动内群成员计数由 GroupAction Executor 按当前状态维护。无参与记录的 `JoinInfo` 返回全零。

**激活质押随链群 NFT 转移**。`GroupManager.deactivateGroup` 把 `activationStakeAmount` 退还给 `groupId` 当前持有人。`activatedRound` 与 `deactivatedRound` 使用投票轮，激活当轮停用会回滚 `DeactivationLockedInActivatedRound`。激活质押的加入轮快照由 GroupManager 记录，仍未释放的激活质押由 GroupService 的来源社区参与查询读取。

## 当前归属与索引

事实关系为 `tokenAddress + actionId + groupId + memberId`。跨本 Executor 的全部社区与行动维护一小组**由参与事实驱动**的索引（`joined*` 记号即指这一族：只有真的有人参与过才会入榜），读取按 [集合读取函数的设计原则](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/dev-standards.md#43-集合读取函数) 收敛，不为每个维度组合维护全量索引：

| 查询 | 语义 |
| --- | --- |
| `isGroupMember(groupId, memberId)` | 该成员当前是否归属该链群（跨全部社区与行动聚合），Group Chat 的链上判据 |
| `joinedGroupIds` | 当前有归属成员的链群 |
| `joinedGroupIdsByMemberId` | 某成员当前归属的链群 |
| `joinedTokenAddressesByGroupIdByMemberId` | 某成员在某链群下的归属涉及哪些社区 |
| `joinedMemberIds` | 当前有归属的成员 |
| `joinedMemberIdsByGroupId` | 某链群当前的成员 |
| `groupIdsWithAttributionByProviderId` | 以该身份作为首次归属来源的链群（跨社区） |
| `memberIdsWithAttributionByProviderIdByGroupId` | 该链群下归属该身份的成员，附带按下标对齐的首次归属轮 |

五条 `joined*` 都用标准分页 `(offset, limit, reverse) → (列表, 真实总数)`。越界返回空数组与真实总数，`limit` 超剩余时按剩余返回。`reverse` 按当前存储顺序逆序遍历。集合用 swap-and-pop 删除，同一 `offset` 的返回内容可随写入变化，完整分页须固定同一区块。`isGroupMember` 读取跨行动归属计数是否为正，`joinedTokenAddressesByGroupIdByMemberId` 读取同步维护的社区集合。

GroupAction 的 `providerAttribution` 及上述两条归属反查转发独立 GroupMemberRelation 的读取接口。关系索引只由首次归属写入并永久保留，因此正序分页位置随追加保持稳定，逆序分页位置会随新增关系变化。首次归属以 `groupId + memberId` 跨社区和行动唯一定位，`providerId = groupId` 时列出首次上游为群主的成员。`groupIdsWithQuotaByProviderId` / `actionIdsWithQuotaByProviderIdByGroupId` 则读取当前可增删的额度集合。每个首次归属写入一条成员项，每个新的 `(providerId, groupId)` 组合再写一条链群项。归属名单按页读取，成员反查同时返回成员 ID、对齐的加入轮及真实总数。

加入/退出同步维护这些集合与归属计数，不依赖扫描事件；成员在全部社区、全部行动下对同一 `groupId` 的归属计数归零后 `isGroupMember` 才返回假，退出一个行动不影响其他关系。Provider-only 参与也计入归属。不存在会绕过 Executor 修改这些索引的公共强制清理入口。

## 链群与行动索引

`GroupManager` 的链群激活状态以 `tokenAddress + actionId + groupId` 为键，由 `activateGroup` / `deactivateGroup` 同步维护四组当前索引。它们与 `joined*` 同用标准分页 `(offset, limit, reverse) → (列表, totalCount)`。`offset` 越界返回空数组与真实总数，`limit` 超剩余按剩余返回。集合采用 swap-and-pop 删除，`reverse` 按当前存储顺序逆序遍历，完整分页须固定同一区块。

| 查询 | 语义 |
| --- | --- |
| `activeGroupIds(tokenAddress, actionId, offset, limit, reverse)` | 该行动当前激活的链群；`activateGroup` 加入、`deactivateGroup` 移除 |
| `actionIdsByGroupId(tokenAddress, groupId, offset, limit, reverse)` | 该社区内该链群当前激活的行动 |
| `actionIdsWithActiveGroups(tokenAddress, offset, limit, reverse)` | 该社区内至少有一个激活链群的行动，即上一条的社区级投影 |
| `tokenAddressesByGroupId(groupId, offset, limit, reverse)` | 该链群当前有激活行动的社区；链群在最后一个行动停用后退出该集合 |

`isGroupActive(tokenAddress, actionId, groupId)` 是 `activeGroupIds` 的成员判定，`hasActiveGroups(tokenAddress, groupId)` 是 `actionIdsByGroupId` 的存在性短路，都不另设计数入口。四组索引只反映**当前**激活状态，不保留停用历史；某轮验收集合与被结算对象一律读 `groupIdsByRound` / `memberIdsByGroupId` 的按轮历史，不看这里。Provider 额度与验证候选人的分页分别在 [参与资产](03-participation.md) 与 [验证候选人与当选](#验证候选人与当选) 中定义，分页签名同本节。

## Round 历史

**加入窗口从创建轮之后开始，并对之后每一轮都开放**：`join` 只写当前加入轮（`currentJoinRound()`），不校验「本轮是否等于创建轮」。Executor 直接以 `createdRound != 0` 判断行动存在，并在当前投票轮不大于创建轮时回滚 `JoinNotOpen`。因此同一个行动可以在多个轮次各自聚集一批参与，每轮的参与、验证与激励互不影响。

加入阶段每笔加入、追加、部分撤回及退出（含 Provider 额度来源的加入），都更新当轮参与记录。同一 Round 多次操作只保留该轮最终值，不新增多个版本；无人交互的 Round 继承最近历史，不逐轮复制或同步。同一批历史同时给出两条**按轮读取**：`groupIdsByRound(tokenAddress, round, actionId, offset, limit, reverse)` 是该轮有参与成员的链群，验证者据此逐个验证链群；`memberIdsByGroupId(tokenAddress, round, actionId, groupId, offset, limit, reverse)` 是该轮某链群的成员历史顺序。两者与 `joined*` 同用标准分页签名，越界返回空数组与真实总数。

`joinedActionIdsByGroupId` 反向查询链群在目标轮有成员参与的行动。首位成员加入时写入，最后一位成员退出时从当前加入轮移除。集合使用末项换位删除，当前轮的分页位置会随退出变动，`reverse` 按存储顺序反向读取。

加入结束后目标轮参与快照冻结。验证读取该轮链群及历史成员集合。链群取消激活仅更新当前激活状态，已结束轮次可继续验证和结算。历史成员集合支持用 `offset` 连续翻页，验证按同一顺序使用连续游标。

参与历史由 `GroupActionStorage.Layout` 中按 `tokenAddress + actionId + memberId` 保存的加入轮、链群、自有金额、Provider 金额历史，以及按 `tokenAddress + actionId + round` 保存的链群集合、成员集合和总参与量组成。Provider 余额另按 `memberId + providerId` 保存。各 `RoundHistory` 查询在指定轮没有写入时继承最近记录，退出通过当前轮的显式零值终止当前参与状态，历史轮记录继续保留。

## 验证候选人与当选

同一社区的同一行动中，候选人直接用成员身份 `verifierId` 定位。名单可跨轮延续。说明、名单、选票和当选结果以投票轮为键。质押记录 `stakeStartRound` 标记这笔质押担保责任的起始投票轮。值为零表示当前没有待结算的质押。即使配置的质押额为零，也要先结算这一条责任记录才能重新入列。函数、错误和事件的声明见 [IGroupActionVerify](../../src/interfaces/IGroupActionVerify.sol)。

### 入列、退出与质押结算

五个写入口先校验 `verifierId` 的当前 NFT 持有人，然后按下列顺序校验。MemberNFT 的 `ownerOf` 及代币交互错误按原样透传。

| 入口 | 鉴权后的校验顺序与行为 |
| --- | --- |
| `joinVerifierCandidate` | 当前投票轮已开始，说明不超过 1024 字节，行动已创建，身份在该社区有正治理权，旧质押已结清，本轮尚未得票。对应错误依次为 `RoundNotStarted`、`DescriptionTooLong`、`ActionNotCreated`、`ZeroVerifierGovPower`、`VerifierStakeUnsettled`、`VerifierCandidateHasVotes`。成功即锁定质押、入列，新说明从当轮起生效，并替换上一笔质押期间为当轮及之后安排的说明。 |
| `resumeVerifierCandidate` | 当前投票轮已开始，行动已创建，身份有正治理权，旧质押已结清，本轮已得票。对应错误依次为 `RoundNotStarted`、`ActionNotCreated`、`ZeroVerifierGovPower`、`VerifierStakeUnsettled`、`VerifierCandidateHasNoVotes`。成功即锁定新质押、入列，沿用该轮说明和票数，保留已经安排的说明更新。 |
| `updateVerifierCandidateNextRound` | 当前投票轮已开始，说明不超过 1024 字节，行动已创建，身份有正治理权，候选人在册，本次质押最近三次正式当选中没有已确认的失职。对应错误依次为 `RoundNotStarted`、`DescriptionTooLong`、`ActionNotCreated`、`ZeroVerifierGovPower`、`VerifierNotCandidate`、`VerifierOverdue`。说明从下一投票轮生效。与下一轮已安排或继承的说明相同则幂等返回。 |
| `exitVerifierCandidate` | 必须在册，否则回 `VerifierNotCandidate`。立即移出名单。已有票数、当选结果和质押继续有效。 |
| `withdrawVerifierStake` | 必须有待结算质押、已离开候选名单、当轮未领先、全部待验证责任已确定结果。对应错误依次为 `NoOutstandingVerifierStake`、`VerifierCandidateStillListed`、`VerifierLeadingCurrentRound`、`VerifierDutiesPending`。待履职错误返回其中最早的轮次。成功时扣罚并退回余款，清除质押起始轮。 |

退出、质押结算和重新入列可以在同一投票轮完成。已获票者使用恢复入口保留当轮说明。如果随后当选，本轮由新质押担保。候选人已退出但仍在本轮领先时，已有票可能使其最终当选。等到别人超过其票数，或最终当选责任有了结果，才能结合其他未结责任判断是否可以取回质押。

`requiredVerifierStake` 返回行动创建时固定的质押额。`verifierStake` 返回本次结算前的毛额。`verifierStakeWithdrawalStatus` 与取回交易共用检查，返回能否取回、首个阻塞原因、质押起始轮、升序排列的待履职轮次和失职轮次，以及目前确认的扣罚与扣罚后余款。本轮领先属于单独的阻塞原因。轮次数组只列本次质押覆盖的正式当选轮次。

扣罚金额为 `floor(stakeAmount × verifierPunishmentRatio × 失职次数 / (3 × 1e18))`。取回交易在销毁扣罚额和退回余款的同时从锁定总额中移除整笔质押。`VerifierStakeWithdrawn` 记录质押起始轮、实际退款、实际销毁和失职轮次。非零质押存入时发 `VerifierStakeDeposited`。入列、恢复、修改说明和退出各有独立事件。新质押只覆盖从新的起始轮开始的当选。此前结清的记录仍可查阅。

`totalVerifierStakeByRound` 和 `totalVerifierStakeByRoundByVerifierId` 分别按来源社区和身份聚合仍锁定的毛额。快照键是来源加入轮 `phase - 1`。退出和失职后，质押仍计入总额直至取回成功。加入轮结束后快照冻结。这些金额与链群激活质押分账，供 [GroupService 的参与查询](06-service-executor.md) 读取。

### 计票与履职结果

指定票使用 `abi.encode(verifierId)`。Core Vote 是回调调用者，并传入当前投票轮。空数据只计行动票。非空数据必须恰为 32 字节，否则回滚 `InvalidVoteDataLength`。然后依次检查在册和本次质押覆盖的最近三次正式当选结果，分别以 `VerifierNotCandidate` 或 `VerifierOverdue` 拒收。待履职轮次仍可继续接票。核验通过后，零票回调结束，正数票累加到该轮该身份的票数和投票人记录，并发 `VerifierVoteRecorded`。

每轮至多一位当选验证者。票数严格超过当前领先者时替换领先者，平票保留原领先者。投票结束即确定结果。每名验证者的当选数组尾部可暂存当前领先轮，换人时改写该尾项，历史查询与扣罚只取已结束投票的轮次。退出和恢复都保留此前票数，验证授权按当轮当选的身份决定。

- 第 `R+1` 阶段是第 `R` 轮的加入期，已当选者有待履职责任。
- 从第 `R+2` 阶段起，如果冻结后的参与名单为空，结果为 `NotRequired`。有参与且全部验证完成时为 `Completed`，所有成员得零分也属于完成。有参与且尚未全部验证时继续待履职。
- 第 `R+3` 阶段起，有参与且尚未全部验证的当选轮为 `Failed`。在同一笔质押下，第四次当选最早发生在第一次当选的验证期限结束后。接票检查会在添加这次当选前发现失职，因此最近三次覆盖所有未决或未结算的失职轮次。已当选的后续任务仍可在各自验证阶段完成。

### 查询口径

| 查询 | 返回口径 |
| --- | --- |
| `verifierCandidateIdsByRound` | 当前投票轮为实时名单，历史轮为轮末名单。查看未来轮时继承当前名单，实际名单随入列、退出变化。删除用末位补位，`reverse` 仅反转存储顺序。翻阅实时名单应固定区块。 |
| `verifierCandidateByRound` | 给定身份在该轮是否在册，以及该轮生效的说明。曾得票的退出者仍返回说明。给定身份未在册且零票时返回 `false` 和空串。未来轮可用于预览已安排的说明。 |
| `votedVerifierIdsByRound`、`voteAmountsByVerifierIds` | 得过正数票的身份按首次得票顺序列出，包括已退出的身份。按 ID 批量查票数时按输入下标对齐，无票返回零。 |
| `voterIdsByVerifierId` | 按首次投票顺序列出给某候选人投票的身份，及每个投票者的该轮累计票数。同一投票者只出现一次。 |
| `verifierElectionByRound` | 返回身份、票数与结果。当前投票轮状态为 `Voting`，身份是领先者，无领先者时为零。轮零、未来轮或历史轮无人当选时为 `NoWinner`。历史轮有当选者时返回 `Pending`、`Completed`、`NotRequired` 或 `Failed`，随履职推进更新。 |
| `electedRoundsByVerifierId` | 已结束投票的全部当选轮次，包含已结清的旧质押记录。 |

分页使用 `(offset, limit, reverse)`，返回定长元素和真实总数。`limit = 0` 可只取总数，越界返回空页。得票者和投票者的集合只追加，`reverse` 分别按首次得票和首次投票顺序倒序读取。历史当选轮次按升序排列。

### 评分与验证后续

`submitOriginScores` 只作用于当前验证轮（不收 `round` 入参）。校验顺序为鉴权、批级参数、逐元素参数、当选者、验证状态。空数组回滚 `OriginScoresEmpty()`，单批超过 100 项回滚 `VerificationBatchTooLarge(count, 100)`。逐项原始分超过 100 时回滚 `ScoreLimitExceeded(index, score, 100)`，随后校验当轮当选者，失败回滚 `VerifierNotElected(verifierId, round)`。最后检查链群完成游标及 `startIndex`、`count` 与该链群历史成员数。已完成回滚 `GroupVerificationAlreadyComplete(groupId, round)`，`startIndex` 与当前已验证数不等回滚 `StartIndexMismatch(expected, actual)`，越界回滚 `ScoreCountExceeded(startIndex, count, maxCount)`。全部校验成功才计分，同一成员记录只消费一次。

未验证的分数查询返回 `(0, false)`，已验证零分返回 `(0, true)`。提交成功后发出 `OriginScoresSubmitted`，携带本批原始分数组、该轮跨链群后置累计 `totalFinalScore`、`verifiedGroupCount`、整轮 `roundVerified` 与本链群 `groupVerified`。该链群 `verifiedMemberCount` 追平该轮成员数时，`groupVerified` 为真。

存储记「扣分」而非原始分：已验证成员仅当原始分低于 100 时写一次 `100 − 原始分`，满分不写扣分槽；「已验证」不占单独存储位，由成员在目标轮链群集合中的位置是否早于该链群已验证游标推导。目标轮集合快照冻结后，已验证游标前缀与实际计分集合保持一致。查询接口仍按 `(score, verified)` 返回，读路径按轮读取链群归属、已验证游标、集合定位与扣分值。每组的轮级累计量用累加器，不按成员二次写。原始分上限 100 由 `ScoreLimitExceeded(index, score, 100)` 在写入前显式校验。

当轮当选验证者提交评分，NFT 转移后由新持有人续验。整项行动验完之前，`generatedActionReward` 和 `generatedActionRewardByGroupId` 返回零。最后一批完成全行动验证时，总分和 Proposal 激励均为正才登记该行动。行动激励和链群切片查询使用登记时记录的 Proposal 激励。`totalGeneratedActionReward` 返回社区当轮的行动激励总额，`totalGeneratedActionRewardByVerifierId` 返回其中由指定验证者完成验证的行动激励总额。`actionIdsWithGeneratedActionReward` 按指定社区和轮次分页列出已登记的行动，默认按验证完成的先后顺序排列。达标但没有可分配验证结果的 Proposal 激励继续预留。未达标份额由 Core 的逐项销毁入口处理。

合约在评分交易内，以被验证轮加入期结束时的同群首次归属为准，按行动配置归集各层 Provider 得分。**每层计入量 = min(行动者该轮参与量，该层 Provider 该轮自费参与量) × 原始评分**，差额记入链群 owner 的同一层得分槽；各层独立计算，不跨层传递。该层 Provider 在被验证轮不属于本链群时，该层计入量为零、全额归链群 owner。遇到缺失归属、重复身份、链群 owner 或超出配置深度时，从该层起归链群 owner。`providerScoreAtLayer` 查询单层得分，直接 Provider 对应索引 `0`。`providerGeneratedActionRewardsByGroupId` 返回该行动配置的深度和指定 Provider 的各层归属激励，数组固定覆盖 `MAX_PROVIDER_LAYERS`，与 `providerGeneratedActionRewardByGroupIdByLayer` 逐项一致。传入 `providerId = groupId` 可查群主。行动尚未产生激励时，各项金额为零。`totalGeneratedActionRewardByGroupId` 只返回指定链群的整轮行动激励总额。`totalProviderGeneratedActionRewardsByGroupId` 返回某 Provider 在链群内的整轮各层归属，`totalProviderGeneratedActionRewardByGroupIdByLayer` 返回其中指定层的金额。`totalGeneratedActionRewardByProviderIdByLayer` 汇总来源社区的单层归属。单层查询的 `layer` 放在最后。`providerIdsWithPositiveScoreByActionIdByGroupId` 提供跨层去重的分页；分页只保证集合内容，**不承诺 Provider 的先后顺序**（登记顺序取决于批次划分，同一轮拆批不同会得到不同顺序）。 [Service Executor](06-service-executor.md#provider-激励)

单行动和整轮均可传入 `layers` 按需读取，分别使用 `providerGeneratedActionRewardsByGroupIdByLayers` 和 `totalProviderGeneratedActionRewardsByGroupIdByLayers`。结果按入参顺序返回，重复层号返回重复结果，空数组返回空结果。达到或超过 `MAX_PROVIDER_LAYERS` 的层号返回零。

常规铸造直接读取来源行动激励。若汇总使领取交易超出单笔 gas 限制，验证期结束后任何人均可调用 `prepareGeneratedGroupActionRewardStats`。校验先读取当前可铸造轮，尚无铸造轮时回滚 `RoundNotStarted`，请求超过当前可铸造轮时回滚 `RoundAfterMintWindow`。调用从指定 Provider 的上次进度开始，在本群当轮完成评分、总分大于零的行动列表内最多扫描 `maxActions` 项。已领取的行动也计入扫描条数，尚未产生行动激励的条目贡献为零。每笔返回 `processedActionCount` 和 `totalActionCount`，分别是该 Provider 的累计处理数和链群候选行动总数。传 `0` 或已完成时只返回进度。推进时合约汇总链群切片和指定 Provider 的各层归属，并发出 `GroupActionRewardStatsPrepared`。链群总额的游标取各 Provider 进度的最大值，汇总结果可供多个服务提案复用。

整轮查询可以使用已汇总前缀并计算剩余行动。外部 Provider 的来源索引更短时，可从其来源索引读取完整结果。客户端可用 `eth_call` 查询进度或模拟推进。需要写入汇总时提交交易。[Core 推举](https://github.com/LOVE20BSC/core/blob/main/docs/specs/05-submit.md)

**验证者信任模型**。原始分由验证者判断，合约约束分数范围及连续提交进度。押金担保按时完成验证，扣罚根据已确认的失职轮次计算。评分权限固定给当轮当选身份。验证者失联或所有评分均为零时，本轮行动激励保持未结算。社区可以在后续选举前查阅 `OriginScoresSubmitted` 等历史记录，判断验证者的表现。

## 行动激励

公共验证者按同一规则记录原始分和最终分。每条冻结成员记录只计入一次，不允许对同一份参与量重复评分。

```text
finalScore(memberId) = participationAmount(memberId) * originScore(memberId)
totalFinalScore = sum(finalScore across all groups)
memberReward(memberId) = floor(proposalReward * finalScore(memberId) / totalFinalScore)
```

所有 Group 使用同一原始得分和最终得分规则；按目标 Round 已确认参与数据汇总全行动的 `totalFinalScore` 后直接分配。`totalFinalScore` 为零时不除零，行动激励为零；链群 owner 的聚合份额由其成员最终激励之和得到，不在 Group 内再次按比例分配。成员结算无可分配量时按成因三分：成员侧最终验证得分为零（仅已验证轮可达）回滚 `ZeroFinalScore(tokenAddress, actionId, memberId)`；轮级「未完成验证 / `totalFinalScore` 为零 / 行动激励为零」回滚 `MemberRewardPoolEmpty(tokenAddress, round)`（未验证轮先判此项，即使成员有票也回此项）；分子非零但逐项取整为零回滚 `MemberRewardRoundedToZero(tokenAddress, round, memberId)`。三者都不置位已结算、不发事件，验证完成后可重试。

Executor 先按 [统一铸造链路](07-minting.md#铸造链路) 取得整笔激励，再内部分配。

## 实现约束

- RoundHistory 用当前轮的显式零值记录退出，保留此前的按轮历史。
- 每项行动每轮至多一位验证者。选举在投票结束时以当时的领先者确定结果。最终当选者决定该轮的评分权限。
- 链群身份不存在的错误落点：链群管理路径回滚 `GroupNotExist(groupId)`；`join`、`addProviderQuota`、`removeProviderQuota` 的链群参数先分校——`groupId == 0` 回滚 `ZeroGroupId()`，非零但不存在回滚 `GroupNotExist(groupId)`。链群未激活的错误落点：`deactivateGroup`、`setGroupConfig`、`join`、`addProviderQuota` 回滚 `GroupNotActive(groupId)`。验证路径不检查链群当前激活状态。
- 行动存在性判定（`createdRound == 0`）在候选人入列、恢复、编辑与成员结算的第一段守卫中回滚 `ActionNotCreated(tokenAddress, actionId)`；成员结算的第二段仍按轮次判，`round < createdRound` 归 `RoundBeforeActionCreated(round, createdRound)`（见[铸造](07-minting.md#铸造链路)的错误表）。`GroupManager.activateGroup` 本身不读取 GroupAction 创建状态，创建状态在 `onGroupActivated` 回调边界由 `GroupActionManager` 校验，不存在时回滚 `GroupNotCreated(tokenAddress, actionId)`。
- Provider 额度的授予、调整与枚举见 [共同模型](03-participation.md#provider-额度接口)；额度授予即存入合约，`join` 只按使用量消耗可用额度（授权额度只由 Provider 动作变动）、不再转移代币；划转量由 `ProviderQuotaAdded`/`ProviderQuotaRemoved` 逐成员发出，`withdrawProviderQuota` 按链群撤回未使用额度（可部分）并发 `ProviderQuotaRemoved`，成员参与量不变；`removeProviderQuota` 收回整笔授权：已投入部分同额减少参与量并发 `GroupActionWithdrawn`，授权额度清零（`ProviderQuotaRemoved.quotaTotal = 0`）。
- 三个协议级上界是**编译期常量**，不进构造函数、不设 getter：原始分上限 100（`ScoreLimitExceeded(index, score, 100)`）、单个验证批次项数上限 100（`VerificationBatchTooLarge(count, 100)`）、描述字段 1024 字节（`DescriptionTooLong(length, 1024)`）。它们对所有部署、所有社区、所有行动一致，属协议语义的一部分；本协议没有管理员身份（构造函数不保存部署者、不授予特权），做成配置项同样写入即不可改，只会增加部署参数与错配面。
- 参与代币量只由 `GroupActionJoined` 与 `GroupActionWithdrawn` 记录（Provider 额度恢复另发 `ProviderQuotaRestored`）：`GroupActionJoined` 带 `amount`、来源键 `providerId` 与 `verificationValues`；`GroupActionWithdrawn` 自有撤回为 `providerId = 0`，Provider 撤回带其 `providerId`；`GroupActionExited` 带 `groupId`、不带金额。
- GroupManager 的 `GroupActivated` / `GroupDeactivated` 与 GroupAction 的 `GroupActivated` / `GroupConfigChanged` 都使用**投票轮**（`IPhase.currentPhase()`，与 `descriptionByRound` 的快照键同轴）。激活交易中，GroupAction Executor 的 `onGroupActivated` 回调先发出带 `stakeAmount`、四项初始链群配置及 `description` 的 `GroupActivated`，回调成功后 GroupManager 发出带 `stakeAmount` 和 `data` 的 `GroupActivated`。`setGroupConfig` 发 `GroupConfigChanged`，按新组→旧组携带配置和描述。停用退款成功后 GroupManager 发 `GroupDeactivated`。`groupActivation` 返回当前激活状态、激活轮、停用轮及授权 Executor，重新激活时停用轮重置为 0。见[事件规范 §7.2](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/event-standards.md#72-action)。
- Provider 额度写批量例外仅覆盖 `addProviderQuota` / `removeProviderQuota`。这两个授权外层入口保留调用方自定的批次大小，不设协议固定上限。批次列表和交易 gas 预算由调用者决定，任一项失败时整笔交易回滚，调用者可缩小输入后重试。该批次长度不会成为第三方必须完整遍历或完成的后续流程。额度事件和 `removeProviderQuota` 的逐项写账、汇总退款及真实归零退出顺序见[共同模型](03-participation.md#provider-额度接口)，这不属于[事件规范 §4.4](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/event-standards.md#44-正常退出与仓位生命周期)的退出四步。
- 代币划转按资金类别各自留痕：参与量走 `GroupActionJoined`/`GroupActionWithdrawn`，Provider 额度恢复走 `ProviderQuotaRestored`，链群激活质押走 `GroupActivated`/`GroupDeactivated`，验证者押金走 `VerifierStakeDeposited`/`VerifierStakeWithdrawn`；状态类事件不带金额。
- `submitOriginScores` 与 `setGroupConfig` 的包装入口采用无锁实现，依赖交互为 Phase、Stake、MemberNFT 和参与代币的只读调用。评分完成时记录该轮 `generatedActionReward`，奖励铸造在成员成功领取时完成。资金领取、参与资产操作和验证者质押写入口使用 `nonReentrant`。[服务 Executor](06-service-executor.md)
- 链群的 `minGovRatio == 0` 时跳过激活治理比例检查。配置了治理下限且社区总治理权为零时，激活回滚 `ZeroTotalGovPower`。
- 退出与退款视图职责见[共同模型](03-participation.md#撤回与退出)和[事件规范 §4.4](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/event-standards.md#44-正常退出与仓位生命周期)。混合来源 `exit` 的自有退款回调仍读到尚未恢复的 Provider 余额，两条参与分页与群归属计数继续保留。每个 Provider 来源只更新自身余额并发 `ProviderQuotaRestored`，逐来源恢复不改索引。全部来源恢复后如该行动与成员归零，移除其当前索引项并更新群归属计数，其他行动或社区关系不变，最后发 `GroupActionExited`。仅自有且归零时，退款外呼前完成上述索引与关系更新。Provider-only 不触发退款回调。普通自有 `withdraw` 每笔发一条金额事件，该行动与成员归零时再发退出事件。
- **库内 modifier 的 `self` 形参**：`GroupActionJoin` / `GroupActionVerify` / `GroupActionManager` 的 `onlyMemberOwner`/`onlyGroupOwner` 保留了 `Layout storage self` 形参但未读取，目的是与库函数调用形状一致；登记为已接受写法，不加 `unused` 标记、不改签名。
- **库内回调不判调用者**：`GroupActionVerify.onProposalVoted`（及库内同类回调）不检查 `msg.sender`，由 Executor 包装函数先判投票回调来自 Vote——库函数假定调用方已鉴权。两者的组合才构成完整校验。
- **两个轮次空间并存**。投票轮取当前阶段，票数、当选和名册以此为键。当前验证轮取 `phase - 2`，`submitOriginScores` 对该轮的当选者鉴权。
- **`MemberOwner.ownerOrZero` 的吞错范围**：只捕获 `ERC721NonexistentToken` 并返回零地址，其他错误原样冒泡。不要把它当作「吞掉所有 `ownerOf` 失败」的封装；新增调用方须按这一范围理解返回值。

## 入口与鉴权主体（库内实现）

本 Executor 的写鉴权大多定义在被 `delegatecall` 的业务库里（dev-standards §5.5 第三类位置）。按「入口 → 鉴权主体」列出映射，`check_caller_auth.py` 负责 modifier 形状与「库内 modifier 必须被入口使用」的门禁，本表负责主体语义：

| 入口 | 鉴权主体 | 定义位置 | 调用方附加 |
| --- | --- | --- | --- |
| `join`、`withdraw`、`exit` | `memberId` 当前持有人 | `GroupActionJoin.onlyMemberOwner` | `join`/`withdraw`/`exit` 均 `nonReentrant` |
| `addProviderQuota`、`removeProviderQuota`、`withdrawProviderQuota` | `providerId` 当前持有人 | `GroupActionJoin.onlyMemberOwner` | 全部 `nonReentrant` |
| `activateGroup`、`deactivateGroup` | `groupId` 当前持有人 | 独立 `GroupManager.onlyGroupOwner` | 均在 GroupManager 上 `nonReentrant`；Executor 只接收 `onGroupActivated` / `onGroupDeactivated` 回调 |
| `setGroupConfig` | `groupId` 当前持有人 | `GroupActionManager.onlyGroupOwner` | GroupActionExecutor 包装入口无锁，业务库只读调用 MemberNFT、Phase、GroupManager |
| `joinVerifierCandidate`、`resumeVerifierCandidate`、`updateVerifierCandidateNextRound`、`exitVerifierCandidate`、`withdrawVerifierStake` | `verifierId` 当前持有人 | `GroupActionVerify.onlyMemberOwner` | 均为 `nonReentrant` |
| `submitOriginScores` | `verifierId` 当前持有人 | `GroupActionVerify.onlyMemberOwner` | 依赖均为只读调用 |
| `onProposalCreated` / `onProposalSubmitted` / `onProposalVoted` | Submit / Vote | Executor 包装函数的回调鉴权 | 库内不重复判定 |
| `mintMemberReward`、`mintMemberRewards` | `memberId` 当前持有人 | `ExecutorBase.onlyMemberOwner` | 基座入口使用 `nonReentrant`，成员结算交由 `GroupActionRewards` |

`groupId`、`providerId`、`verifierId` 都是某个成员 NFT 的 `memberId`，因此四个主体的判据相同（`ownerOf == msg.sender`），区别只在「用哪个 id 做定位键」：权益分别计算、互不抵扣。

## 存储与执行模块

`GroupActionExecutor` 自身声明一个 `GroupActionStorage.Layout`，行动配置、参与账本、验证状态、候选人押金和奖励统计都保存在该 Executor 的存储上下文中。`GroupActionManager`、`GroupActionJoin`、`GroupActionVerify` 和 `GroupActionRewards` 是执行模块，分别负责配置与查询、参与与额度、验证与候选人、奖励结算。它们不拥有独立的持久化合约状态。

`GroupManager` 与 `GroupMemberRelation` 的状态独立于 `GroupActionStorage.Layout`。GroupManager 只保存链群激活记录、当前激活索引、激活押金和按加入轮的押金历史。GroupMemberRelation 只保存永久首次关系与反向索引。GroupActionExecutor 通过固定地址读取或调用这两个合约，并不会把它们的状态复制到自身 Layout。GroupServiceExecutor 另有自己的 `GroupServiceStorage.Layout`。

部署脚本按 `LpExecutor(MINT_ADDRESS)`、`GroupManager(MINT_ADDRESS)`、`GroupMemberRelation(GROUP_MANAGER_ADDRESS)`、`GroupActionExecutor(MINT_ADDRESS, GROUP_MANAGER_ADDRESS, GROUP_MEMBER_RELATION_ADDRESS)`、`GroupServiceExecutor(GROUP_ACTION_EXECUTOR_ADDRESS)` 的顺序部署。GroupAction 与 GroupService 的业务库由部署脚本链接，地址和 ABI 以 [`script/deploy/README.md`](../../script/deploy/README.md) 与 [`src/interfaces/`](../../src/interfaces) 为准。构造函数中的依赖地址均为 immutable，部署后没有初始化或改绑入口。

## 状态口径

**承重字段**（破坏后不报错，只让账本失去自证能力；按 `dev-standards §5.3` 以规格承载，不在源码加注释）：

- `roundVerified`：`OriginScoresSubmitted` 的重复提交判定与「本轮已验证」的唯一来源；置位后不可回退。
- `groupIdsByRound` / `verifiedMemberCountByGroupId`：验证轮的链群与行动计数对照表；一侧漏写会让验证游标与结算名册不一致。
- `slotHistory` / `indexPlusOneHistory`：参与成员集合的轮次继承锚点；`indexPlusOne` 用 `0` 表示「该槽未被写过」，写 `0` 与未写不可区分。

**创建轮单一来源**：`createdRound` 由 GroupAction Executor 的创建回调写入共享 Layout，Manager、Join 与 Verify 模块读取同一条记录。行动存在、加入窗口和结算下界都由它校验。

**`joinTokenAddress` 校验**：`joinTokenAddress` 必须是合约。`totalSupply()` 调用回滚时报告 `InvalidJoinTokenAddress(joinTokenAddress)`。调用成功但返回值无法按 `uint256` 进行 ABI 解码时在解码阶段回滚，不承诺统一转为该错误。错误声明在 `IGroupActionExecutorErrors`。

成员鉴权直接调用 `MemberNFT.ownerOf(memberId)`，不存在的身份及其他读取失败按原错误回滚。链群鉴权通过 `MemberOwner.ownerOrZero` 读取持有人，仅将 `ERC721NonexistentToken` 转为零地址。调用方对零地址回滚 `GroupNotExist(groupId)`，存在但持有人与调用者不同则回滚 `NotGroupOwner(groupId)`。其他依赖错误原样透传。

**验证面**：验证值按 schema 位置绑定，链下必须保序；`joinedRound` 是当前段起点，退出后重新加入会覆写；归属计数是裸计数，成对性只由三个写点的组合保证；`removeProviderQuota` 与 `withdrawProviderQuota` 批量语义不对称，重复 `memberId` 整批回滚；`_restoreProviders` 先物化 `values()` 快照再删元素，遍历安全。

**候选人与履职**。退列或取回质押后，当轮获票和投票人仍按 `verifierId` 查询。已完成验证以 `roundVerified` 为准。候选名单、轮次当选结果与本次质押的履职范围分别可读。

**配置面**：`setGroupConfig` 即时生效，不按轮历史；`activatedRound` / `deactivatedRound` 由 GroupManager 记录并通过 `groupActivation` 返回，二者使用投票轮，描述快照也按投票轮记录。三个质押计数器维度不同（自身投入 / Provider 额度 / 可用额度），不可互相换算；验证者当选键与当选历史只由投票回调维护，投票结束后不再变化，没有独立的锁定/冻结入口。

GroupAction 的 `memberReward` 返回待铸造金额、已铸造金额和 `MemberRewardStatus`。成员激励按最终得分分配，`MemberRewardMinted.burnAmount` 恒为 `0`。验证者失职时的押金扣罚通过独立的质押结算流程执行。

早期错误审查的基线与处置记录保存在 [Matt-Gov 历史审查档案](https://github.com/LOVE20BSC/matt-gov/tree/main/review/action-error-review-2026-11)。
