# agent-task-monitor

macOS menu bar monitor for local AI agent sessions (Claude Code, Codex, Antigravity) — never forget a parallel task.

同时开着几个 agent 会话时，它在菜单栏告诉你：哪些还在跑，哪些已经跑完、在等你确认或异常中断。跑完的任务会进「等你处理」并发一条系统通知，15 分钟和 45 分钟各再提醒一次，之后不再提醒；你标记已处理、点开卡片、在会话里继续输入或关掉会话，它就离开「等你处理」。

## 构建与运行

需要 macOS 14 以上和 Swift 6 工具链（Xcode 16 或 Command Line Tools）。没有第三方依赖。

```bash
scripts/build-app.sh               # 生成 build/AgentTaskMonitor.app（菜单栏应用，不占 Dock）
open build/AgentTaskMonitor.app    # 首次运行时系统会询问是否允许通知
```

其他用法：

```bash
swift run AgentTaskMonitor --demo                # 用合成数据运行，不读任何会话
swift run AgentTaskMonitor --render-demo out/    # 把演示面板、状态页和三种菜单栏图标画成 PNG
swift run atm-probe snapshot                     # 命令行查看各 runtime 当前的会话（只显示别名）
swift run atm-probe dump-state                   # 查看应用的「等你处理」、已处理和通知计数
swift test                                       # 全部测试
```

从 `swift run` 启动时没有应用包，不会发系统通知；通知请求仍会记进状态目录的日志。

## 菜单栏和面板

- 菜单栏图标三种状态：没有任务、只有运行中的任务（带数量）、有等你处理的任务（橙色，带数量）。
- 面板从上到下：「等你处理」（按等待时间从长到短）、「正在运行」、「近期已处理」（默认折叠，保留 24 小时）。可按 runtime 筛选。
- 「Runtime 状态」页列出每个 runtime 的连接状态（已连接 / 未检测到安装 / 需授权配置 / 仅基础监测 / 暂不支持）、是否读取受限，以及能否识别「等待确认」。

## 支持矩阵

依据 M1 实测，细节见 [docs/support-matrix.md](docs/support-matrix.md)。

| Runtime | 入口 | 等级 | 「等待确认」 |
| :-- | :-- | :-- | :-- |
| Claude Code | 终端 CLI | 完整支持 | 能识别 |
| Codex | 终端 CLI | 完整支持 | 不能识别，等待时显示为运行中 |
| Claude Code、Codex | 桌面端 | 未验证，按仅基础监测显示 | 未验证 |
| Antigravity | 全部 | 仅基础监测 | 未验证 |
| 任意 | 托管（SDK、`exec` 等平台驱动的会话） | 托管 | — |

- **完整支持**：跑完、等待确认（能识别时）或异常中断的任务进「等你处理」并发通知。不满 10 秒的一轮不打扰你。
- **仅基础监测**：只在「正在运行」里显示，带「仅基础监测」标记；不进「等你处理」，不发通知。
- **托管**：在「正在运行」里带「托管」标记；不进「等你处理」，不发通知。
- 子会话（subagent）不单独成卡，计入父会话卡片的「含 N 个子会话」。
- 已知限制：Claude Code 里按 Esc 中止的一轮显示为「已完成」；应用启动时已经结束的任务不会补进「等你处理」。

## 隐私

- 只读取各 runtime 自己写下的状态：Claude Code 的会话注册表、Codex rollout 里的事件类型和时间戳、Antigravity 的会话摘要库。不读对话内容，不保存消息文本。
- 不修改任何 runtime 的配置或数据目录，没有配置写入功能。
- 不联网：代码里没有任何网络调用。
- 应用自己的数据只写在 `~/Library/Application Support/AgentTaskMonitor/`：`ledger.json`（等你处理和已处理的条目）、`notifications.jsonl`（通知请求日志，不含项目名）、`state.json`（最近一次快照）。会话 ID 和工作目录路径只存哈希；卡片上显示的项目名（工作目录的最后一级）以明文保存在本机。删掉这个目录即清空。
- `atm-probe` 的输出不含会话 ID、路径、标题或消息内容。

## 许可证

MIT
