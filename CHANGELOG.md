# Changelog

格式参照 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本号遵循 [语义化版本](https://semver.org/lang/zh-CN/)。

## [0.1.0] - 未发布

第一个公开版本：只用源码和构建脚本发布，在本机构建出 ad-hoc 签名的 `.app`。

### 新增

- 菜单栏应用：三种菜单栏状态；面板分「等你处理」「正在运行」「近期已处理」三区，可按 runtime 筛选；Runtime 状态页。
- 只读的数据源适配器：Claude Code 会话注册表、Codex rollout、Antigravity 会话库。不读对话内容，不改任何 runtime 的配置。
- 「等你处理」账本：跑完、等待确认（能识别时）或异常中断、且本轮不少于 10 秒的任务进入；重启后保留。
- 提醒：首次系统通知，加两次补提醒（默认 15 分钟和 45 分钟）。
- 已处理的四种方式：手动标记、点卡片回到会话、在会话里继续输入、空闲时关闭会话。
- 点卡片回到会话（「等你处理」和「正在运行」都可以点）：把会话所在的终端或编辑器切到前台；找不到或分不清时复制工作目录和会话标识。
- 设置：补提醒间隔、临时静音、提示音、隐私模式、开机自启、「近期已处理」保留时长和清空。
- 隐私模式：卡片不显示任务标题和摘要。
- `atm-probe` 命令行：`survey`、`snapshot`、`watch`、`dump-state`、`monitor`。
- `scripts/build-app.sh`；`--demo` 和 `--render-demo`（含 `--privacy`）用于演示和生成文档图片。
- 支持矩阵（`docs/support-matrix.md`）和脱敏的实测记录（`docs/probe-logs/`）。
- 公开仓库卫生检查 `scripts/hygiene-check.sh`。

### 已知限制

见 README 的「已知限制」一节。
