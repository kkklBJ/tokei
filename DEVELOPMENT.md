# Jack's Tokei 开发与维护

[项目首页](README.md) · [本地构建](#本地构建) · [回归测试](#回归测试) · [分支与上游](#分支与上游) · [版本与发布](#版本与发布)

## 从哪里开始

Mac 菜单栏应用用 SwiftUI 和 AppKit 展示数据，Python 采集器负责读取各工具的使用记录和维护账本。排查数值差异时，沿着「原始记录 → 采集结果 → Swift 解码与聚合 → 界面」逐层对照。

| 要改的内容 | 主要入口 |
| --- | --- |
| 工具适配、Token 去重、缓存计费、账本 | [usage.30s.py](usage.30s.py)、[价格表](pricing.json)、[价格覆盖](pricing_overrides.json) |
| 采集调度、缓存和快照解码 | [DataLoader.swift](Tokei/Sources/Tokei/DataLoader.swift)、[Model.swift](Tokei/Sources/Tokei/Model.swift) |
| 菜单栏与面板生命周期 | [main.swift](Tokei/Sources/Tokei/main.swift)、[PanelView.swift](Tokei/Sources/Tokei/PanelView.swift) |
| 今日概览、卡片排序和分模型速度 | [TodayOverview.swift](Tokei/Sources/Tokei/TodayOverview.swift)、[UsageCardOrdering.swift](Tokei/Sources/Tokei/UsageCardOrdering.swift)、[CodexOutputRate.swift](Tokei/Sources/Tokei/CodexOutputRate.swift) |
| 额度周期、历史存储、曲线计算和交互 | [QuotaDetail.swift](Tokei/Sources/Tokei/QuotaDetail.swift)、[Store](Tokei/Sources/Tokei/QuotaHistoryStore.swift)、[Projection](Tokei/Sources/Tokei/QuotaHistoryProjection.swift)、[View](Tokei/Sources/Tokei/QuotaHistoryView.swift) |
| 应用更新与下载校验 | [Updater.swift](Tokei/Sources/Tokei/Updater.swift)、[UpdateSecurity.swift](Tokei/Sources/TokeiUpdateSecurity/UpdateSecurity.swift) |

统计口径另见[输出速度](docs/output-speed.md)、[自动核价](docs/automatic-pricing.md)和[应用活跃统计](docs/activity-statistics.md)。[上游 README 快照](UPSTREAM.md)和 `docs/` 内的历史迁移记录用于查背景，安装和发布以本项目的[安装指南](INSTALL.md)和本文为准。

## 本地构建

在 macOS 上准备 Python 3（建议 3.11+）、Swift 5.9+ 和兼容的 macOS SDK。以下命令均从仓库根目录执行。只检查 Swift 编译时用以下命令。

```bash
swift build --package-path Tokei -c release --product Tokei
```

需要验证应用包、资源和设置中的版本信息时，执行本地打包。默认构建 Apple Silicon 和 Intel 通用包，Apple Silicon 本机快速验证可额外设置 `TOKEI_ARCHS=arm64`。

```bash
TZ=Asia/Shanghai TOKEI_LOCAL_BUILD=1 bash Tokei/package.sh
```

[打包脚本](Tokei/package.sh)生成 `Tokei/Jack's Tokei.app` 和 `Tokei/Jacks-Tokei.dmg`，会覆盖同名构建产物。缺少 SwiftUI 宏插件时，请使用完整 Xcode 对应的工具链。

日常调整、修复和新功能先在本机迭代，**保留正式版本号**。每次本地打包更新修订时间，在设置中核对北京时间，精确到分钟，例如 `2026.12.15 14:30`。本地版跳过自动更新检查，仍支持手动检查。只改文档无需重新打包。

## 回归测试

按影响范围选择测试。下面每一行都可单独运行，涉及 Swift 的检查需要 macOS 工具链。

```bash
PYTHONPATH=tests python3 -m unittest test_token_accounting test_speed_basis test_codex_output_rate
PYTHONPATH=tests python3 -m unittest test_quota_cycles test_quota_history test_quota_detail_model
PYTHONPATH=tests python3 -m unittest test_usage_card_sorting.UsageCardSortingTests.test_native_card_ordering test_localization
PYTHONPATH=tests python3 -m unittest test_updater_security test_packaging
```

### 持续集成

日常推送到 main 和 PR 按改动范围触发检查。纯文档修改不触发应用回归。

| 改动 | 自动检查 |
| --- | --- |
| 采集器、价格、共享脚本和测试 | Core 快测覆盖采集、价格、账本、额度、安装、打包和共享 JS，无需安装前端依赖 |
| macOS 源码、资源和 Swift 测试 | Debug 编译应用。修改发布版本所在的 Updater.swift 也会触发 Core 快测 |
| Grok Bot 凭据辅助程序、钥匙串、打包脚本或相关采集逻辑 | 额外运行 620 秒临时钥匙串升级验收 |
| Windows | 仅在 Actions 手动运行 CI · Windows，包含全量测试、前端、Rust 和安装包 |

在 Actions 手动运行 Core 或 macOS 时，默认勾选 full 进行完整回归。macOS 勾选 extended 可改用 Apple Silicon 跑全套测试，并加测 macOS 15 和 26 的钥匙串。

- 仅当 GitHub 托管 Intel 主机触发[已知 Metal 断言](https://github.com/actions/runner-images/issues/15251)时，相关渲染用例标为跳过并写入任务摘要。发布前必须在实体 Mac 对同一提交执行 `PYTHONPATH=tests python3 -m unittest test_usage_summary test_doubaowork_model test_quota_history.QuotaHistoryTests.test_range_switch_does_not_show_old_curve_during_animation`，确认三项均通过且没有跳过。
- 本地完整回归使用 Python 3.12 虚拟环境，安装 `cryptography==50.0.1 zstandard==0.25.0`，在 windows 目录执行 `pnpm install --frozen-lockfile` 和 `pnpm test`，回根目录执行 `python -m unittest discover -s tests` 和 `node --test tests/test_doubaowork_quota_js.cjs`。真实钥匙串验收只在一次性 CI 主机运行。

### 统计与历史数据

1. 优先用合成样本复现。改统计逻辑前备份账本 `ledger.json`、额度历史 `quota_history.json` 和归档 `quota_history_archive.json`，涉及迁移时一并保存相关缓存与配置。备份留在仓库外。
2. 原版和本版共用 `~/.tokei`。停止可能同时写入的采集入口，给新旧版本各准备一份相同的隔离副本。核对实际读写路径，避免测试写回真实目录或同步到其他设备。
3. 固定时间范围、时区和数据源，逐日比较 Token、缓存拆分、等值费用、额度周期边界及最早可见历史。逐项解释差异，并验证重复采集不会重复入账。

### 界面与性能

- 用同一组样本检查多工具、多模型、缺少速度或额度、无数据几种状态。新增界面文案沿用 `L("中文")`，同步[英文资源](Tokei/Localization/en.lproj/Localizable.strings)。
- 额度图检查指针缩放、平移、悬停读数、重置跳变与采样空档。显示平滑不能改变原始读数、消耗统计或周期预估。
- 分别观察弹窗打开、关闭和重新打开。收起后菜单栏仍需更新，隐藏图表应停止额外计算。重新打开应显示最新快照。

## 分支与上游

- `origin` 指向 [kkklBJ/tokei](https://github.com/kkklBJ/tokei)，日常维护和正式发布都以 `main` 为准。[旧 main 归档](https://github.com/kkklBJ/tokei/tree/archive/legacy-main)仅用于追溯。早期发行分支 `codex/jacks-tokei` 已停止日常维护。
- `upstream` 指向 [cclank/tokei](https://github.com/cclank/tokei)。优先移植可单独验证的统计修复和性能优化，保留今日概览、分模型速度和额度交互。记录来源提交、影响范围及回归结果。
- 给上游贡献时，从更新后的 `upstream/main` 创建独立的 `codex/` 分支。每个 PR 只解决一个问题，附复现步骤和验证结果，排除个人定制、品牌和发布配置。
- 提交前核对提交邮箱、暂存差异和新增文件。私有记录放在已忽略的 `docs/local/`。日志、个人用量、真实截图、凭据、私有配置和本地备份均不得公开。

## 版本与发布

**只有项目负责人明确确认本次发版后，才更新正式版本号、创建或推送版本标签、发布 GitHub Release。** 完成功能、通过测试、安装到本机或同步到远端都不代表已获发版授权。

| 发布内容 | 版本规则 | 示例 |
| --- | --- | --- |
| Bug 修复 | 递增补丁号 | `1.1.0 → 1.1.1 → 1.1.2` |
| 一批新功能 | 递增次版本号，补丁号归零 | `1.1.2 → 1.2.0` |
| 重大不兼容变更 | 单独确认后递增主版本号 | `1.2.0 → 2.0.0` |

1. 核对 `origin`、`main`、已有标签和 Release，避免重复发布。修改 [Updater.releaseTag](Tokei/Sources/Tokei/Updater.swift) 为 `vX.Y.Z`，核对本次提交范围并按[持续集成](#持续集成)完成真机渲染复测。
2. 将发布提交同步到 `origin/main`，等待同一提交的 Core 快测和 macOS 检查全部通过，逐项核查失败原因，再在该提交上创建同名标签。[发布工作流](.github/workflows/jacks-tokei.yml)复查同一提交的 main 检查，并行运行 Linux 与 macOS 全量回归、Python 3.14 压缩测试、钥匙串升级验收及通用包构建。所有必需任务通过才能发布，Windows 不参与。**向 origin 推送该标签会自动发布**，仅推送本次标签。手动运行工作流只生成测试包。根目录的 `release.sh` 面向原版发布渠道，勿用于 Jack's Tokei。
3. 等待构建和发布任务完成，核对 [Releases](https://github.com/kkklBJ/tokei/releases) 中的标签、通用包 `Jacks-Tokei.dmg` 和 `latest.json`。下载并试装，确认更新元数据指向同一版本并匹配安装包，验证旧正式版能发现更新。
