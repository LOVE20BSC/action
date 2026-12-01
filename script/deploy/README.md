# Action 合约部署指南

Action 维护 `LpExecutor`、`GroupActionExecutor`、`GroupServiceExecutor` 三类提案执行合约，依赖 `core`。Proposal 直接绑定一个 Executor，由 Executor 自己维护业务状态和分阶段逻辑。部署前须先在目标网络按 `dex → core` 顺序完成被依赖方的部署与验收。

## 目录结构

```
script/
├── deploy/
│   ├── one_click_deploy.sh        # 一键部署入口（纯编排，不载入任何环境文件）
│   ├── 11_deploy.sh               # 合约部署与地址记录（自载入部署输入）
│   ├── 21_check.sh                # 部署正确性校验（自载入校验文件）
│   ├── 31_verify.sh               # 合约开源验证（自载入网络、参数与地址文件）
│   ├── DeployAction.s.sol         # Foundry 部署脚本
│   └── README.md
└── network/
    ├── verifier.params            # 开源验证端点与跳过链（所有网络共用一份）
    └── anvil31337_dev/            # 本地 anvil · dev
        ├── .account               # 账户与私密配置（已 gitignore）
        ├── network.params         # 网络参数
        ├── addresses.core.params  # core 已部署地址（跨库依赖，从 core 复制）
        └── addresses.action.params # 本协议已部署地址（3 个 Executor 与 6 个链接库，部署成功后自动写入）
```

## 部署前准备

### 1. 按依赖顺序部署被依赖方

Executor 的可信地址根来自 Core 的 `Mint` 与 `Stake`。`LpExecutor` 和 `GroupActionExecutor` 的构造函数接收 `Mint`，共享的 Executor 基类再从 `Mint` 及其派生合约读取 `SUBMIT_ADDRESS`、`VOTE_ADDRESS`、`STAKE_ADDRESS`、`MEMBER_NFT_ADDRESS`、`PHASE_ADDRESS`。`GroupServiceExecutor` 的构造函数接收 `GroupActionExecutor`，先读取它的 `MINT_ADDRESS()`，再构造同一组 Core 绑定。`Stake` 额外提供 `PAIR_FACTORY_ADDRESS()` 与 `LAUNCH_ADDRESS()`。

```bash
# 1) dex（core 的依赖）：WETH / Factory / Router
cd dex && ./script/deploy/one_click_deploy.sh anvil31337_dev

# 2) core：8 个核心合约（写入 core/script/network/<net>/addresses.core.params）
cd core && ./script/deploy/one_click_deploy.sh anvil31337_dev
```

### 2. 复制 core 地址

把 `core/script/network/anvil31337_dev/addresses.core.params` 复制到 `action/script/network/anvil31337_dev/addresses.core.params`（当前文件已内含来源注释）。core 重新部署后只需重新复制该文件，不得在 action 配置里手工转抄单个地址。

### 3. 配置账户信息

创建 `script/network/<network>/.account`（此文件已被 `.gitignore` 忽略，且为必需文件）：

```bash
KEYSTORE_ACCOUNT=anvil_account
ACCOUNT_ADDRESS=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
KEYSTORE_PASSWORD=anvil
ETHERSCAN_API_KEY=  # 实际开源验证时必填，本地跳过无需填写
```

本地链与公共网络统一走 keystore 签名，不提供 `--unlocked` 回退。`KEYSTORE_PASSWORD` 非空时部署全程无交互；留空或未配置时由 macOS `osascript` 弹窗读取。`one_click_deploy.sh` 入口把密码只解析一次（先重置、再读 `.account`、最后才交互）并导出给全部部署步骤，多模块仓库不会重复弹窗；单独运行某个部署步骤时，该步骤按环境变量、`.account`、交互的顺序自行解析。入口不接受通过环境变量传入密码，`KEYSTORE_PASSWORD=xxx ./script/deploy/one_click_deploy.sh <net>` 中的值会被入口重置，避免上次运行的残留密码被静默复用。非交互场景请把密码写进 `.account` 的 `KEYSTORE_PASSWORD`。非 macOS 环境没有 `osascript`，必须填写该项，脚本会在缺失时明确报错。

密码不会出现在进程参数里。`11_deploy.sh` 把 `KEYSTORE_PASSWORD` 写入权限 600 的临时文件，用 `--password-file` 交给 forge，并在广播结束或脚本退出时删除。进程参数对本机所有用户可读，环境变量只对同一用户可读；`.account` 本身就是明文密码，同一用户已能直接读取，因此密码作为环境变量传递不会扩大泄露面。

### 4. 构造参数与行动参数

部署图如下：

```solidity
new LpExecutor(MINT_ADDRESS)
new GroupActionExecutor(MINT_ADDRESS)
new GroupServiceExecutor(GROUP_ACTION_EXECUTOR_ADDRESS)
```

上述地址在构造函数中固化为 immutable，部署后没有初始化入口。三个内置 Executor 可以复用共同实现与链接库，其他提案执行类型可以按自己的业务状态、参与方式和退出规则独立实现。链群行动每轮只有最终最高票验证者，不配置候补开放时段。部署入口为 `DeployAction.run()`，不需要 `action.params` 或 `GROUP_ACTION_SPLITS`。参与代币、质押数量、治理占比、最高扣罚比例等行动业务参数，在提案创建回调传入，规则见 [设计白皮书](../../docs/DESIGN_WHITEPAPER.md)。

## 设计约定：自包含步骤

每个步骤脚本统一使用 `<step>.sh <network>` 调用形式，自行加载自己需要的文件，步骤之间不 source 彼此的输入：

| 步骤 | 自行载入的输入 |
| --- | --- |
| `11_deploy.sh` | `network.params`、`addresses.core.params`、`.account`；读取本次广播生成的 `broadcast/DeployAction.s.sol/<chain-id>/run-latest.json`；写入 `addresses.action.params` |
| `21_check.sh` | `network.params`、`addresses.core.params`、`addresses.action.params`；存在时读取 `.account` 以支持私有 RPC；通过 `forge inspect` 读取本地构建产物，按 `immutableReferences` 回填链上 immutable 槽后做逐字节比对 |
| `31_verify.sh` | `.account`、`network.params`、`verifier.params`、`addresses.core.params`、`addresses.action.params`（后两者用于回填 Executor 构造参数与链接库地址） |

入口 `one_click_deploy.sh` 只做编排，依次运行三步，并在部署后校验失败时恢复上一次地址记录。新增合约或模块时新建 `one_click_deploy_<x>.sh` 与自己的步骤脚本、参数文件，对现有文件零改动。各模块的部署输入互不要求存在，不会因别的模块参数变动而失败。

`DeployAction.s.sol` 在广播前校验 `MINT_ADDRESS` 与 `STAKE_ADDRESS` 有代码，并核对以下绑定：

- `Mint.MEMBER_NFT_ADDRESS()`、`Mint.PHASE_ADDRESS()`、`Mint.VOTE_ADDRESS()`、`Mint.SUBMIT_ADDRESS()` 与 `addresses.core.params` 的记录一致
- `Stake.MEMBER_NFT_ADDRESS()`、`Stake.PHASE_ADDRESS()`、`Stake.VOTE_ADDRESS()` 与 Mint 派生图一致
- `Stake.LAUNCH_ADDRESS()` 与 `Mint.LAUNCH_ADDRESS()` 一致，且 `Launch.PAIR_FACTORY_ADDRESS()` 与 `Stake.PAIR_FACTORY_ADDRESS()` 一致
- `Vote.STAKE_ADDRESS()`、`Vote.SUBMIT_ADDRESS()`、`Vote.MEMBER_NFT_ADDRESS()`、`Vote.PHASE_ADDRESS()` 以及 `Submit.STAKE_ADDRESS()`、`Submit.MEMBER_NFT_ADDRESS()`、`Submit.PHASE_ADDRESS()` 与共享图一致

缺失合约、地址无代码或任一派生关系不一致时，预检会在广播前失败。`11_deploy.sh` 只做文件、链、账户与密码编排，不重复这些校验。

广播后 `_validateDeployment` 核对三个 Executor 的共享绑定：

- `MINT_ADDRESS()`
- `SUBMIT_ADDRESS()`
- `VOTE_ADDRESS()`
- `STAKE_ADDRESS()`
- `MEMBER_NFT_ADDRESS()`
- `PHASE_ADDRESS()`
- `GroupServiceExecutor.GROUP_ACTION_EXECUTOR_ADDRESS()` 指向本次部署的 `GroupActionExecutor`

`21_check.sh` 再独立读取链上状态，并额外核对：

- `Stake` 的 `MEMBER_NFT_ADDRESS()`、`PHASE_ADDRESS()`、`VOTE_ADDRESS()`、`LAUNCH_ADDRESS()`、`PAIR_FACTORY_ADDRESS()`、`ROUTER_ADDRESS()`
- `Launch.PAIR_FACTORY_ADDRESS()` 与 Stake 的配对工厂一致
- 三个 Executor 的六个共享 getter
- `LpExecutor.PAIR_FACTORY_ADDRESS()` 与 Stake 的配对工厂一致
- `GroupServiceExecutor.LAUNCH_ADDRESS()` 与 Stake 的 Launch 一致
- `GroupServiceExecutor.GROUP_ACTION_EXECUTOR_ADDRESS()` 指向本次部署的 `GroupActionExecutor`

## 部署流程

### 一键部署

```bash
cd action
./script/deploy/one_click_deploy.sh anvil31337_dev
```

该脚本依次调用以下单步骤脚本：

1. `11_deploy.sh` 载入部署输入并调用 forge 直接部署 3 个 Executor。Foundry 自动以 CREATE2 部署的 6 个链接库地址从本次 broadcast 产物提取、核对后一并写入地址文件
2. `21_check.sh` 载入校验文件，校验部署、绑定与运行时字节码
3. `31_verify.sh` 载入地址文件，对 3 个 Executor 与 6 个链接库做合约开源验证。默认执行，只有 `verifier.params` 的 `VERIFY_SKIP_CHAIN_IDS` 列出的链才跳过

链 ID、core 依赖地址、构造函数绑定或地址文件键集合任一不一致时，部署入口返回失败。`21_check.sh` 失败会恢复上一次已保存的地址文件，已经上链的广播无法撤销。若无旧地址文件，入口会删除本次新地址文件。广播后提取地址失败时，`11_deploy.sh` 保留部署日志并打印 broadcast 产物路径，便于手工恢复地址记录。

### 分步部署

任一步骤都可脱离入口单独执行：

```bash
# 部署并记录地址
./script/deploy/11_deploy.sh anvil31337_dev

# 校验部署、绑定与运行时字节码
./script/deploy/21_check.sh anvil31337_dev

# 合约开源验证
./script/deploy/31_verify.sh anvil31337_dev
```

`21_check.sh` 要求 `addresses.action.params` 的键集合恰好包含 3 个 Executor 地址与 6 个链接库地址。旧版地址键或缺失键会在任何链上校验前报出明确的键集合差异。

## 合约开源验证

部署完成后，在区块浏览器验证合约：

```bash
# 把 Etherscan API Key 填进 script/network/<network>/.account 的 ETHERSCAN_API_KEY
./script/deploy/31_verify.sh anvil31337_dev
```

`31_verify.sh` 用以下构造参数编码：

| 合约 | 构造参数 |
| --- | --- |
| `LpExecutor` | `MINT_ADDRESS` |
| `GroupActionExecutor` | `MINT_ADDRESS` |
| `GroupServiceExecutor` | `GROUP_ACTION_EXECUTOR_ADDRESS` |

`GroupActionExecutor` 的运行时字节码内嵌 4 个 GroupAction 链接库地址，`GroupServiceExecutor` 内嵌 2 个 GroupService 链接库地址。验证时脚本从 `addresses.action.params` 读取对应地址，并为每个库传一次 `--libraries`。缺少任一地址、地址格式错误或构造参数编码失败，脚本都会在任何验证请求之前中止。6 个链接库没有构造函数参数，也由脚本逐一提交验证。

使用 Etherscan V2 API Key。缺少 Key 或任何一份合约、库验证失败均返回非零。链列在 `verifier.params` 的 `VERIFY_SKIP_CHAIN_IDS` 时跳过并返回 0（`ETHERSCAN_VERIFIER_URL` 决定端点，`56` 与 `97` 不允许进入跳过名单）。`ETHERSCAN_API_KEY` 只从 `.account` 取值，步骤脚本载入该文件时文件值会覆盖调用方的同名环境变量，因此 `ETHERSCAN_API_KEY=xxx ./31_verify.sh` 不生效。

## 部署输出

部署成功后，合约地址自动写入 `script/network/<network>/addresses.action.params`：

```bash
LP_EXECUTOR_ADDRESS=0x...
GROUP_ACTION_EXECUTOR_ADDRESS=0x...
GROUP_SERVICE_EXECUTOR_ADDRESS=0x...
GROUP_ACTION_JOIN_LIBRARY_ADDRESS=0x...
GROUP_ACTION_MANAGER_LIBRARY_ADDRESS=0x...
GROUP_ACTION_VERIFY_LIBRARY_ADDRESS=0x...
GROUP_ACTION_REWARDS_LIBRARY_ADDRESS=0x...
GROUP_SERVICE_MEMBER_REWARDS_LIBRARY_ADDRESS=0x...
GROUP_SERVICE_RECIPIENTS_LIBRARY_ADDRESS=0x...
```

后 6 项是 `GroupActionExecutor` 与 `GroupServiceExecutor` 通过 `delegatecall` 调用的外部库，由 Foundry 在广播阶段自动以 CREATE2 部署。它们通常不出现在部署摘要中，`11_deploy.sh` 从本次运行写出的 `broadcast/DeployAction.s.sol/<chain-id>/run-latest.json` 的 `libraries` 字段提取。broadcast 产物须由本次运行生成，Executor 返回值须与部署摘要一致，6 个库须完整且无额外条目；任一检查失败时不写入地址文件。

`DeployAction.s.sol` 的部署顺序为 `LpExecutor(MINT_ADDRESS)` → `GroupActionExecutor(MINT_ADDRESS)` → `GroupServiceExecutor(GROUP_ACTION_EXECUTOR_ADDRESS)`。三个 Executor 的协议地址全部在构造函数中固化为 immutable，没有额外的初始化步骤。

## 校验内容

`21_check.sh` 只读链上状态并核对本地构建产物。`forge inspect` 会在本地编译并刷新 `out` 与 `cache`，但不会写地址文件。

- 3 个 Executor 均已部署（`cast code` 非空），运行时代码与构建产物在 immutable 槽回填后逐字节一致
- Stake 的 `MEMBER_NFT_ADDRESS()`、`PHASE_ADDRESS()`、`VOTE_ADDRESS()`、`LAUNCH_ADDRESS()` 与 core 地址记录一致
- Stake 的 `PAIR_FACTORY_ADDRESS()`、`ROUTER_ADDRESS()` 有代码，且 `Launch.PAIR_FACTORY_ADDRESS()` 与 Stake 的配对工厂一致
- 6 个链接库地址均已入账、链上有代码，运行时字节码与构建产物一致
- `GroupActionExecutor` 与 `GroupServiceExecutor` 的运行时比对分别使用 4 个与 2 个入账库地址
- 地址文件键集合恰好是 3 个 Executor 与 6 个链接库

部署后若修改过源码，`forge inspect` 会用当前产物比对，校验会失败。这时链上代码与工作区源码不一致，需要重新构建并确认是否重新部署。

## 安全注意事项

1. **敏感文件**：`.account` 已被 `.gitignore` 忽略，内含 Keystore 名称、账户地址与可选密码，绝不提交到仓库
2. **凭据传递**：密码经权限 600 的临时文件传给 forge（`--password-file`），不进入进程参数
3. **私钥管理**：生产环境建议使用硬件钱包或 Keystore
4. **参数检查**：部署前核对 core 地址与网络，行动业务参数在提案创建时配置
5. **测试先行**：生产部署前先在测试网完整测试部署、校验、开源验证与提案执行流程

## 本地回归

```bash
git submodule update --init --recursive
forge build
forge test
./script/deploy/one_click_deploy.sh anvil31337_dev
```

按依赖顺序先跑 `dex`、`core` 的一键部署，再跑本仓入口脚本，确认校验步骤全部通过、工作区无残留改动。

公开参数和地址会随仓库发布到 GitHub Pages。`network.params` 的 `RPC_URL` 只填公开节点；验证 API Key、密码和带凭据的私有 RPC 统一写入已忽略的 `.account`，其中 `RPC_URL` 可覆盖公开节点。部署步骤必需 `.account`；只读校验在它存在时读取；验证步骤仅在实际提交验证时要求其中的 `ETHERSCAN_API_KEY`，不接受环境变量补位。
