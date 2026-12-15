# 安装与更新 Jack's Tokei

[返回首页](README.md) · [最新版本](https://github.com/kkklBJ/tokei/releases/latest) · [手动安装](#手动安装)

支持 macOS 13 及以上的 Apple Silicon 和 Intel Mac。采集器需要 Python 3，建议使用 [Python 3.11 或更新版本](https://www.python.org/downloads/macos/)。在终端运行 `python3 --version` 可以查看已安装的版本。

## 交给 Coding Agent 安装

复制下方整段提示词，发给能操作这台 Mac 终端的 Agent。只在远端容器运行的 Agent 无法安装到你的 Mac。若从安装包内阅读本文，请以 [在线指南](https://github.com/kkklBJ/tokei/blob/main/INSTALL.md) 为准。

```text
请按以下指南在这台 Mac 上安装并启动 Jack's Tokei 最新正式版。
https://github.com/kkklBJ/tokei/blob/main/INSTALL.md
如需我授权，请告诉我在哪里点击。完成后请确认进程正在运行，并告知版本和安装位置。
```

### Agent 执行步骤

目标是安装 `kkklBJ/tokei` 发布的 **macOS 桌面版**。无需克隆仓库、编译源码、登录 GitHub 或提供 API Key。根目录的 `install.sh` 会部署远程采集器，请勿执行。

1. 确认是在目标 Mac 的当前登录用户下执行。使用系统或 Homebrew 的 Python 3.8 及以上版本，缺少时见下方处理表。
2. 如果已经在本仓库的最新 `main` 根目录，运行 `python3 -I scripts/install_macos.py`。只有网页链接时，在终端运行下面的完整命令。两种方式选一种。
3. 检查退出状态和最后一行。只有退出码为 0 且显示 `RUNNING` 才能报告已启动。如果用户明确只要安装、不启动，可以给脚本加 `--no-launch`。

```bash
(
  set -eu
  py=""
  for candidate in /opt/homebrew/bin/python3 /usr/local/bin/python3 /usr/bin/python3; do
    if [ -x "$candidate" ]; then
      py="$candidate"
      break
    fi
  done
  if [ -z "$py" ] || { [ "$py" = /usr/bin/python3 ] && ! xcode-select -p >/dev/null 2>&1; }; then
    echo "BLOCKED 请先安装 Python 3，参见下方处理表。" >&2
    exit 1
  fi
  work="$(mktemp -d)"
  trap 'rm -f "$work/install_macos.py"; rmdir "$work"' EXIT
  curl -q -fsSL --proto '=https' --proto-redir '=https' --retry 2 --max-time 60 \
    https://raw.githubusercontent.com/kkklBJ/tokei/main/scripts/install_macos.py \
    -o "$work/install_macos.py"
  "$py" -I "$work/install_macos.py"
)
```

[安装脚本](scripts/install_macos.py)会自动下载最新正式版，核对版本、来源、完整性和应用签名，挂载镜像并复制应用，最后推出镜像并启动。优先使用 `/Applications`，首次安装时若不可写就使用 `~/Applications`。无需 sudo，不会清空 `~/.tokei`。

| 输出或情况 | Agent 应如何处理 |
| --- | --- |
| `INSTALLED` 或 `CURRENT` | 已安装，或现有正式版相同或更新。默认继续等待 `RUNNING`。重复执行同一命令不会降级。 |
| `RUNNING` | 返回版本号和安装位置，提示用户点击菜单栏图标。进程运行只说明启动成功，工具用量还取决于本地记录和读取权限。 |
| 缺少 Python、只有虚拟环境或系统提示安装开发者工具 | 应用依次查找 `/opt/homebrew/bin/python3`、`/usr/local/bin/python3` 和 `/usr/bin/python3`。已有 Homebrew 且允许安装依赖时可执行 `brew install python` 后重试。否则说明需要安装 [Python 3](https://www.python.org/downloads/macos/)。 |
| 原版 Tokei 正在运行 | 两版共用数据目录。先关闭原版开机启动并正常退出，再重试。不要强杀进程、删除旧账本或自行配置同步。 |
| 已有旧版 Jack's Tokei | 运行中可用应用内更新，或正常退出后重试。替换成功后 `PREVIOUS` 指向旧副本。脚本遇到本地修订版、同名异常文件或多份安装会停止。 |
| 下载失败或校验失败 | 检查网络能否访问 GitHub、raw.githubusercontent.com 和发布附件。重试仍失败时报告具体错误，不改用第三方镜像或跳过校验。 |
| `BLOCKED`、退出码非零或启动未确认 | 保留已安装应用，按错误提示处理。若 macOS 拦截，请用户完成[首次打开授权](#首次打开受阻)，再运行同一命令核验。不要关闭 Gatekeeper 或移除隔离属性。 |

## 手动安装

1. 下载 [Jacks-Tokei.dmg](https://github.com/kkklBJ/tokei/releases/latest/download/Jacks-Tokei.dmg)。
2. 如果已安装原版 Tokei，先关闭它的开机启动并退出。两版共用 `~/.tokei` 的账本和配置，同时运行可能互相覆盖数据。原版的更新检查不会切换到 Jack's Tokei。
3. 打开 DMG，将 **Jack's Tokei.app** 拖入「应用程序」，推出磁盘镜像，再从「应用程序」打开。
4. 点击菜单栏图标查看[今日概览](README.md#怎么读看板)。如果某个工具没有数据显示，先确认本机有该工具在所选日期的记录。账号额度查询选项在「设置 → 隐私与额度」。

## 首次打开受阻

**授权在 Mac 的系统界面完成。** 本项目的安装脚本不需要 `sudo`。你无需手动输入终端命令，也不要把密码发给 Agent。

如果菜单栏已经出现 Jack's Tokei 图标，就不需要额外授权。当前安装包使用临时签名，未经 Apple 公证。若系统提示无法验证开发者或无法检查 App 是否包含恶意软件，请先确认安装包来自[本项目的发布页](https://github.com/kkklBJ/tokei/releases/latest)，且你信任该来源。

1. 如果弹窗有「打开」按钮，确认应用名称后点击「打开」。成功启动后直接跳到第 4 步。若系统阻止打开，先关闭提示。
2. 点击屏幕左上角的 **苹果菜单 → 系统设置 → 隐私与安全性**，向下滚动到「安全性」，找到 Jack's Tokei 旁的 **「仍要打开」**。该按钮在尝试打开后约一小时内有效。超时可从「应用程序」再次双击应用。
3. 如果系统要求验证身份，请在 **macOS 系统弹窗** 中输入自己的 Mac 登录密码，点击「好」。若再次出现确认提示，点击「打开」。
4. 告诉 Agent「已确认，请继续检查」。Agent 重新运行安装命令，看到 `RUNNING` 后再报告启动成功。

若系统明确提示应用已损坏、会损害电脑或包含恶意软件，请停止安装。公司设备若受管理策略限制，请联系 IT。详见 [Apple 的首次打开说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)。

## 更新已安装的版本

正式版启动时检查更新，之后每 6 小时检查一次。也可以打开「设置」，点击版本号旁的「检查更新」，有新版本时点击「升级到…」。应用会校验下载来源、文件完整性、包标识和签名，再替换并重启。

如果应用内更新失败，可在能访问 GitHub 时手动下载新版，退出旧版，再将新应用拖入「应用程序」覆盖。保留 `~/.tokei` 即可继续使用原有账本。
