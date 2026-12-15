# 安装与更新 Jack's Tokei

[返回首页](README.md) · [最新版本](https://github.com/kkklBJ/tokei/releases/latest)

支持 macOS 13 及以上的 Apple Silicon 和 Intel Mac。采集器需要 Python 3，建议使用 [Python 3.11 或更新版本](https://www.python.org/downloads/macos/)。在终端运行 `python3 --version` 可以查看已安装的版本。

## 首次安装

1. 下载 [Jacks-Tokei.dmg](https://github.com/kkklBJ/tokei/releases/latest/download/Jacks-Tokei.dmg)。
2. 如果已安装原版 Tokei，先关闭它的开机启动并退出。两版共用 `~/.tokei` 的账本和配置，同时运行可能互相覆盖数据。原版的更新检查不会切换到 Jack's Tokei。
3. 打开 DMG，将 **Jack's Tokei.app** 拖入「应用程序」，推出磁盘镜像，再从「应用程序」打开。
4. 点击菜单栏图标查看[今日概览](README.md#怎么读看板)。如果某个工具没有数据显示，先确认本机有该工具在所选日期的记录。账号额度查询选项在「设置 → 隐私与额度」。

## 首次打开受阻

当前安装包使用临时签名，未经 Apple 公证。若系统阻止首次打开，请确认安装包来自本项目的 GitHub 发布页。确认信任后，可在「系统设置 → 隐私与安全性」中选择「仍要打开」。公司设备请遵循 IT 管理要求。

## 更新已安装的版本

正式版启动时检查更新，之后每 6 小时检查一次。也可以打开「设置」，点击版本号旁的「检查更新」，有新版本时点击「升级到…」。应用会校验下载来源、文件完整性、包标识和签名，再替换并重启。

如果应用内更新失败，可在能访问 GitHub 时手动下载新版，退出旧版，再将新应用拖入「应用程序」覆盖。保留 `~/.tokei` 即可继续使用原有账本。
