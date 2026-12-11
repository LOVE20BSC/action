# GroupService Executor

服务 Proposal 的代币为 `serviceTokenAddress`，面向整个 `actionTokenAddress` 社区的 GroupAction，不绑定单个源 actionId。两者必须相同，或服务代币是行动代币的直接父币；其他关系在创建时拒绝。服务 Proposal 绑定本 Executor，其 Proposal ID 在 Action 层统一以 `serviceActionId` 称呼（Action ID 别名）。

阶段和源行动查询见 [服务验证复用](02-phase-model.md#服务验证复用)。GroupService 直接读取来源社区的当轮总激励与验证者权重。这两个量由 GroupAction 在完成各行动最后一批评分时累加。服务 Proposal 的预算来自 Core 的单项提案激励。

服务自身的创建配置、二次分配快照与结算账本保存在 `GroupServiceStorage.Layout` 中，来源行动激励及质押历史通过固定绑定的 GroupAction Executor 和 GroupManager 读取。

## 权重

| 符号 | 含义 |
| --- | --- |
| `A[a]` | 源 GroupAction a 的行动分配总额，即 `generatedActionReward` 返回的 proposalReward；按链群切片 floor 后其和不超过 `A[a]` |
| `r` / `publicVerifierRatio` | 服务 Proposal 绑定的公共验证者比例，`1e18` 精度，取值严格位于 `(0, 1e18)`；各源行动统一取该值（不再由验证者在申请时自报） |
| `p[tier]` / `providerIncentiveRatios[tier]` | 服务 Proposal 绑定的第 tier 层 Provider 比例，精度 `1e18`，最多 `MAX_PROVIDER_LAYERS` 项，各项允许为零且合计最多 `1e18` |
| `totalGroupActionReward` | `actionTokenAddress` 社区本轮全部 GroupAction 的 `A[a]` 之和，即本服务轮次的分母 |
| `publicVerifierId[a]` | 行动 a 在目标轮当选的验证者 verifierId |
| `m` | 结算主体 memberId；作为链群 owner 时也是 groupId |
| `groupReward(a, m)` | Group m 在行动 a 的激励切片，按链群得分占比从 `A[a]` 向下取整 |
| `groupTotalSourceReward(m)` | Group m 本轮已登记产出行动的激励之和，由 `totalGeneratedActionRewardByGroupId` 返回 |
| `providerSourceReward(tier, a, m, pid)` | Provider `pid` 在行动 a、链群 m 的该层归属激励，由 GroupAction 按该层验证得分计算 |
| `serviceReward` | 本服务 Proposal 的整笔激励 |
| `distributableServiceReward(m)` | 治理封顶后，链群 `m` 在本服务可用于分账的整轮激励 |

```text
A[a] = generatedActionReward(actionTokenAddress, round, a)                 // 该行动自身的行动激励
D    = Σ_a A[a]                                                          // 验证完成时累计

verifierWeightNumerator(m) = Σ_{a: verifier(actionTokenAddress, round, a) == m} A[a]
groupWeightNumerator(m)    = Σ_{a: A[a] > 0} groupReward(a, m) = groupTotalSourceReward(m)

theoreticalVerifierReward(m) = mulDiv(serviceReward, r * verifierWeightNumerator(m), D * 1e18)
serviceRewardBeforeCap(m)    = mulDiv(serviceReward, (1e18 - r) * groupWeightNumerator(m), D * 1e18)
```

每个 GroupAction 在所有参与链群完成评分、且总分与来源激励均为正时，将 `A[a]` 计入来源社区的轮次总额与该轮当选验证者的权重。投票已在验证前结束，Core 的奖池自首票预留，单项激励在该轮关闭后固定。`totalGroupActionReward` 直接读取 `totalGeneratedActionReward`。验证者权重读取 `totalGeneratedActionRewardByVerifierId`，服务行动在结算时应用自己的 `publicVerifierRatio`。

服务优先读取 `totalSourceRewardByGroupId` 中已记录的本群来源总额，否则调用 GroupAction 的 `totalGeneratedActionRewardByGroupId`。单项链群切片为 `groupReward(a, m) = floor(A[a] × finalScore(a, m) ÷ totalFinalScore(a))`，无正分时为零。所有链群切片之和至多为 `D`，逐项舍入产生的剩余份额留在服务合约。

服务从各群的可分配激励算出实际有预算的层。群主归属金额通过通用 Provider 查询另行读取，传 `providerId = groupId`。只有一层有预算时用 `totalProviderGeneratedActionRewardByGroupIdByLayer`，多层有预算时用 `totalProviderGeneratedActionRewardsByGroupIdByLayers`。返回金额按各层归属占本群来源总额的比例分账。

父币服务使用父币 Proposal 预算，并以子币的总额和权重计算分配比例。来源权重与用于计算治理上限的治理权都取该轮验证阶段。

完整 ABI 见 [`IGroupServiceExecutor.sol`](../../src/interfaces/IGroupServiceExecutor.sol)（继承 [`IGroupPartners.sol`](../../src/interfaces/IGroupPartners.sol) 的二次分配配置面）。

Submit 的内层创建数据传 `abi.encode(GroupServiceCreationParams(...))`。`providerIncentiveRatios` 依次对应直接 Provider 和逐层上游 Provider，允许空数组和零比例。`govRatioMultiplier` 可取任意 `uint256` 值，投票数据传 `0x`。`ServiceActionCreated` 记录完整配置。[合约接口](../../src/interfaces/IGroupServiceExecutor.sol)

创建回调按以下顺序校验。

1. 调用方必须是 Submit，失败回滚 `NotSubmit`。已创建的服务回滚 `AlreadyCreated`。
2. 内层数据少于 192 字节时回滚 `InvalidCreationDataLength`，第二个字段给出最小长度。长度达标后由 ABI 解码器校验动态数组偏移、长度和地址编码，解码失败直接回滚。
3. 来源代币为零地址时回滚 `ZeroActionTokenAddress`。公共验证者比例超出 `(0, 1e18)` 时回滚 `InvalidRatioForPublicVerifier`。
4. 配置层数超过 `MAX_PROVIDER_LAYERS` 时回滚 `TooManyProviderIncentiveRatios`。单层比例超过 `1e18` 时回滚 `ProviderIncentiveRatioExceeded`，各层合计超过 `1e18` 时回滚 `TotalProviderIncentiveRatioExceeded`。
5. 来源代币须等于服务代币，或以服务代币为直接父币，否则回滚 `ActionTokenParentMismatch`。读取 Launch 父币或 Phase 当前轮次时，依赖的回滚原样传出。

构造函数为 `GroupServiceExecutor(address groupActionExecutorAddress)`。ExecutorBase 从该 GroupAction Executor 的 `MINT_ADDRESS()` 派生 Core 绑定，GroupService 另从该 Executor 读取 `GROUP_MANAGER_ADDRESS()`，从 Stake 读取 `LAUNCH_ADDRESS()`。依赖地址在构造时固定。部署绑定与核验见 [Action 组件与依赖](00-components.md#构造函数与固定绑定)。

链群 owner、公共验证者、Provider 和合伙人的资格与权重由来源 GroupAction 在目标轮的参与、验证及服务二次分配配置形成。完成来源验证并进入服务可结算阶段后，各 MemberNFT 当前持有人可直接通过成员汇总、单角色或批量领取入口结算，无须独立登记服务成员。

### 参与查询

三个内置 Executor 共享 [`IActionParticipation.sol`](../../src/interfaces/IActionParticipation.sol) 中 `IActionParticipationView` 声明的 `joinedAmountByActionId`、`joinedAmountByMemberId` 与 `joinTokenAddress` 三项只读能力。`IActionParticipation` 继承该视图并增加 `exit`，完整接口由 LP 与 GroupAction 实现。GroupService 只实现共享只读视图，没有服务参与写入。三个查询以服务的 `serviceTokenAddress + serviceActionId` 定位服务 Proposal，`serviceActionId` 不选择单个底层来源 GroupAction。

`joinedAmountByActionId` 返回共享 GroupManager 在来源社区托管的激活质押总额与绑定 GroupAction Executor 在该社区托管的验证候选人质押总额之和，读取指定来源加入轮的快照。`joinedAmountByMemberId` 返回同一总量中归属于指定 `memberId` 的部分。共享 GroupManager 的社区级统计覆盖它管理的全部行动类型。作为链群 owner 时，用于匹配激活质押的身份键是 `groupId`。作为验证者时，用于匹配候选人质押的身份键是 `verifierId`。`groupId` 与 `verifierId` 都是 MemberNFT 的 `memberId`。同一 MemberNFT 同时拥有两种角色或涉及多个来源行动时，各笔实际锁定金额相加。

两类锁定资金都使用来源社区代币，也就是服务的 `actionTokenAddress`。`joinTokenAddress` 返回该社区代币。当服务代币是来源社区代币的直接父币时，两者不同。它不是来源 GroupAction 的成员参与资产，后者可能使用 LP token 等其他代币。来源资产须以来源社区 `tokenAddress` 和来源 `actionId` 调用 `GroupActionExecutor.joinTokenAddress` 查询，服务行动 ID 不能代替来源行动 ID。

两个金额按来源加入轮读取，轮次等于 `phase - 1`。查询当前来源加入轮时反映最新锁定余额，查询过去轮次时返回该轮结束时快照。来源端 `totalActivationStakeByRound`、`activationStakeByGroupIdByRound`、`totalVerifierStakeByRound` 与 `totalVerifierStakeByRoundByVerifierId` 都按同一轮次键保存记录。

候选人质押按取回前锁定的全额计入。退出候选名单或逾期失职后，质押继续计入。取回成功时，从当前 `phase - 1` 轮的读数移除整笔金额，包括销毁的部分。取回失败时，各轮继续保留原有金额。历史轮保留轮末快照。

这些查询只表示来源社区的锁定质押参与量，不创建服务成员、服务加入或服务退出状态。它们不改变 Group Chat 参与资格、角色奖励资格、候选人与投票归档、验证结果或既有惩罚与奖励结算。

[组织验收](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/acceptance.md#groupservice-结算) 按「服务预算 → 轮级来源分母 → 角色权重 → 取整」的顺序判断：服务 Proposal 激励为零、轮次未完成验证或来源分母为零时先回滚 `MemberRewardPoolEmpty(tokenAddress, round)`；分母非零而该成员没有任何角色权重时回滚 `ZeroRewardWeight(tokenAddress, actionId, memberId)`；有权重和预算但结算额取整为零时回滚 `MemberRewardRoundedToZero(tokenAddress, round, memberId)`。无效请求不会提前触发整笔提案奖励铸造。

## 治理上限

治理上限作用于链群分到的服务激励。公共验证者使用单独的服务份额。链群内的 Provider、合伙人和群主从封顶后的金额分账，超限金额在群主结算时销毁。

```text
W(m)   = (1e18 - r) * groupWeightNumerator(m)                            // 不提前取整
govPhase    = round + 2
communityGovPower = totalGovPower(actionTokenAddress, govPhase)
govRatio(m) = communityGovPower == 0 ? 0 : mulDiv(govPower(actionTokenAddress, govPhase, m), 1e18, communityGovPower)
cap(m)      = multiplier == 0 ? 上限关闭 : mulDiv(govRatio(m), multiplier, 1e18)

distributableServiceReward(m) = (multiplier == 0 || cap(m) >= ceilDiv(W(m), D))
    ? serviceRewardBeforeCap(m)
    : mulDiv(serviceReward, cap(m), 1e18)
serviceRewardToBurn(m) = serviceRewardBeforeCap(m) - distributableServiceReward(m)
```

上限使用 `cap(m) >= ceilDiv(W(m), D)` 比较，避免将治理上限与来源总额直接相乘。治理上限关闭，或上限比例达到理论权重时，链群可分配金额等于封顶前金额。上限比例低于理论权重时，可分配金额按 `cap(m)` 计算并向下取整。

治理上限按来源社区的验证阶段（`round + 2`）读取成员治理权与社区总治理权。上限启用且社区总治理权为零时，链群的封顶前金额全数进入应销毁额。乘数为零时关闭上限。已结算的查询返回记录结果。

`govRatioMultiplier`、`publicVerifierRatio` 和各层 Provider 比例来自服务 Proposal 的创建配置。Executor 在 owner 领取时销毁本群因封顶产生的超额，按链群记入 `ownerBurnByGroupId`，并发出 `ServiceOwnerRewardBurned`。未达标服务 Proposal 的预留额度可通过 Core 的 `burnProposalReward` 释放。

## Provider 激励

同一个链群的 `distributableServiceReward(m)` 是各层 Provider 预算的共同基数。比例随服务 Proposal 创建固定。GroupAction 在提前验证时，以被验证轮的加入期末归属为准，按行动配置的深度归集各层得分。GroupService 直接读取结果。若服务激励层数超过某项来源行动的追溯深度，该行动在超出层级上按整个链群切片计入 owner。归属链缺少下一跳、到达 owner 或出现重复身份时，从该层起将该行动者的得分归入 owner。

```text
providerBudget(tier, m)     = floor(distributableServiceReward(m) × p[tier] / 1e18)
nonProviderBudget(m)         = distributableServiceReward(m) - Σ_tier providerBudget(tier, m)
tierReward(tier, a, m, pid)   = floor(providerBudget(tier, m) × providerSourceReward(tier, a, m, pid) / groupTotalSourceReward(m))
providerReward(a, m, pid)     = Σ_tier tierReward(tier, a, m, pid)
```

- 各层用 `floor(A[a] × 该层归属得分 ÷ totalFinalScore(a))` 计算归属激励。归入源群群主的各层权重一同计入二次分配基数。
- 预览和分账按取整后预算大于零的层查询归属。整轮 Provider 领取在服务首次铸造前按配置比例大于零的层确认来源，铸造后按实际服务激励重算预算。服务已经铸造且整轮无实付时，可按配置层确认取整为零的来源资格。所有比例为零时，该链群的可分配服务激励全数进入非 Provider 预算。各层分账的取整尾差留在服务合约。
- 领取按 `(serviceTokenAddress, serviceActionId, round, groupId, sourceActionId, providerId)` 记账，鉴权为 `providerId` 当前 NFT 持有人且 `nonReentrant`。单笔入口 `mintProviderRewardBySourceActionIdByGroupId` 领取该来源项。批量入口 `mintProviderRewards` 用两组平行数组按下标配对，长度不等回滚 `RewardArraysLengthMismatch(sourceActionIdsLength, groupIdsLength)`，单批超过 32 项回滚 `TooManyRewards(actual, 32)`。整轮入口 `mintProviderReward` 枚举 GroupAction 登记的该 Provider 候选链群与行动并领取剩余项。同一来源项重复领取回滚 `ProviderRewardAlreadyMinted(serviceTokenAddress, serviceActionId, round, sourceActionId, groupId, providerId)`，显式单笔领取的金额取整为零回滚 `ZeroProviderReward(sourceActionId, groupId, providerId)`。整轮入口没有可领取项时按成因回滚 `RewardAlreadyMinted`、`ZeroRewardWeight` 或 `MemberRewardRoundedToZero`。
- 逐笔转账由 `ProviderPaid(serviceTokenAddress indexed, serviceActionId indexed, round, groupId indexed, sourceTokenAddress, sourceActionId, providerId, amount)` 留痕，每个来源项一条；已领取额按同一键保存，`providerRewardBySourceActionIdByGroupId` 返回单笔金额与 `isMinted`，整轮 `providerReward` 返回待铸造量、已铸造量与状态。Provider 与合伙人可先于群主领取，也可在群主之后领取；首次有效结算会触发整笔服务预算的铸造，领取顺序不影响分账与销毁金额。
- 候选来源按 `(offset, limit, reverse)` 分页转发 GroupAction 的 Provider 来源索引，同一身份在同一链群和来源行动兼得多层激励时只出现一次。未绑定来源代币时返回空页。候选项的可领金额还取决于验证、层级比例、追溯深度和取整。

## 二次分配

groupId 的当前 NFT 持有人按 `sourceTokenAddress + sourceActionId + groupId + round` 配置 `partnerIds[]`、`ratios[]`、`remarks[]`；查询指定 `round` 没有配置时，回退到不晚于该轮的最近配置，不使用未来轮次；不存在更早配置时视为未配置。所有对同一源行动提供激励的服务 Proposal 复用该配置。接收者为 memberId，比例使用 `1e18` 精度。

每项行动的合伙分成基数包括该行动分摊的非 Provider 预算，以及该行动各层归属链群 owner 的份额。各项分别向下取整。[Provider 激励](#provider-激励)

```text
partnershipBudget(a, m) = floor(nonProviderBudget(m) × groupReward(a, m) / groupTotalSourceReward(m))
                         + Σ_tier floor(providerBudget(tier, m) × providerSourceReward(tier, a, m, m) / groupTotalSourceReward(m))
partnerReward(a, m, rid) = floor(partnershipBudget(a, m) × partnerRatio(a, m, rid) / 1e18)
ownerRemaining(m) = nonProviderBudget(m)
                  + Σ_tier floor(providerBudget(tier, m) × ownerProviderSourceReward(tier, m) / groupTotalSourceReward(m))
                  - Σ_{a, rid} partnerReward(a, m, rid)
```

`ownerProviderSourceReward(tier, m)` 是该层归入源群群主的各行动归属激励之和。`ownerRemaining` 为群主扣除所有合伙人分成后的到账额。

二次分配配置接口见 [`IGroupPartners.sol`](../../src/interfaces/IGroupPartners.sol)（实现库为 `GroupServicePartners`）：配置枚举 `actionIdsWithPartners`、按链群分页的 `groupIdsByPartnerId` / `actionIdsByGroupIdByPartnerId`、`partners` / `partnerRatio`。结算结果查询在 [`IGroupServiceExecutor.sol`](../../src/interfaces/IGroupServiceExecutor.sol)：`partnerReward` 返回整轮待铸造/已铸造/状态，`partnerRewardBySourceActionIdByGroupId` 返回单笔金额与 `isMinted`。

`setPartners` 由合约读取 `currentVerifyRound()`（`phase - 2`）并写入该轮配置，同轮更新覆盖该轮配置。调用者传入来源社区、来源行动和链群，其 `tokenAddress + actionId` 必须对应绑定的 GroupAction Executor 已创建的行动。完整校验顺序如下。

1. `onlyGroupOwner` 读取链群 NFT 的当前持有人。身份不存在回滚 `GroupNotExist(groupId)`，调用者与当前持有人不同回滚 `NotGroupOwner(groupId)`。
2. 读取 `currentVerifyRound()`。`phase <= 2` 时回滚 `RoundNotStarted(1, 0)`。
3. 检查三个数组等长，长度不等回滚 `PartnerArrayLengthMismatch(partnerIdsLength, ratiosLength, remarksLength)`。条数超过 `MAX_PARTNERS_PER_ACTION`（8）时回滚 `TooManyPartners(count, MAX_PARTNERS_PER_ACTION)`。
4. 按入参顺序检查各项。接收者等于 `groupId` 时回滚 `PartnerIsGroupId(groupId, partnerId)`，比例为零时回滚 `ZeroPartnerRatio(partnerId)`，备注超过 256 字节时回滚 `RemarkTooLong(index, length, 256)`。随后检查重复身份，重复时回滚 `DuplicateMemberId(partnerId)`，再通过 `MemberNFT.ownerOf` 校验接收身份存在。最后检查单项比例及累计比例均不超过 `1e18`，超出时回滚 `DistributionOverflow(configured, 1e18)`。
5. 读取来源 GroupAction 的 `joinTokenAddress`。返回零地址时回滚 `UnknownSourceAction(sourceTokenAddress, sourceActionId)`。
6. 非空配置要登记到该来源社区与链群的配置集合。新增行动且集合已有 `MAX_PARTNER_ACTIONS_PER_TOKEN_GROUP`（16）项时，回滚 `PartnerActionsLimitExceeded(sourceTokenAddress, groupId, actual, limit)`，其中 `actual` 为新增前集合数量。已有配置的更新继续允许。

三个数组全部传空表示显式清空，该轮及后续读取继承空配置。非空配置的各项比例必须为正。缺少配置时，owner 保留全部该项预算。配置固定名单与比例，转账给接收 NFT 的当前持有人，NFT 转让后的新持有人取得该轮尚未领取的分配。

配置变更发出 `PartnersChanged`，携带新表 `partnerIds`、`ratios`、`remarks` 及旧表 `prevPartnerIds`、`prevRatios`、`prevRemarks`。新旧备注均受每条 256 字节上限约束。

配置按 `sourceTokenAddress + groupId` 维护按轮枚举：本轮非空写入登记源行动、显式清空移除，`actionIdsWithPartners(sourceTokenAddress, groupId, round, offset, limit, reverse)` 分页返回该轮有效的已配置源行动与真实总数（懒继承到不晚于该轮的最近记录；同轮配置更新会重写该轮快照）。该集合是**累计集合**而非本轮集合：跨轮继承的项仍占位并计入上限，单个 `(sourceTokenAddress, groupId)` 最多登记 `MAX_PARTNER_ACTIONS_PER_TOKEN_GROUP`（16）个源行动；配满后须先对其中一个已登记行动显式清空（传空表）才能为新行动让位。该集合用 swap-and-pop 删除：同一 `offset` 的返回内容不保证跨调用稳定，`reverse` 也不等于「新到旧」；调用方不得跨调用缓存 `offset`，也不得按「先拉首页再增量补页」拼接。

配置比例总和不得超过 `1e18`，超过回滚 `DistributionOverflow(configured, limit)`；正好 100% 合法。判据逐项前置：单项大于 `1e18` 时 `configured` 为该单项值，累计超过 `1e18` 时为「已累计 + 本项」，两种情况都不进入 `uint256` 溢出（不产生 `Panic`）。金额逐步向下取整：

```text
amount[i] = mulDiv(partnershipBudget(a, m), ratios[i], 1e18)
```

合伙人分成取整后的剩余金额计入群主余量。各层 Provider 归属份额的取整尾差留在服务合约。合伙人比例合计为 100% 时仍按各人份额向下取整，整笔服务的转账与销毁合计至多为 `serviceReward`。[Action 验收](08-testing.md)

成员级合并领取发出 `MemberRewardMinted`，其中 `mintAmount` 汇总 owner 实收、验证者份额及本次各笔 `PartnerPaid` 和 `ProviderPaid`，`burnAmount` 是实际销毁额。本次支付 owner 或验证者份额，或发生销毁时，还发出 `ServiceRewardsDistributed`。该事件的 `verifierReward` 为验证者实收，`ownerRemaining` 为群主实收，`ownerReward` 为本次涉及群主支付或销毁的链群可分配服务激励。角色单独领取发各自的明细事件，owner 和验证者入口另发 `ServiceRewardsDistributed`。角色金额与状态分别读 `groupOwnerReward`、`verifierReward`、`partnerReward`、`providerReward`。`memberRewardDetail` 依次返回验证者、群主、合伙人及 Provider 的四组 `MemberRewardSummary`，随后返回 `ownerBudgetAmount`（封顶后）与 `ownerBudgetAmountBeforeCap`（封顶前）。`groupOwnerRewardBudget` 返回同样顺序的两项预算，封顶前金额减封顶后金额即应销毁额。

逐笔转账由 `PartnerPaid(serviceTokenAddress, serviceActionId, round, groupId, sourceTokenAddress, sourceActionId, partnerId, amount)` 留痕（每个收款人一条；`serviceTokenAddress`、`serviceActionId`、`groupId` 为 indexed，即第 1、2、4 个字段，`round` 不 indexed，字段顺序以 `IGroupServiceExecutor.sol` 为准）；Provider 的逐笔转账由同形的 `ProviderPaid(...)` 留痕（见 [Provider 激励](#provider-激励)）。事件流连同 `MemberRewardMinted`、`ServiceOwnerRewardBurned` 与服务代币的 `TokenBurned` 可完整还原结算的全部资产变化。

成员合并结算首次铸造整笔预算时，Mint 发出 `ProposalRewardMinted`。确认群主与验证者金额后，合约先执行应有的群主销毁（`TokenBurned` / `ServiceOwnerRewardBurned`），再将两种角色的正数实收合并转出，随后逐笔结算合伙人和 Provider 并发出 `PartnerPaid` / `ProviderPaid`。最后发出 `MemberRewardMinted`，符合前述群主、验证者或销毁条件时接着发出 `ServiceRewardsDistributed`。

## 入口与鉴权主体

按 dev-standards §5.5 列出映射；本合约的链群 owner 判定留在自身（没有对应业务库），成员判定走基座：

| 入口 | 鉴权主体 | 定义位置 | 调用方附加 |
| --- | --- | --- | --- |
| `setPartners` | `groupId` 当前持有人 | 本合约 `onlyGroupOwner`（`GroupServicePartners` 库不判调用者） | 无锁（只读依赖） |
| `mintGroupOwnerReward`、`mintVerifierReward` | `memberId` 当前持有人 | `ExecutorBase.onlyMemberOwner` | 均 `nonReentrant` |
| `mintPartnerReward`、`mintProviderReward` | `partnerId` / `providerId` 当前持有人 | `ExecutorBase.onlyMemberOwner` | 均 `nonReentrant` |
| `mintPartnerRewards`、`mintProviderRewards` | `partnerId` / `providerId` 当前持有人 | `ExecutorBase.onlyMemberOwner` | 均 `nonReentrant`；平行数组长度检查在鉴权之后 |
| `mintMemberReward`、`mintMemberRewards` | `memberId` 当前持有人 | `ExecutorBase.onlyMemberOwner` | 合并结算入口，均 `nonReentrant` |
| `onProposalCreated` / `onProposalSubmitted` / `onProposalVoted` | Submit / Vote | Executor 回调鉴权 | 库内不重复判定 |
| `groupOwnerReward`、`verifierReward`、`partnerReward`、`providerReward`、`memberRewardDetail`、`partnerRewardBySourceActionIdByGroupId`、`providerRewardBySourceActionIdByGroupId` 等查询 | 无（只读） | — | — |

`GroupServicePartners` 是被 `delegatecall` 的库：它只提供配置写入与查询的内部实现，鉴权由调用方（本合约）先行完成——库单独被调用不具备鉴权能力（同 `05-group-action-executor.md` 的库内回调口径）。

## 实现约束

- `DistributionOverflow(configured, limit)` 在配置比例总和超过 `limit`（协议上限 `1e18`）时触发；正好 `1e18` 合法。单项超过 `1e18` 直接以该项为 `configured` 触发，不先累加，因此超大比例不会先冒 `Panic(0x11)`。
- `PRECISION`、`MAX_PARTNERS_PER_ACTION`、`MAX_PARTNER_ACTIONS_PER_TOKEN_GROUP` 和 `MAX_PROVIDER_LAYERS` 供链下读取精度与创建配置上限。批量领取上限 `MAX_REWARDS_PER_BATCH = 32` 由 `GroupServiceStorage` 定义，超限时回滚 `TooManyRewards(actual, 32)`。
- `setPartners` 采用无锁实现，外部依赖交互为 MemberNFT 持有人读取、Phase 当前轮读取及来源 GroupAction 的 `joinTokenAddress` 查询，资金领取入口使用 `nonReentrant`。
- `setPartners` 的公开 ABI 由 Executor 内部选择当前验证轮，客户端提交来源社区、来源行动、链群和分配表。业务库接收该轮次后写入快照。历史查询按指定轮次继承最近配置，客户端可读取已经结束的验证轮配置。
- 二次分配配置键为 `sourceTokenAddress + sourceActionId + groupId + round`；分配事件另带服务 Proposal 上下文。
- 二次分配配置面由 `IGroupPartners.sol` 声明，配置写入与查询由 `GroupServicePartners` 实现，角色奖励计算与结算由 `GroupServiceMemberRewards` 实现。两个库均使用 GroupService Executor 的存储上下文。
- ownerBurned 按 `serviceTokenAddress + serviceActionId + round + memberId`（groupId）保存实际销毁量，`ownerRemaining` 按同一键记录；不影响源行动激励的读取；铸造与销毁失败时标记、转账和代币 burn 全部回滚。

早期二次分配错误审查的基线与处置记录保存在 [Matt-Gov 历史审查档案](https://github.com/LOVE20BSC/matt-gov/tree/main/review/action-error-review-2026-11)。

铸造见 [统一链路](07-minting.md#铸造链路)，验收见 [Action 验收](08-testing.md)。

### 客户端领取与续跑

1. 从服务行动取得来源代币与 GroupAction Executor 地址，按角色读取整轮汇总（`memberRewardDetail` 或 `groupOwnerReward` / `verifierReward` / `partnerReward` / `providerReward`）与逐来源状态。Provider 与合伙人的候选来源先按链群、再按来源行动分页枚举。服务没有“先加入再领取”的前置操作。
2. 按目标网络的单笔限制估算领取 gas，在额度内直接提交铸造。若汇总来源行动激励超出单笔额度，任何地址可在验证期结束后于 GroupAction 调用 `prepareGeneratedGroupActionRewardStats`，指定 `providerId` 和本笔的 `maxActions`。给群主准备时传 `providerId = groupId`。汇总超出 gas 预算时缩小 `maxActions` 后重试。累计处理数等于来源行动总数时汇总完成，部分汇总后也可以重新估算领取 gas。Provider 和合伙人可按来源链群与行动成对拆批，每笔最多 32 项。首次有效结算铸造整笔服务预算，其后各笔从服务合约余额支付。
3. 遇到回滚或客户端重启时，先核对交易回执与链上 `isMinted` / 已领取额再重试；重复领取会回滚 `ProviderRewardAlreadyMinted` / `PartnerRewardAlreadyMinted`，整轮入口只会领取剩余项。领取顺序不影响分账与销毁金额。见 [Action 验收](08-testing.md)。

## 状态口径

- 验证阶段结束后，该轮治理上限使用来源社区的固定快照（`round + 2`）。客户端另外读取角色结算状态与铸造状态。
- 分母和验证者权重随评分完成增长。进入服务铸造窗口后直接读取对应来源社区的最终总量，零表示该轮没有正数来源激励。
- 服务代币必须实现 `burn(uint256)`；合约不校验，上限绑定时才暴露，由部署期代币选择保证。
- `PartnersChanged` 的 `prev*` 是懒继承解析后的**有效值**，不是本轮原值；配置懒继承意味着「配一次永久生效」，集合无法区分「本轮配过」与「继承来的」。
- 合伙人结算按单个 `(sourceTokenAddress, groupId)` 的配置枚举来源行动，上限为 `MAX_PARTNER_ACTIONS_PER_TOKEN_GROUP`（16）。单群的合伙人候选份额上限为该值乘以 `MAX_PARTNERS_PER_ACTION`。`setPartners` 支持 owner 为停用链群配置比例。
- Provider 整轮结算从 GroupAction 的候选链群和行动索引读取来源，显式批量领取最多 32 项。链群总额与群主归属汇总可直接读取本群当轮完成评分的来源行动，使用已准备的统计可缩短遍历。
