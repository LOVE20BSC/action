# LOVE20BSC Action

社群通过 Core 提案选择行动规则。行动执行器按这些规则记录成员参与情况、计算贡献并分配激励。

本仓内置 LP 行动、链群行动和链群服务三种执行器。开发新行动时，还可以复用链群管理、成员关系和[链群参与合约](docs/specs/07-group-join.md)。

## 从你要做的事开始

| 目标 | 阅读入口 |
| --- | --- |
| 参与或治理行动 | [行动总览与参与规则](https://love20bsc.github.io/docs/extensions/action/) · [术语表](https://love20bsc.github.io/docs/GLOSSARY.html) |
| 设计新的行动或激励分配方式 | [如何开发一种新行动](https://love20bsc.github.io/action/developing-an-action.html) |
| 查找行动规则和合约职责 | [行动模型](https://love20bsc.github.io/action/specs/00-action-model.html) · [开发规格索引](docs/specs/README.md) |
| 核对合约实现 | [源码](src/) · [接口](src/interfaces/) · [测试](test/) · [集成测试](test/integration/) |
| 部署和核对合约 | [部署手册](https://love20bsc.github.io/action/deploy/) · [网络配置](script/network/) |

## 本地构建与测试

本仓使用 Foundry 1.8.1，[编译配置](foundry.toml)指定 Solidity 0.8.37。用 Git 克隆仓库后，在仓库根目录运行以下命令。

```sh
git submodule update --init --recursive
forge build --force --deny warnings
forge build --sizes
forge test --summary
```

Core 接口以本仓固定的 `lib/core` 版本为准。`libs` 和 OpenZeppelin Contracts 通过 Core 的子模块引入。直接依赖版本见 [foundry.lock](foundry.lock)，导入路径见 [remappings.txt](remappings.txt)。

[持续集成流程](.github/workflows/ci.yml)还包含静态检查、部署脚本测试和事件校验。
