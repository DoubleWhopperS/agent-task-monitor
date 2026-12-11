# 数据源支持矩阵（M1 实测）

实测日期：2026-12-11 至 12-12。机器：一台 macOS 27.2 的 Mac，实测期间系统负载较高（load average 约 30）。
被测版本：Claude Code `2.1.319`，Codex CLI `0.167.0`，Antigravity CLI（`agy`）`1.5.29`。

## 结论

| Runtime | CLI 入口等级 | GUI 入口等级 | 「等待确认/输入」能否识别 |
| :-- | :-- | :-- | :-- |
| Claude Code | **完整支持** | 未验证（按「仅基础监测」显示） | CLI：能（`status=waiting`） |
| Codex | **完整支持** | 未验证（按「仅基础监测」显示） | CLI：不能（审批不写入 rollout） |
| Antigravity | **仅基础监测** | 未验证（按「仅基础监测」显示） | 未验证 |

等级口径（PLAN v1 第 3 节）：「运行中、已完成、异常中断、你回到会话」四个信号全部实测可读，且延迟不超过 5 秒，才标「完整支持」；能读到活跃状态但四项有缺，标「仅基础监测」；都读不到，标「暂不支持」。

延迟有两种量法，表里分别写明：

- **观察延迟**：从界面上出现对应变化（提交、回复出现、审批框出现、按键、杀进程）到 `atm-probe` 观察到状态变化的时间。
- **数据源滞后**：从 runtime 自己写下的时间戳（注册表 `statusUpdatedAt`、rollout 事件时间、`last_modified_time`）到观察到的时间。它只反映探测器本身，不受 runtime 启动和负载的影响。

## 矩阵

每格取值只有四种：实测可读 / 需改配置 / 不可读 / 未验证。

### Claude Code

数据源：`~/.claude/sessions/<pid>.json` 会话注册表（只读）。不读 transcript。

| 信号 | CLI（终端 `claude`，`entrypoint=cli`） | GUI（Claude 桌面端，`entrypoint=claude-desktop`） |
| :-- | :-- | :-- |
| 运行中 | 实测可读：`status=busy`。提交后 0.13–1.34 s 观察到；AC3 快照 0.83 s。[^c1][^c2] | 未验证[^g] |
| 已完成 | 实测可读：`busy → idle`。回复出现后 0.24–2.28 s；AC3 快照 1.05 s。[^c1][^c2] | 未验证[^g] |
| 等待确认/输入 | 实测可读：`status=waiting`。审批框出现后 0.24 s。[^c1] | 未验证[^g] |
| 异常中断 | 实测可读：进程在运行中被杀，注册表残留 `busy` 且进程已不在，判为中止，0.92 s。手动中止（Esc）会写回 `idle`，与正常完成无法区分。[^c3][^c1] | 未验证[^g] |
| 你回到会话 | 实测可读：完成后在同一会话再次输入，`idle → busy`，0.52 s；在审批框里做出决定，`waiting → idle`。[^c1] | 未验证[^g] |
| 子会话归属 | 不可读：子代理在同一进程里后台运行，注册表没有独立条目，也没有父子字段。[^c1] | 未验证[^g] |

### Codex

数据源：`~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`，只解析 `session_meta` 和 `task_started` / `task_complete` / `turn_aborted` / `user_message` 等事件的类型与时间戳，不保存消息内容。

| 信号 | CLI（交互式 `codex`，`source=cli`） | GUI（Codex Desktop，`source=vscode`） |
| :-- | :-- | :-- |
| 运行中 | 实测可读：`task_started`。非首轮提交后 0.1–1.2 s；AC3 快照 0.34 s。新会话的首轮里，Codex 自己在提交 5.6–8.7 s 后才写下 `task_started`（数据源滞后 0.08–0.11 s），这段时间探测器看不到任何变化。[^x1][^x2] | 未验证[^g] |
| 已完成 | 实测可读：`task_complete`。回复出现后 0.26–1.27 s；AC3 快照在 `task_complete` 后 1.44 s。[^x1][^x2] | 未验证[^g] |
| 等待确认/输入 | 不可读：审批请求不写入 rollout，审批框显示期间仍是 `task_started`；拒绝后写入 `turn_aborted`。[^x1] | 未验证[^g] |
| 异常中断 | 实测可读：Esc 中止后写入 `turn_aborted`（`reason=interrupted`），0.25 s；进程被杀后，该工作目录下已无 `codex` 进程，判为中止，1.08 s。[^x1] | 未验证[^g] |
| 你回到会话 | 实测可读：同一 rollout 出现新的 `task_started`（并有 `user_message` 时间戳），0.19–1.2 s。[^x1][^x2] | 未验证[^g] |
| 子会话归属 | 实测可读：子会话有独立 rollout，`source.subagent.thread_spawn` 加 `parent_thread_id` 指向父会话，出现后 0.17 s 观察到。[^x1] | 未验证[^g] |

### Antigravity

数据源：`~/.gemini/antigravity-cli/conversation_summaries.db`（CLI）和 `~/.gemini/antigravity/conversation_summaries.db`（IDE）只读，只查询状态、时间戳、工作区、父会话字段，不查询标题、预览和摘要；`presence/<id>.lock` 只看是否有进程持有。

| 信号 | CLI（`agy`，以非交互的 `agy -p` 实测[^a0]） | GUI（Antigravity IDE） |
| :-- | :-- | :-- |
| 运行中 | 实测可读：`CASCADE_RUN_STATUS_RUNNING`。但 `agy -p` 启动开销大，进程启动后 6.8–13.8 s 才出现（AC3 快照 9.53 s，超过 5 s）。[^a1] | 未验证[^g] |
| 已完成 | 实测可读：变为 `CASCADE_RUN_STATUS_IDLE` 且 `last_modified_time` 晚于 `last_user_input_time`，回复出现后 1.34–1.7 s。[^a1] | 未验证[^g] |
| 等待确认/输入 | 未验证：print 模式没有审批交互，交互式界面未实测。 | 未验证[^g] |
| 异常中断 | 不可读：Ctrl-C 后最终写回 `IDLE`，与正常完成相同；被杀后残留 `RUNNING`，用「presence 锁无人持有且 10 s 无更新」可以推断（0.33 s），但同一规则对子会话误报为中止（记录中的 s6）。[^a1] | 未验证[^g] |
| 你回到会话 | 实测可读：`--continue` 再次输入后，同一会话回到 `RUNNING`，`last_user_input_time` 更新；受启动开销影响，进程启动后 6.8 s 才观察到。[^a1] | 未验证[^g] |
| 子会话归属 | 实测可读：子会话行的 `parent_conversation_id` 指向父会话，`nesting_depth > 0`。[^a1] | 未验证[^g] |

### 平台代跑（托管）会话

- Claude Code：`entrypoint` 以 `sdk` 开头（例如 `sdk-cli`）的注册表条目归为托管。
- Codex：`codex exec` 的 rollout 为 `source=exec`，归为托管；进程退出后状态为「已结束」。[^x3]
- 这两类按 A4-A 在 M2 里只进「正在运行」，带「托管」标记，不进「等你处理」。

## 数据源的坑（M2 需要处理）

1. **Antigravity WAL 库**：最后一个写入进程退出时，SQLite 会删除 `-wal` 和 `-shm` 文件，此时普通只读连接（`mode=ro`）打不开库。`SQLiteReader` 先用 `mode=ro`，只有它因此打不开、且不存在非空 `-wal` 时，才改用 `immutable=1`；两种方式都不会在 runtime 目录里创建文件。
2. **Antigravity IDE 库镜像 CLI 会话**：IDE 库里会出现 `source=CORTEX_TRAJECTORY_SOURCE_CLI` 的同 ID 行，状态与 CLI 库不一致；以 CLI 库为准，去重。
3. **Antigravity presence 锁**：IDE 下表示「当前打开的会话」，CLI 下在运行中途也可能释放，不能直接当作进程存活。
4. **Claude 注册表 `procStart`** 是 UTC 时间，没有时区标记；用它和进程实际启动时间比对，可以识别 PID 复用。
5. **僵尸进程**：被杀但还没被父进程回收的进程对 `kill(pid, 0)` 仍返回存在，需要检查 `SZOMB`。
6. **Codex 进程存活**：rollout 不记录 pid，也不会一直打开，只能按「同一工作目录下有没有、且在该会话最后活动之前就已启动的 `codex` 进程」推断；同一目录同时开着多个会话时仍可能误判。

## 复现

```bash
swift build
# 每个场景都会在新的临时目录里起真实会话，消耗少量额度
python3 scripts/run-scenarios.py claude long followup permission abort subagent --ac3 --out claude.md
python3 scripts/run-scenarios.py codex long followup permission abort subagent kill --ac3 --out codex.md
python3 scripts/run-scenarios.py agy-print long followup abort kill subagent --ac3 --out agy.md
```

驱动脚本只在新建的临时目录里工作，并会在以下情况立即结束 CLI、不再发送按键：出现文件夹信任框、Codex 的 Agent Command Center 或会话目录选择框。Codex 0.167 的交互界面在启动时会往 `~/.codex/config.toml` 写入 `[tui]` 界面记账键（`screen_reader_detection_done`、`model_availability_nux` 计数），这是 Codex 自己的行为，驱动脚本无法阻止。

[^c1]: [claude-code-cli-scenarios.md](probe-logs/claude-code-cli-scenarios.md)
[^c2]: [claude-code-cli-ac3.md](probe-logs/claude-code-cli-ac3.md)
[^c3]: [claude-code-cli-kill.md](probe-logs/claude-code-cli-kill.md)
[^x1]: [codex-cli-scenarios.md](probe-logs/codex-cli-scenarios.md)
[^x2]: [codex-cli-ac3-warm.md](probe-logs/codex-cli-ac3-warm.md)
[^x3]: [codex-exec-hosted.md](probe-logs/codex-exec-hosted.md)
[^a0]: 交互式 `agy` 在实测环境里会先弹出一个新的首次引导步骤（选择配色），完成后会写入用户的 agy 设置，所以没有走交互界面。
[^a1]: [antigravity-cli-print.md](probe-logs/antigravity-cli-print.md)
[^g]: GUI 入口需要人工在应用里操作，M1 没有现场实测。被动观察到：Claude 桌面端条目使用同一组 `status` 值（含 `waiting`）；Codex Desktop 的 rollout 格式与 CLI 相同，并有 `guardian` 子线程；Antigravity IDE 库结构与 CLI 库相同。这些只说明字段存在，没有测过状态变化和延迟。
