# Jack's Tokei 开发约定

本仓库维护 Jack's Tokei 的 macOS 版。产品行为见 [README](README.md)，代码入口、分支、测试和发布步骤见[开发指南](DEVELOPMENT.md)。

## 用户只想安装应用时

按 [INSTALL.md](INSTALL.md) 执行。已有仓库时在根目录运行 `python3 -I scripts/install_macos.py`，确认看到 `RUNNING`。不要运行根目录的 `install.sh`（远程采集器），无需构建、修改 Git 身份或设置同步。用户只要求介绍、检查或评估时不要直接安装。

## 开始开发

- 先用 `git status -sb` 核对分支和已有改动。自用版在 `main` 维护，`origin` 是 `kkklBJ/tokei`。保留用户和其他会话的改动，只提交本次相关文件。
- 按需移植上游改动，保留今日概览、分模型速度、TTFT 和额度图交互。向 `cclank/tokei` 贡献时从最新 `upstream/main` 单开分支，一个 PR 聚焦一个问题。
- `archive/local-uncommitted-20261215` 是仅存本机的草稿，禁止推送。不要批量推送分支或标签。提交前检查 Git 作者和提交者邮箱，使用本项目维护者的 GitHub noreply 地址。不要提交 `docs/local/`、个人日志、真实用量、凭据、私有配置或含这些信息的截图。

## 修改与验证

- 数据从根目录 `usage.30s.py` 经 `DataLoader.swift` 和 `Model.swift` 进入界面。改字段时同时检查旧账本、缓存和跨设备快照的兼容性。缺失数据与实际为零要分开处理。
- 原版与本版共用 `~/.tokei`，勿同时运行。优先用合成数据。改统计前备份账本和额度历史，按[隔离回归步骤](DEVELOPMENT.md#统计与历史数据)对比新旧版本的每日 Token、费用、周期和历史范围。
- 今日概览与详情复用统计结果。曲线平滑只影响绘制。新增图表订阅时检查 `Store.visibleUsageUpdates`，避免弹窗关闭后仍执行高频计算。
- 修改界面时检查多工具和缺数据场景，同步英文资源。按[改动范围选测](DEVELOPMENT.md#回归测试)。Swift 编译可在根目录运行 `swift build --package-path Tokei -c release --product Tokei`。
- 交付时说明实际验证结果、尚未覆盖的场景，以及是否已安装、推送或发布。不要把编译成功当作已安装。

## 本地迭代与发布

日常保留正式版本号。需要本地安装包时，在根目录运行以下命令，并在设置中核对北京时间修订时间，精确到分钟。

```bash
TZ=Asia/Shanghai TOKEI_LOCAL_BUILD=1 bash Tokei/package.sh
```

**只有用户明确确认本次发版后，才可修改 `releaseTag`、创建或推送版本标签、发布 Release。** 安装、同步代码或测试通过均不构成授权。先确认同一发布提交的 Core 快测、macOS 编译和真机渲染复测通过，再推标签。发布工作流会在上传正式版本前执行全量回归。Windows 仅手动触发。推送 `vX.Y.Z` 标签会自动发布，按[版本与发布](DEVELOPMENT.md#版本与发布)执行，勿运行原版 `release.sh`。
