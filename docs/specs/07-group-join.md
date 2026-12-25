# GroupJoin · 链群参与

成员和代币提供者凭身份 NFT 操作，向 GroupJoin 授权参与代币。GroupJoin 托管代币，执行器负责验证和激励。

## 行动登记与加入

只有 Core 为提案指定的回调模式执行器可登记，且须指向本 GroupJoin。提案创建时一次性登记参与代币、最低参与量、验证资料模板和回调。代币地址须非零，可读取 `totalSupply()`。

登记后的下一阶段起开放加入。第 N+1 阶段的变更计入第 N 轮。加入或追加前、回调后均核对身份持有人和链群激活状态。停用后保留参与量，仍可撤回、退出或管理额度。

同一行动中，成员同时限一个链群、一位提供者。换群须先退出。每次投入量为正，只选一个来源，提供者编号为零表示自费。

## 参与限额

GroupJoin 统一检查限额，关闭回调也生效。

- **最低参与量**登记时固定，可为零。自有参与量和已用额度分别判断。从零开始投入时须达标，已有余额可小额追加。部分撤回后自有余额仍须达标。
- **单人上限**由执行器提供。加入或追加完成记账和收款后，在回调前查询一次 `maxJoinAmount`。查询失败或两项合计超限，整笔回滚。零表示禁止新增，`type(uint256).max` 表示不限。

撤回、退出、取回额度和撤销授权均不查询上限。

## 验证资料

各群共用一份模板，最多 16 项。名称和说明一一对应，名称非空且按字节唯一。名称、说明和提交值各限 1,024 字节。

- 首次加入或退出后重新加入，须随交易按顺序填齐，每项非空。空模板传空数组。
- 追加传空数组，撤回和退出保留资料。参与期间可单独提交完整资料，停用后仍可更新，空模板除外。
- 每个加入轮取最后一份，沿用至下次更新。已结束轮次的资料保留。

## 执行器回调

回调按行动选用，可全部关闭。GroupJoin 记账、转账后回调，参数含成员、链群、轮次及变更前的自有量和已用额度。

- 加入、追加、部分撤回自有代币和更新资料时，执行器**可拒绝**操作，回调失败则整笔回滚。
- 全部撤回自有代币、退出和提供者调整已绑定的授权总额时，GroupJoin **仅通知**执行器。通知失败不影响退款，执行器的名单可能滞后。

可订阅每次加入（含追加）和退出，也可只订阅首人加入和末人退出。同一行动下群内人数跨轮沿用，从 0 到 1 标记 `firstMember`，从 1 到 0 标记 `lastMember`。两种订阅重叠只调用一次。

使用额度触发加入回调，主动退出只通知退出。全额撤回或撤销授权导致参与量归零时，另按订阅通知退出。批量撤销按输入顺序判断末人，每位退出者均有退出事件。

额度通知在整批结算后按输入顺序发出。参数给出每笔变更前后的授权额，查询可见整批结果。

每次通知前，若还有 `n` 条待发（含本条），剩余 gas 至少须有 `n × 850,000`，否则整笔回滚 `InsufficientCallbackGas`。本条预算为 `剩余 gas / n − 50,000`，可随交易 gas 上限提高。

`GroupJoinCallbackFailed` 记录回调选择器、错误数据原始长度和前 32 字节，不足时右补零。

## 资助额度与退出

一笔额度由参与代币、链群、提供者和成员确定。链群主可直接资助，其他提供者与成员至少一方须已有本群[成员关系](04-group-member-relation.md)。禁止资助本人或本群链群主。

额度可在行动创建、链群激活或首次加入前提供，累加且长期有效。共用本 GroupJoin、使用该代币并已激活该群的行动均可选，可跨社区和执行器。每笔额度同时限用一项行动。换提供者须先退出或由原提供者撤销授权。

- 成员可单独撤回自有代币。退出时自有代币退给身份当前持有人，已用额度一次性恢复为未用余额，资助代币继续托管。
- 提供者可取回未用余额，或撤销整笔授权收回本金。撤销时扣除已用量，成员参与量归零即退出。
- 提供、取回和撤销可按成员批量操作。逐笔记账，汇总转账一次。撤销不存在的额度、到账增量与总额不符或任一项失败，整批回滚。

### 额度查询

双方凭身份编号逐级分页查代币、链群和对方额度。授权总额为正即列出，含未用、用尽、换群或停用后的额度。每页返回该层总数，越界返回空页。删除时末项补位，倒序按当前排列反向读取，变更后须重新分页。

单查 `providerQuota` 与分页明细均返回四个查询键、授权总额、已用额度、未用余额及绑定的社区和行动。社区代币地址为零表示未绑定。单查缺失时保留查询键，其余为零。

**未用余额 = 授权总额 − 已用额度**，实际可用量还受[行动限额](05-group-action-executor.md#加入与追加)约束。

## 成员关系与当前参与

普通成员首次加入成功时确定[永久上游](04-group-member-relation.md)。

- `isJoined(tokenAddress, actionId, memberId)` 查该成员在当前加入轮是否有参与量。尚无加入轮时返回假。
- `isGroupMember(groupId, memberId)` 跨社区判断成员是否通过该群参与本 GroupJoin 下至少一项行动。

## 参与名单查询

当前名单按身份或链群去重。按轮名单指定社区和加入轮，余额跨轮沿用，历史保留。下表省略分页尾参 `offset, limit, reverse`。每页返回总数，`limit = 0` 只查总数。

停用后仍有余额的链群保留在参与名单中。[每轮验证名单](05-group-action-executor.md#得分验证)由执行器提供。

| 查询范围 | 接口与筛选参数 |
| --- | --- |
| 全部社区当前参与的链群、成员 | `currentGroupIds()`、`currentMemberIds()` |
| 成员当前参与的链群、链群当前的成员 | `currentGroupIdsByMemberId(memberId)`、`currentMemberIdsByGroupId(groupId)` |
| 成员在该群当前参与的社区 | `currentTokenAddressesByGroupIdByMemberId(groupId, memberId)` |
| 成员在该社区当前参与的行动 | `currentActionIdsByMemberId(tokenAddress, memberId)` |
| 该轮行动下的链群、成员 | `groupIdsByActionId(tokenAddress, round, actionId)`、`memberIdsByActionId(tokenAddress, round, actionId)` |
| 该轮链群有成员参与的行动 | `actionIdsByGroupId(tokenAddress, round, groupId)` |
| 该轮行动下的群内成员 | `memberIdsByGroupId(tokenAddress, round, actionId, groupId)` |
| 同一名单及每位成员的总参与量 | `memberAmountsByGroupId(tokenAddress, round, actionId, groupId)` |

`joinInfo(tokenAddress, round, actionId, memberId)` 返回加入轮、链群、提供者和两项参与量。未用资助时，提供者编号和已用额度为零。`memberPosition` 用相同参数返回链群编号和正序名单中从 1 开始的位置，缺席时均为零。

[参与接口](../../src/interfaces/IGroupJoin.sol) · [执行器接入](../../src/interfaces/IGroupJoinExecutor.sol) · [回调选择与分发](../../src/GroupJoinCallbacks.sol) · [参与索引](../../src/interfaces/IGroupActionIndexes.sol) · [规格目录](README.md)
