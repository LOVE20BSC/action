# LP Executor

LP Executor 管理聚合参与余额、时间扣减和历史查询。合约允许部分撤回与全额撤回自动退出，不设退出等待；业务按 `tokenAddress + actionId` 隔离，参与主体为 MemberNFT。

## 配置与接口

构造函数为 `LpExecutor(address mintAddress)`。共享的 Core 地址通过 ExecutorBase 取得，Pair Factory 从 Stake 读取。每个行动的配置由创建回调解析。[依赖与构造签名](00-components.md#构造函数与固定绑定)

完整 ABI 见 [`ILpExecutor.sol`](../../src/interfaces/ILpExecutor.sol)。

内层创建配置传 `abi.encode(LpCreationParams(...))`，含 `joinTokenAddress`、`govRatioMultiplier` 和 `minGovRatio`，共 96 字节。创建成功时，`LpActionCreated` 记录完整配置。LP 必须是已配置 Pair Factory 登记的交易对，允许选择未包含激励代币的交易对。两个治理比例使用 `1e18` 精度，`minGovRatio <= 1e18`。LP 投票传 `0x`。

创建回调先校验调用者为 Submit，再以本 Executor 的持久创建记录拒绝重复创建；首次创建依次校验配置长度、地址编码、`joinTokenAddress` 非零、交易对登记和 `minGovRatio`。

写操作要求调用者持有 memberId；加入/追加金额为正，首次加入满足 `minGovRatio`。LP 从调用者转入 Executor，撤回或退出时转给当前持有人。Executor 自己以 LP 余额判断当前参与和首次加入，不写入跨行动类型的公共注册表。

**每次加入都重判行动归属**：`join` 在金额校验之后、`currentJoinRound()` 之前先判本 Executor 的创建记录。`createdRound == 0` 回滚 `ActionNotCreated(tokenAddress, actionId)`，首次与非首次加入一视同仁。

**配置写入的唯一性由 Executor 自己承担**：创建回调先完成 Submit 鉴权，再检查本 Executor 的持久创建记录。同一 `(tokenAddress, actionId)` 的重复创建回滚 `AlreadyCreated(tokenAddress, actionId)`，该检查早于长度、地址编码与业务配置校验，因此新 payload 非法也不会改变重复创建的错误。`joinTokenAddress`、比例等配置只写一次。

校验与回滚：

构造函数没有重复初始化入口；Mint、Stake 及派生依赖有代码由 `DeployAction` 广播前校验；`21_check.sh` 回读 `MINT_ADDRESS()`、`STAKE_ADDRESS()`、`MEMBER_NFT_ADDRESS()`、`PHASE_ADDRESS()`，并核对 `PAIR_FACTORY_ADDRESS()` 与 Stake 的工厂地址一致。

| 条件 | 回滚错误 |
| --- | --- |
| 内层创建配置长度不等于 96 字节 | `InvalidCreationDataLength` |
| 内层创建配置的地址字高 96 位非零 | `InvalidCreationDataEncoding` |
| 投票数据非空 | `UnexpectedVoteData` |
| `joinTokenAddress` 为零 | `ZeroJoinTokenAddress()` |
| `joinTokenAddress` 未在 `pairFactoryAddress` 登记为交易对 | `InvalidJoinTokenFactory(joinTokenAddress, pairFactoryAddress)` |
| `minGovRatio > 1e18` | `InvalidMinGovRatio(minGovRatio)` |
| 调用者不是 memberId 当前持有人（id 不存在时冒泡 `ERC721NonexistentToken`） | `NotMemberOwner(memberId)` |
| 加入金额为零，或撤回金额为零 | `ZeroParticipationAmount()` |
| 撤回金额大于当前余额 | `WithdrawAmountExceeded(amount, joined)` |
| 首次加入且 `govRatio < minGovRatio` | `InsufficientGovRatio(minGovRatio, govRatio)` |
| `exit` 时该成员没有加入记录 | `NotJoined(tokenAddress, actionId, memberId)` |
| 当前投票轮不大于该行动创建轮 | `JoinNotOpen(tokenAddress, actionId, currentRound, createdRound)` |
| 行动未创建（`createdRound == 0`） | `ActionNotCreated(tokenAddress, actionId)`：`join` 在参数校验之后、轮次之前先判本 Executor 的创建记录；成员结算同判 |
| 结算轮次低于该行动创建轮（行动已创建） | `RoundBeforeActionCreated(round, createdRound)` |
| 铸币阶段尚未开始 | `RoundNotStarted(1, 0)` |
| 结算轮次大于当前铸币轮 | `RoundAfterMintWindow(round, mintRound)` |
| 同一成员同一轮重复结算 | `RewardAlreadyMinted(tokenAddress, actionId, memberId, round)` |
| 创建或推举回调不是 Submit，投票回调不是 Vote | `NotSubmit(caller)` / `NotVote(caller)` |

加入轮的下界是该行动的创建轮（不小于 `1`）。`join` 先判行动是否存在，再判加入窗口。结算的第一段先判行动是否存在（`createdRound == 0` 回滚 `ActionNotCreated`），第二段才判轮次是否早于创建轮（`RoundBeforeActionCreated`），两段不合并。

## 时间权重

每笔加入按加入窗口所在 Phase（`Phase.phaseInfo(currentPhase())`）的起点和长度计算，并在加入时落账：

```text
deductionAdded = min(amount, floor(amount * elapsedJoinBlocks / joinPhaseBlocks))
effectiveAmount = joinedAmount - deduction
totalEffectiveAmount = joinedAmountByActionId - deductionByRound
effectiveLpRatio = floor(effectiveAmount * 1e18 / totalEffectiveAmount)
```

余额按 RoundHistory 继承，扣减只属于加入发生的 Round。跨轮持续参与时旧余额保留，新一轮扣减从 0 开始；追加只累加本次扣减。结算读取落账值，不用结算时的 Phase 参数重算。

## 部分撤回与退出

撤回只更新当前加入 Round，不能改已冻结历史；金额须满足 `0 < amount <= joinedAmount`，不设退出等待。

```text
deductionReduction = floor(deduction * amount / joinedAmount)
joinedAmount -= amount
joinedAmountByActionId -= amount
deduction -= deductionReduction
deductionByRound -= deductionReduction
```

所有右侧均使用撤回前值。减少成员扣减和总扣减的数量必须相同；全额撤回时公式自然取尽剩余扣减，不留余数。部分撤回保留原加入区块/金额数组作为记录，不逐笔缩放；数组之和不再代表当前余额。

全额撤回（`amount == joinedAmount`）与 `exit` 一样按退出处理：清空当前 Round 的上述数组与扣减、把该成员余额记录为零，不删除过去 Round。事件按事实拆分：只要清仓路径执行（全额撤回或 `exit`），统一发 `LpWithdrawn(tokenAddress, actionId, memberId, round, amount)` 与 `LpExited(tokenAddress, actionId, memberId, round)`；部分撤回只发 `LpWithdrawn`。`LpExited` 是无金额终态标记，在退款与 `LpWithdrawn` 后发出。

全额撤回与 `exit` 不再调用其他行动合约。清仓、退款和事件在同一笔 Executor 交易内完成，任一步失败整笔回滚。

例（最小单位）：余额 7、扣减 3，撤回 2 后扣减减少 0，剩余余额 5、扣减 3；再 `exit` 取尽剩余扣减 3。

## 治理上限与分配

成员与社区治理权都在**铸造时按当前 Phase** 读取，分别使用 `Stake.govPower(tokenAddress, currentPhase, memberId)` 与 `Stake.totalGovPower(tokenAddress, currentPhase)`，其中 `currentPhase = IPhase.currentPhase()`。调用者传入的 `round` 定位被结算的历史参与记录，须满足 `createdRound <= round <= currentMintRound()`。LP 的当前铸币轮为 `currentPhase - 2`，允许在其后继续结算更早的有效轮次。

治理比例按被结算轮冻结在 `_mintedGovRatioByMemberId[tokenAddress][actionId][round][memberId]`。已结算轮次的 `govRatio` 返回该记录，未结算轮次按查询时的当前 Phase 计算。`MemberRewardMinted.round` 始终携带本次传入的结算 `round`。GroupAction 与 GroupService 的同名事件也携带各自传入的结算轮次，其当前可结算上界为 `currentPhase - 3`。链下直接读取事件中的轮次，并结合 emitter 识别业务类型。[事件规范 §4.2](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/event-standards.md#42-共享事件类)

```text
theoreticalReward = floor(proposalReward * effectiveAmount / totalEffectiveAmount)
govRatio = floor(govPower * 1e18 / totalGovPower)
govRatioCap = floor(govRatio * govRatioMultiplier / 1e18)
mintReward = effectiveLpRatio <= govRatioCap
    ? theoreticalReward
    : floor(proposalReward * govRatioCap / 1e18)
burnReward = theoreticalReward - mintReward
```

`cap` 不生效时直接取 `theoreticalReward`；若改用截断后的 `effectiveLpRatio` 重算，可能少 1 个单位，把本应零销毁的结算变成 1 单位销毁。

`govRatioMultiplier` 接受任意 `uint256` 值。乘数为 0 时关闭上限并返回理论激励。正数乘数按 `1e18` 精度缩放治理比例以计算奖励上限，`1e18` 对应一倍。上限达到按 `1e18` 精度向下取整的有效参与比例后，实付等于理论激励。上限启用且社区总治理权为 0 时，该成员理论激励全部销毁。

结算量为零（`mintAmount` 与 `burnAmount` 均为 0）时，错误按成因区分。有效参与总量或行动激励为零时回滚 `MemberRewardPoolEmpty(tokenAddress, round)`，成员自身有效额为 0 时回滚 `ZeroEffectiveJoinAmount(tokenAddress, actionId, memberId)`，分子非零但取整为零时回滚 `MemberRewardRoundedToZero(tokenAddress, round, memberId)`。任一失败都会回滚同笔调用中的 Core 铸造、本地账本、转账与事件。

有销毁量即可结算。销毁调用 `Token.burn`，实际销毁量计入 `MemberRewardMinted.burnAmount`。纯销毁情形下 `mintAmount = 0`、`burnAmount > 0`，结算状态仍变为 `MemberRewardStatus.Settled`。

成员结算按 [统一铸造链路](07-minting.md#铸造链路) 进行。Executor 先检查行动、结算窗口、成员去重和有效参与总量，再通过 `ProposalReward.mintIfNeeded` 取得整笔提案奖励，随后计算成员实付与销毁量。首次成功领取完成整笔提案奖励铸造及本地分配。后续成员从 Executor 已持有的奖励余额中结算。成员有效额为零或实付与销毁均取整为零时，整笔交易回滚，Core 铸造与成员结算状态也随之恢复。查询超出铸币窗口的轮次返回不可用状态。

验收见 [Action 验收](08-testing.md)。

## 状态口径

- `deduction()` 返回累计扣减与当前查询轮次的加入区块、加入金额数组。部分撤回保留数组原值，数组之和可以高于当前余额。全额撤回或 `exit` 会清空当前加入轮的两个数组与成员扣减，较早轮次的记录保留。跨轮持续参与的余额由 RoundHistory 继承，当轮数组只记录当轮新增量。
- 精确复算时间扣减还需读取该加入 Phase 的 `phaseStartBlock` 与 `phaseBlocks`，逐笔加入可结合 `deduction()` 返回数组与对应的 `Phase.phaseInfo(round + 1)` 核对。
- `memberReward` 返回 `(pendingAmount, mintedAmount, MemberRewardStatus)`。行动未创建、轮次早于创建、超过铸币窗口或没有可用奖励时返回 `(0, 0, MemberRewardStatus.Unavailable)`；可领取但尚未结算时返回待铸金额与 `MemberRewardStatus.Pending`；已结算时返回已铸 `mintedAmount` 与 `MemberRewardStatus.Settled`。销毁量不由 `memberReward` 返回，需要读取 `rewardDetail`。需要区分不可用原因时只能试算 `mintMemberReward` 的 revert。
- `totalEffectiveAmount == 0` 与提案激励为零都回滚 `MemberRewardPoolEmpty`。有效参与总量由历史总参与量减去该轮总扣减计算。
- 成员销毁量写入 `_burnedRewardByMemberId[tokenAddress][actionId][round][memberId]`，并由 `rewardDetail` 返回。纯销毁领取前，`memberReward` 返回 `(0, 0, MemberRewardStatus.Pending)`，领取后返回 `(0, 0, MemberRewardStatus.Settled)`。事件中的 `burnAmount` 保存本次实际销毁量。[销毁面](07-minting.md#销毁面)

早期错误审查的基线与处置记录保存在 [Matt-Gov 历史审查档案](https://github.com/LOVE20BSC/matt-gov/tree/main/review/action-error-review-2026-11)。
