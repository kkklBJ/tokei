<div align="center">
  <img src="windows/src-tauri/icons/128x128.png" width="84" alt="">
  <h1>Jack's Tokei</h1>
  <p>在 Mac 菜单栏里看 AI 用量、生成速度和剩余额度。</p>
  <p><strong><a href="https://github.com/kkklBJ/tokei/releases/latest/download/Jacks-Tokei.dmg">下载 macOS 通用版 ↓</a></strong>　·　<a href="INSTALL.md">安装与更新</a>　·　<a href="https://github.com/kkklBJ/tokei/releases">版本记录</a></p>
  <p>macOS 13 或更高版本　·　Apple Silicon 和 Intel　·　需要 Python 3</p>
</div>

## 为什么做这个版本

一天里用过几个模型，想知道哪个响应更快、今天花了多少 Token、这周的额度大概能用多少 Token，往往得在几个页面之间来回切换。

Jack's Tokei 基于 [Tokei（知度）](https://github.com/cclank/tokei)，把这些日常会一起看的数据放进了**今日概览**。点开菜单栏就能看到各工具的用量，想追查某次下降或比较不同模型，再点进图表。

## 快速开始

**交给 Coding Agent 安装** · 点击代码块右上角的复制按钮，将整段内容发给能操作本机终端的 Agent。

```text
请按以下指南在这台 Mac 上安装并启动 Jack's Tokei 最新正式版。
https://github.com/kkklBJ/tokei/blob/main/INSTALL.md
如需我授权，请告诉我在哪里点击。完成后请确认进程正在运行，并告知版本和安装位置。
```

首次启动若被 macOS 拦截，按[首次打开授权步骤](INSTALL.md#首次打开受阻)在系统设置中确认即可，无需在终端输入密码。

桌面版安装入口是 [scripts/install_macos.py](scripts/install_macos.py)。根目录的 `install.sh` 仅用于部署远程采集器。

### 手动安装

1. [下载 DMG](https://github.com/kkklBJ/tokei/releases/latest/download/Jacks-Tokei.dmg)，将 **Jack's Tokei.app** 拖入「应用程序」。如果在用原版，请先退出并关闭它的开机启动，两版共用 `~/.tokei`。
2. 从「应用程序」打开，点击菜单栏图标，选择「今日」。应用从支持的工具读取本机使用记录。只有会话数或额度的工具会标明统计范围。
3. 想查某一天的消耗，点「每日 Token」。想看某次任务前后的余量，点「周额度剩余」。需要查询账号额度时，在「设置 → 隐私与额度」查看对应工具的选项。

安装包使用临时签名，未经 Apple 公证。首次打开受阻或从原版切换，请看[安装指南](INSTALL.md)。

## 怎么读看板

| 想了解什么 | 在哪里看 |
| --- | --- |
| 今天用了多少，折合多少钱？ | **今日概览**按工具列出 Token 总量、输入、缓存读、输出和等值 API 金额。金额按 API 价格估算，订阅实付以账单为准。 |
| 是首字等得久，还是输出慢？ | **生成速度**按模型对照本机近一小时和今日均速。TTFT 中位数表示等到首个 Token 的典型耗时。样本取决于工具日志。 |
| 额度什么时候降得最快？ | **额度轨迹**支持在指针处双指缩放、横滑平移，最多回看 30 天。悬停查看实测值，切到 1 小时看原始阶梯。虚线表示采样空档。 |
| 这一周大概能用多少 Token？ | **周额度预估**显示本周期用满时的预计总量。点开可查看本周期已用量和历史周期。 |

例如，本周期已用 **6000 万 Token**，消耗了 **5%** 的周额度，推算整周期约为 **12 亿 Token**。这个数包含已经用掉的 6000 万。换模型或缓存命中率变化，预估也会变。

Codex、Claude Code 和采用周额度的 Grok 支持这项预估。已用比例达到 **3%**，且有效额度读数与用量属于同一周期时才显示。

Codex 周额度回满后，空闲时预计重置时间可能持续后移。额度周期会合并有连续满额证据且没有 Token 消耗的空闲段。其余不足一天、用量和额度消耗均为零的历史记录默认折叠，可在列表下方展开。发生过消耗的短周期仍保留。

### Codex 积分

在「额度周期」的「全部」或「Codex」下可查看积分余额、今日和近 7 天净消耗。只有 5 小时或周额度的有效读数显示剩余 0% 时，今日概览才会显示积分栏。净消耗按可用读数的余额净下降计算，充值会抵消同期扣分。首次升级会分批读取本机同账号的近期会话，回填期间或读数不足时显示横线。积分统计仅保存在本机。

**6.3 Astra 预估**只计算剩余积分能支持的 Token，另有的订阅额度单独显示。按本机最近 7 个自然日（含今天）GPT-6.3 Astra 的实际用量加权，每百万普通输入、缓存读取、输出分别按 200、10、1,000 积分估算，推理已包含在输出中。费率来自历史扣分样本，计费变化或缓存命中率变化都会影响结果。

## 和原版有什么区别

这个 macOS 版本从上游 [v1.0.50](https://github.com/cclank/tokei/tree/v1.0.50) 分出，选取了 [v1.0.60](https://github.com/cclank/tokei/tree/efce938073467f3fec10393ed31e7327fd25ae12) 的部分修复。相对分出时的版本，主要变化有三处。

- **少切页面**。有 Token 数据的工具共用今日概览布局。当天 Token 用量最高的可见工具排在首位。Codex、Claude Code 或 Gemini 排在首位时，可以在同一张卡片上查看分模型速度、该工具的额度走势和全部工具的每日 Token。Gemini 额度来自 Antigravity，历史从首次有效读数开始积累。
- **更容易回看历史**。额度图可以连续缩放和平移。小幅下降画成平滑趋势，保留重置跳变和采样缺口，统计仍使用原始读数。
- **减少后台工作**。收起弹窗后暂停额外的图表刷新，菜单栏继续采集用量。

Jack's Tokei 从本仓库检查更新。原版用户首次切换需要手动安装。需要 Windows 版或想了解上游最新功能，请访问[原项目](https://github.com/cclank/tokei)。

## 数据与隐私

账本和配置保存在本机的 `~/.tokei`。检查更新、[自动核价](docs/automatic-pricing.md)及已开启的额度查询可能联网。[应用活跃统计](docs/activity-statistics.md)默认关闭，升级时保留已有选择。

[速度统计口径](docs/output-speed.md) · [开发与维护](DEVELOPMENT.md) · [反馈问题](https://github.com/kkklBJ/tokei/issues)

感谢 [cclank](https://github.com/cclank) 和 Tokei 的所有贡献者。项目采用 [MIT 许可](LICENSE)，另见 [Zstandard 许可](LICENSE-ZSTD)。
