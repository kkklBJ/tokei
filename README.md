# Jack's Tokei

在 Mac 菜单栏查看 AI 工具用量。基于 [cclank/tokei](https://github.com/cclank/tokei) v1.0.50，移植了 v1.0.60 的部分修复，独立维护 macOS 版本。

**[下载最新通用 DMG](https://github.com/kkklBJ/tokei/releases/latest/download/Jacks-Tokei.dmg)** · [安装说明](INSTALL.md) · [更新记录和 SHA-256](https://github.com/kkklBJ/tokei/releases)

## 日常使用

- 今日概览按工具显示 Token、费用、速度和首 Token 等待时间。仅提供部分指标的工具会标明统计范围。金额按 API 价估算，与订阅实付不同。
- Codex、Claude Code 和采用周额度的 Grok 可在今日概览查看用满额度的预计 Token 总量。已用比例达到 3% 且有同一周期的有效读数和用量时显示，用本周期 Token 除以已用比例。模型和缓存命中率变化都会影响估算。
- 分模型查看生成速度和首 Token 等待时间中位数。数据来自本机日志。
- 额度轨迹支持指针缩放、平移与最多 30 天历史。小幅下降显示平滑趋势，悬停查看原始读数，1 小时视图显示精确阶梯。虚线表示采样空档。
- 关闭弹窗后暂停额外图表刷新。菜单栏仍会采集数据。

## 安装和升级

macOS 13+，需要 Python 3。首次请下载 DMG，把应用拖入 Applications。当前安装包使用临时签名，未公证。与原版共享本地数据目录，初次切换请先退出旧应用，避免两个版本同时写入。旧版无法自动切换到本发行渠道。

启动和运行期间每 6 小时从本仓库检查版本。点击升级后应用校验下载来源、SHA-256、包标识和签名，再替换并重启。GitHub 不可用时请手动更新。基础活跃统计默认关闭，价格和已开启的额度查询可能联网。

## 维护

Jack's Tokei 在 `main` 上维护和发布。旧版代码保存在 [archive/legacy-main](https://github.com/kkklBJ/tokei/tree/archive/legacy-main)。运行 `bash Tokei/package.sh` 构建通用 DMG。发布前修改 Updater.swift 中的 releaseTag，在 `main` 的发布提交上创建并推送相同的 vX.Y.Z 标签后由 GitHub Actions 测试、构建并发布。手动运行工作流只生成测试包。

感谢原作者 cclank 及所有贡献者。[MIT 许可](LICENSE) · [Zstandard 许可](LICENSE-ZSTD) · [上游项目说明](UPSTREAM.md)
