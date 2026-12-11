# Action 验收

本文件列出当前规格必须覆盖的场景。实现和测试的最终证据由 action 仓库提供。

| 范围 | 场景 |
| --- | --- |
| Proposal Executor | Submit 在 `NoCallback` 接受无代码地址，`Callback` 拒绝无代码地址；Callback Executor 接收创建、推举和投票回调；Mint 拒绝非授权 Executor。三个 Executor 的重复创建测试必须先命中 `AlreadyCreated(tokenAddress, actionId)`，再检查非法新 payload 不会改报配置错误。 |
| LP | 验证构造参数为 Mint；创建配置长度、交易对、比例和代币地址校验；创建后下一阶段开放加入；首次加入检查 `minGovRatio`，追加不重复检查，全部退出后重新加入重新检查。 |
| LP | 部分撤回、全额撤回和 `exit` 的余额、扣减与退款一致；退出不依赖其他应用合约；首次有效领取才触发提案奖励铸造；无效请求不会提前铸造。 |
| GroupAction | 验证构造参数为 Mint、GroupManager 与 GroupMemberRelation。覆盖行动配置、链群配置快照、创建后的下一阶段开放加入，以及同一行动内成员只归属一个链群。 |
| GroupManager / GroupMemberRelation | 核对独立部署和固定绑定、按行动激活和撤销授权、激活回调回滚、停用回调失败后的退款、激活质押轮次快照，以及首次上游查询与永久关系。 |
| GroupAction | 自有资产与 Provider 额度可在同一成员上混合；`ownAmount = 0` 且 `providerAmount > 0` 的 Provider-only 成员计入当前归属并满足 Group Chat 资格；退出一方关系不误删跨社区、跨行动的其他关系；最后一个关系退出后 `isGroupMember` 才为假。 |
| LP / GroupAction | `IActionParticipationIndexes` 的两个分页入口分别覆盖当前正余额行动与目标加入轮成员快照。当前正余额行动包含本轮无票的行动。LP 与 GroupAction 各自维护自己的索引，结果按社区和 Executor 隔离。GroupAction 查询不扫描链群、行动或成员全集。不同状态快照的调用（包括 `eth_call`）读取完整分页时固定同一区块。只有 `memberIdsByActionId` 可固定读取已结束的目标加入轮快照。标准分页、越界、`limit = 0`、swap-and-pop 顺序、无写入轮继承和未来加入轮错误符合参与及轮次规格。 |
| GroupAction | 参与索引的 Provider-only 与撤回边界。仅 Provider 投入的成员进入当前行动列表和目标轮成员快照。追加、部分自有撤回或 Provider 额度仍为正时不移除。最后余额归零时从当前集合和当前轮快照移除，旧轮快照保留。 |
| GroupAction | 混合来源 `exit` 先清自有账本并退款。退款 token 的只读回调仍读到 Provider 已投入余额，两条参与分页与群归属计数和该尚存余额一致。退款成功后先发 `GroupActionWithdrawn`。每个 Provider 来源只更新自身余额并发 `ProviderQuotaRestored`，逐来源恢复不改索引。全部来源恢复后如该行动与成员归零，移除其当前索引项并更新群归属计数，其他行动或社区关系不变，最后发 `GroupActionExited`。仅自有且归零时退款前完成索引与关系更新。Provider-only 不触发退款回调。普通自有 `withdraw` 每笔发一条金额事件，归零时再发退出事件。退款失败整笔回滚，已结束加入轮快照保持冻结。 |
| GroupAction | `removeProviderQuota` 按输入顺序写账并发已用额度的 `GroupActionWithdrawn` 与 `ProviderQuotaRemoved`，全部项写完后只做一次汇总退款。退款成功后仅为本批真正归零的成员按输入顺序发 `GroupActionExited`。重复项、任一项失败或汇总退款失败整笔回滚。`addProviderQuota` 与 `removeProviderQuota` 保留调用方自定的批次大小，调用者可按交易 gas 预算拆分，失败后缩小输入重试。 |
| 部署尺寸 | 以 `foundry.toml` 的默认配置运行 `forge build --sizes`，核对可部署合约与链接库的运行时代码满足 EIP-170 的 24,576 字节上限。 |
| GroupAction | 五条 `joined*` 分页与两份按轮历史符合分页契约；当前参与关系按 `tokenAddress + actionId + groupId + memberId` 维护，无公共强制清理入口。 |
| GroupAction | 每轮唯一当选验证者，批次游标连续，全链群验证完成后冻结分数并记录 `generatedActionReward`。候选人退出后保留已有票和当选责任。本轮有票者结清后通过恢复入口沿用说明及票数，本轮零票者可重新入列并换用新说明。 |
| GroupAction | 首次有效成员领取时铸造整笔提案奖励；有效参与、验证和成员得分任一无效时不会消耗整笔奖励；成员级去重正确，成员激励 `burnAmount` 恒为 0。 |
| GroupService | 构造只接收 GroupAction Executor，读取其 Mint 和 GroupManager 绑定。参与查询实现共享 `IActionParticipationView` 的三项只读能力。`joinTokenAddress` 等于服务绑定的 `actionTokenAddress`。来源 GroupAction 可使用其他参与资产，通过来源 Executor 的对应社区与行动查询。 |
| GroupService | 两个金额查询按来源社区汇总共享 GroupManager 的激活质押与绑定 GroupAction Executor 的验证候选人质押。`joinedAmountByMemberId` 对同一 MemberNFT 兼任 owner 和验证者及跨多个来源行动的实际质押求和。当前来源加入轮读取最新余额，过去轮次保持轮末快照，键为 `phase - 1`。覆盖候选人取回前的锁定毛额、成功取回后移除全额，以及失败时保留全额。 |
| GroupService 二次分配 | `setPartners` 按当前验证轮写入。覆盖链群持有人鉴权、三数组形状、8 项上限、非零比例、来源行动存在性、同轮覆盖和传空表清除。 |
| GroupService | owner、公共验证者、Provider 和合伙人资格完全由来源 GroupAction 的按轮结果与配置形成；参与金额查询不创建服务成员、加入、退出或 Group Chat 资格，也不改变候选人、投票、验证和奖励归档。没有独立加入动作的成员仍能按真实角色领取。 |
| GroupService | 首次有效角色领取才铸造服务提案奖励；来源分母、角色权重、逐项取整和错误优先级符合规格；Provider/合伙人平行 `sourceActionIds[]` 与 `groupIds[]` 必须等长，最多 32 项，超限回 `TooManyRewards(actual, 32)`，任一元素失败整批回滚；合伙人及 Provider 候选分页和批量领取可续跑。 |
| Provider 激励 | 来源追溯深度与服务比例数组覆盖 0 至 `MAX_PROVIDER_LAYERS` 层，拒绝超过层数上限或合计超过 100% 的配置。按加入期末归属计分，遇到缺失归属、循环、owner 或来源深度不足时由 owner 承接。每层分别取整，同一来源的多层份额合并领取。服务已铸造时按实际有预算的层分账，整轮 Provider 领取对零分母链群只读一次来源总额。 |
| 群聊集成 | GroupActionMainManager 与 GroupActionGovManager 只接受精确绑定的 GroupAction Executor、`Callback` 模式和已初始化的行动，其他情况统一回 `ActionNotExist`；`am` 群允许 Provider-only 成员和近期投票者发言，`ag` 群只允许近期投票者；重复激活回 `AlreadyManaged`；四个 Manager 的 Vote getter 与两个 GroupAction Manager 的 Submit getter 必须与实际依赖一致。 |

## 自动检查

- `forge test` 或仓库提供的完整测试入口。
- `forge build --sizes` 核对运行时代码尺寸。
- ABI 与规格中的构造函数、事件、错误和查询名称对账。
- `git diff --check`。

## 当前测试矩阵

| 主题 | 测试 |
| --- | --- |
| 重复创建 | `testCreateRejectsDuplicateBeforeConfigValidation` 与 `testOnProposalCreatedRejectsDuplicateBeforeConfigValidation` 见 [LP](../../test/LpExecutor.t.sol)、[GroupAction](../../test/GroupActionManager.t.sol) 和 [GroupService](../../test/GroupServiceConstructor.t.sol)。 |
| 部署、激活与关系 | 见 [部署绑定](../../test/DeployAction.t.sol)、[激活错误](../../test/GroupManagerErrors.t.sol)、[回调与关系授权](../../test/GroupManagerSecurity.t.sol)、[首次归属与额度](../../test/GroupActionProviderQuotaGate.t.sol)。 |
| 成员批量上限 | 覆盖三个 Executor 的超限回滚，并验证鉴权与形状检查优先级及最大批次返回。见 [成员批量测试](../../test/MemberRewardBatchLimit.t.sol)。 |
| 服务批量上限 | 覆盖 Provider/合伙人平行数组不等长、32 项成功、33 项回滚、原子回滚与重试。见 [服务批量测试](../../test/GroupServiceProviderIncentives.t.sol)。 |
| 多层 Provider 与续领 | 覆盖 100,000 条参与记录的多层分账、不同 Provider 分布下的评分拆批、预汇总后领取剩余来源，以及多个服务提案复用来源统计。见 [万人规模](../../test/stress/GroupActionTenThousandMemberships.t.sol)、[评分批次](../../test/stress/GroupActionProviderDiscountGas.t.sol)、[汇总与续领](../../test/stress/GroupServiceClaimGas.t.sol)。 |
| GroupService 参与 | 覆盖锁定质押历史和参与入口的 ABI。见 [质押查询](../../test/GroupServiceParticipation.t.sol)、[服务入口边界](../../test/GroupServiceEdgeCases.t.sol)。 |
| GroupService 二次分配 | 覆盖验证轮及校验顺序、来源行动不存在、同轮覆盖、显式清除和枚举。见 [二次分配测试](../../test/GroupServicePartners.t.sol)。 |
| 参与索引与退款 | 覆盖当前与目标轮分页、Provider-only 移除、跨行动关系、退款读视图及额度事件顺序。见 [LP 参与索引](../../test/LpParticipationIndexes.t.sol)、[GroupAction 参与索引](../../test/GroupActionParticipationIndexes.t.sol)。 |
| 成员激励销毁及返回值 | LP 覆盖纯销毁与明细查询。GroupAction 覆盖最终得分结算与 `burnAmount = 0`。见 [LP 奖励](../../test/LpExecutor.t.sol)、[GroupAction 事件](../../test/GroupActionEvents.t.sol)、[GroupAction 结算](../../test/GroupActionExecutor.t.sol)。 |
| Group Chat Manager getter | `group-chat/test/TypedManagers.t.sol` 的四个 `VOTE_ADDRESS()` 断言与两个 GroupAction Manager 的 `SUBMIT_ADDRESS()`；`DeployGroupChat.t.sol::testT193_managerExposesActualVoteAndSubmitBindings` |
| Group Chat 重复与 Provider-only | `TypedManagers.t.sol::testT110_tokenMainManagerStoresTokenAndCombinesEligibility`、`testT112_groupActionChatManagerStoresParamsAndUsesRecentVotes` 的 `AlreadyManaged` 断言；`testT113E_groupActionChatAllowsProviderOnlyParticipation` 验证 `am` 行动主群接受 Provider-only 成员 |

历史性能与部署尺寸的测量基线见 [Matt-Gov 旧版 Action 验收档案](https://github.com/LOVE20BSC/matt-gov/blob/baffdbe717fb11533180741d4deba6c40483bd54/docs/specs/action/08-testing.md#多层-provider-gas-对照)。
