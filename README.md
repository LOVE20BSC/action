# LOVE20BSC Action

社群通过 Core 提案选择行动规则。提案绑定的执行器负责执行这些规则，确定成员如何参与、贡献如何计算，以及每位成员可以铸造多少代币。

本仓提供 LP 行动、链群行动和链群服务三个执行器，以及管理链群激活和成员归属的两个共享合约。

## 从你要做的事开始

| 目标 | 阅读入口 |
| --- | --- |
| 参与或治理行动 | [行动总览与参与规则](https://github.com/LOVE20BSC/docs/blob/main/extensions/action/index.md) · [协议术语](https://github.com/LOVE20BSC/docs/blob/main/GLOSSARY.md) |
| 设计新的行动或激励分配方式 | [从最小执行器开始](docs/developing-an-action.md) |
| 独立实现或复核合约 | [行动模型](docs/specs/00-action-model.md) · [合约与规格索引](docs/specs/README.md) · [接口](src/interfaces/) |
| 部署和核对合约 | [部署手册](script/deploy/README.md) |

## 本地构建与测试

使用 Foundry 1.8.1 和 Solidity 0.8.37。克隆仓库后在仓库根目录运行以下命令。

```sh
git submodule update --init --recursive
forge build --force --deny warnings
forge build --sizes
forge test
```

Core 接口以本仓固定的 `lib/core` 版本为准。`libs` 和 OpenZeppelin 通过其嵌套子模块引入。更新依赖时同步核对 [foundry.lock](foundry.lock) 和 [remappings.txt](remappings.txt)，并运行完整测试。

[集成测试](test/integration/) · [合约开发规范](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/dev-standards.md) · [跨仓验收](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/acceptance.md)
