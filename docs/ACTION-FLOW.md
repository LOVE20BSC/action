# 行动是怎样运转的

[返回 Action 白皮书目录](DESIGN_WHITEPAPER.md)

Action 行动由 Core 的 Proposal 直接绑定到一个 Proposal Executor。创建 Proposal 时，创建者指定 Executor 地址、回调模式和创建数据。Core 保存这组关系，并在 Callback 模式下把 Proposal 的创建、推举和投票回调给该 Executor。三个内置 Executor 将 `proposalId` 同值作为业务编号 `actionId` 使用。

Core 负责 Proposal、治理投票和提案激励，并直接调用绑定的 Executor。LP、GroupAction、GroupService 分别保存各自的业务配置、参与或结算状态。共享的 `GroupManager` 保存链群激活与质押记录，`GroupMemberRelation` 保存永久的首次成员上游关系。

## 1. 先看 Proposal 如何连接到行动

Core 的 Proposal 是提交给社区的铸币激励事项。提案创建时会同时完成本轮推举。选择 Callback Executor 后，Core 会调用该 Executor 的 Proposal 回调。内置 Action Executor 通过创建回调写入行动配置，后续投票回调则按行动类型处理投票数据。

三种内置行动都需要创建回调来建立自身业务配置。使用它们时，Proposal 应绑定对应的 Callback Executor。Core 不维护 Executor 白名单，选择其他 Executor 的 Proposal 时，参与者需要自行核对该合约和它公开的规则。

Core 的投票与提案激励规则对各类 Proposal 共用。提案是否达到 Core 的提案激励门槛，决定该提案当轮能否领取激励。Action Executor 再按自身规则将已铸出的提案激励分配给成员或服务角色。投票结果也可以承载 Executor 特有的业务含义，例如 GroupAction 在投票时选出本轮验证者。

## 2. 三种 Executor 有各自的阶段安排

以投票轮 N 为例。各轮次会同时运行，表格中的编号指相应业务轮次。

| 行动类型 | 后续阶段 | 参与者做什么 |
| --- | --- | --- |
| LP 行动轮 N | 阶段 N 投票，阶段 N+1 加入，阶段 N+2 起铸造 | 成员存入指定交易对的流动性凭证。LP 没有独立验证阶段。 |
| 链群行动轮 N | 阶段 N 投票并选验证者，阶段 N+1 加入，阶段 N+2 验证，阶段 N+3 起铸造 | 链群组织成员参与，由当选验证者提交评分。 |
| 链群服务轮 N | 阶段 N 投票，阶段 N+1 没有独立服务加入，阶段 N+2 读取链群行动验证结果，阶段 N+3 起铸造 | 角色资格和权重来自来源链群行动结果及群主配置。 |

各 Executor 按自己的业务时间安排管理参与、验证与结算。更多阶段定义见 [Action 阶段规格](specs/02-phase-model.md)。

## 3. 每类行动分别维护业务状态

- **LP 行动**由 LP Executor 维护流动性凭证余额和时间权重。成员可以追加、部分撤回或退出，按行动配置和参与历史计算应得激励。LP Executor 不使用链群或验证者状态。[LP 行动规则](LP.md)
- **链群行动**由 GroupAction Executor 维护链群业务配置、成员参与、资助额度、验证候选人与评分结果。群主在 `GroupManager` 激活或停用链群，首次上游关系由 `GroupMemberRelation` 记录。验证者按轮完成验证。[链群行动规则](GROUP_ACTION.md)
- **链群服务**由 GroupService Executor 读取来源 GroupAction 的验证结果，计算链群 owner、公共验证者、Provider 和合伙人的激励。参与金额查询汇总共享 `GroupManager` 的激活质押与绑定 GroupAction Executor 的验证候选人质押。[链群服务规则](GROUP_SERVICE.md)

Proposal 创建数据中的部分参数在创建后固定。链群 owner 可按规则调整 GroupAction 的链群设置，链群服务的合伙分账也可按验证轮设置。具体可变范围以对应行动说明和规格为准。

## 4. 参与权和代币由对应身份与 Executor 规则决定

行动使用 MemberNFT 编号作为成员身份。需要成员授权的写操作通常由相应身份 NFT 当前持有人执行。转让 NFT 会转移与该身份关联的操作权限和未结算权益。

不同 Executor 接收和返还的资产各不相同。LP 行动接收和退还流动性凭证。链群行动分别处理成员参与代币、Provider 额度、链群激活质押和验证者押金。链群服务不接收独立的成员参与资产。

开始参与前，应先确认 Proposal 绑定的 Executor、行动创建数据、行动类型、当前业务轮次、所需资产及退出条件。社区公开文档解释规则，链上事件与查询反映实际配置和状态。协议及行动规则的正式词义见 [LOVE20 协议文档](https://github.com/LOVE20BSC/docs/blob/main/index.md) 和 [正式术语表](https://github.com/LOVE20BSC/docs/blob/main/GLOSSARY.md)。

## 5. 提案激励和成员结算是两个步骤

社区当轮第一笔正数投票时，Core 按当时可用供应预留治理池和提案池。轮末按最终票数判断各提案当轮能否领取激励并计算金额。达到门槛后，绑定的 Proposal Executor 可以按 Core 规则调用 Mint。对于三个内置 Executor，首次有效成员或角色结算时铸造整笔提案激励到 Executor，再由 Executor 按自己的分配规则结算份额。后续份额从 Executor 已持有的激励余额支付。

查询到待铸造金额不代表代币已自动到账。达到相应铸造阶段后，持有人仍需调用对应 Executor 的结算入口。已铸造金额、待铸造金额和需要销毁的部分，按行动类型提供不同查询与事件。

## 开发者入口

Core 提案字段和回调 ABI 以 Core 的 [`ISubmit.sol`](https://github.com/LOVE20BSC/core/blob/main/src/interfaces/ISubmit.sol) 与 [`IProposalExecutor.sol`](https://github.com/LOVE20BSC/core/blob/main/src/interfaces/IProposalExecutor.sol) 为准。Action 行为规格从 [Action 规格入口](specs/README.md) 开始，本仓具体 ABI 以 [`src/interfaces/`](../src/interfaces) 为准。实现与验收应同时核对相关 Executor 源码和测试。
