# Changelog

格式参照 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本号遵循 [语义化版本](https://semver.org/lang/zh-CN/)。

## [0.1.0] - 未发布

第一个公开版本：只用源码和构建脚本发布，在本机构建出 ad-hoc 签名的 `.app`。

### 新增

- 菜单栏应用：三种菜单栏状态；面板分「等你处理」「正在运行」「近期已处理」三区，可按 runtime 筛选；Runtime 状态页。
- 只读的数据源适配器：Claude Code 会话注册表、Codex rollout 和会话索引、Antigravity 会话库。读状态和会话标题，不读对话记录和正文，不改任何 runtime 的配置。
- 会话标题：卡片显示 runtime 给会话起的标题；标题只留在内存，不写盘、不进日志。没有标题的同项目卡片显示开始时间和会话 ID 前缀。
- Claude 桌面端和 Codex 桌面端（ChatGPT 应用）升为完整支持：数据源已核对，端到端由用户清单验证。Claude、Codex 的 IDE 插件仍为仅基础监测。
- 「等你处理」账本：跑完、等待确认（能识别时）或异常中断、且本轮不少于 10 秒的任务进入；重启后保留。
- 提醒：首次系统通知，加两次补提醒（默认 15 分钟和 45 分钟）；通知标题带会话标题（隐私模式下不带）。
- 已处理的四种方式：手动标记、点卡片回到会话、在会话里继续输入、空闲时关闭会话。
- 点卡片回到会话（「等你处理」和「正在运行」都可以点）：把会话所在的终端、编辑器或桌面应用切到前台；找不到或分不清时复制工作目录和会话标识。
- 设置：补提醒间隔、临时静音、提示音、隐私模式、开机自启、「近期已处理」保留时长和清空；实验开关（默认关闭）：点 Claude 桌面端的卡片时打开该会话的应用内链接。
- 隐私模式：卡片不显示会话标题、ID 前缀和摘要，通知不带标题。
- `atm-probe` 命令行：`survey`、`snapshot`、`watch`、`dump-state`、`monitor`。
- `scripts/build-app.sh`；`--demo` 和 `--render-demo`（含 `--privacy`）用于演示和生成文档图片。
- 支持矩阵（`docs/support-matrix.md`）和脱敏的实测记录（`docs/probe-logs/`）。
- 公开仓库卫生检查 `scripts/hygiene-check.sh`。

### 已知限制

见 README 的「已知限制」一节。
