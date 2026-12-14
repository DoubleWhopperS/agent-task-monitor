# 数据源支持矩阵（M1，按 PLAN v2 口径；桌面端按 PLAN v3 更新）

实测日期：M1 首轮 2026-12-11 至 12-12；返工复测（PLAN v2）2026-12-13。机器：一台 macOS 27.2 的 Mac。
被测版本：Claude Code `2.1.346`（返工复测；M1 首轮为 `2.1.319`），Codex CLI `0.167.0`，Antigravity CLI（`agy`）`1.5.29`（只有 M1 首轮的记录）。

## 结论

| Runtime | CLI 入口等级 | 桌面端等级 | IDE 插件等级 | 「等待确认/输入」能否识别 |
| :-- | :-- | :-- | :-- | :-- |
| Claude Code | **完整支持** | **完整支持**：数据源已核对，端到端未验证 | 未验证（按「仅基础监测」显示） | CLI：能（`status=waiting`，0.28 s）；桌面端未验证 |
| Codex | **完整支持** | **完整支持**：数据源已核对，端到端未验证 | 未验证（按「仅基础监测」显示） | CLI：不能（审批请求不写入 rollout）；桌面端未验证 |
| Antigravity | **仅基础监测** | — | 未验证（IDE，按「仅基础监测」显示） | 未验证 |

桌面端的等级来自 PLAN v3 C3-A，依据是对数据源的只读核对，见下面「桌面端（PLAN v3）」一节；端到端由用户清单 U1–U7 验证，清单完成前一直写「端到端未验证」。

等级口径（PLAN v2 改动 1）：一个入口的 3a「已完成」、3b「运行中」、3d「进程在运行中消失」、3e「你回到会话」四项都实测达标（≤ 5 s），才评「完整支持」；3c、3f 只记录，不影响等级。能读到活跃状态但四项有缺，评「仅基础监测」；都读不到，评「暂不支持」。Antigravity 在返工中不做新的实测，等级最高到「仅基础监测」。

## 完整支持入口的 3a–3f

每行的值都是一次实测，起点和终点按 PLAN v2 改动 1 的表定义；数据来自返工复测的两个批次。探测器的状态名 `aborted` 对应 PLAN 里的「异常 / failed」。

| 编号 | 信号 | 起点 → 终点 | Claude Code CLI | Codex CLI | 门槛 |
| :-- | :-- | :-- | :-- | :-- | :-- |
| 3a | 已完成 | 回复出现在终端 → 探测器报 `completed` | 首轮 0.09 s，后续轮 0.51 s[^c1] | 首轮 0.15 s，后续轮 0.34 s[^x1] | ≤ 5 s，两者达标 |
| 3b | 运行中 | 数据源写下开始记录（Claude：注册表 `statusUpdatedAt`；Codex：`task_started` 时间戳）→ 报 `running` | 首轮 0.12 s，后续轮 0.49 s[^c1] | 首轮 0.51 s，后续轮 0.14 s[^x1] | ≤ 5 s，两者达标 |
| 3b（只记录） | 运行中 | 你提交 → 报 `running`。首轮的提示作为启动参数传入，「提交」即启动 CLI 的时刻 | 首轮 0.53 s，后续轮 0.50 s[^c1] | 首轮 6.08 s，后续轮 0.21 s[^x1] | 不设门槛 |
| 3c | 运行时长不被低估 | 新会话首轮跑 12 s 任务，探测器按数据源时间戳算出这一轮的时长（`turnSeconds`） | 20.95 s[^c1] | 32.95 s[^x1] | ≥ 10 s，两者达标 |
| 3d | 进程在运行中消失 | 向 CLI 进程组发 SIGKILL → 报 `aborted`；之后 10 s 内没有报过 `completed` | 0.08 s，未报 `completed`[^c3] | 0.06 s，未报 `completed`[^x3] | ≤ 5 s，两者达标 |
| 3e | 你回到会话 | 完成后在同一进程里再次提交（按下回车）→ 离开 `completed` | 0.50 s，变为 `running/busy`[^c1] | 0.21 s，变为 `running/task_started`[^x1] | ≤ 5 s，两者达标 |
| 3f | 手动中止 | 在运行画面按 Esc → 离开 `running`；记录探测器报的状态 | 0.13 s，报 `completed/idle`：**中止显示为已完成**[^c2] | 0.10 s，报 `aborted/turn_aborted`[^x2] | ≤ 5 s；只记录 |

## 桌面端（PLAN v3）

入口：Claude 桌面端是注册表里 `entrypoint=claude-desktop` 的会话；Codex 桌面端是 rollout 里 `source=vscode` 且 `originator=Codex Desktop` 的会话（同为 `source=vscode` 的 IDE 插件仍按仅基础监测）。两者走与 CLI 相同的状态机。

| 核对项 | 结果 | 来源 |
| :-- | :-- | :-- |
| Claude 注册表的 `name` 是否就是桌面端标题 | 是：6 个在线的桌面端会话逐个比对，6 个相同（其中 1 个 `nameSource=user`，其余没有 `nameSource`） | SuperPlanner 勘察 |
| 桌面端一轮结束是否写 `idle` 和 `statusUpdatedAt` | 写；状态切换的延迟未验证 | SuperPlanner 勘察 |
| 平台代跑的 CLI 会话的 `name` | `nameSource=derived`，目录名加序号，不当标题 | SuperPlanner 勘察；Executor 复核字段（只看枚举值和长度） |
| 终端里手动开的 `claude` 的 `name`、`nameSource` | **未验证**：没有在线样本，本轮也没有跑 CLI 批次；预计同为 `derived` | — |
| Codex 桌面端 rollout | 与 CLI 同一格式；`session_index.jsonl` 里有桌面端和终端会话的 `thread_name`，`codex exec` 不在 | SuperPlanner 勘察；Executor 复核字段 |
| Codex 桌面端的进程 | 所有会话由 ChatGPT 应用（bundle `com.openai.codex`）承载，存活按「bundle 为 `com.openai.codex` 的应用进程在不在」判断（同名的 ChatGPT 聊天应用不算） | Executor 只读查看进程表 |
| 桌面端「进程在运行中消失」 | 只用合成数据测试（`StateMachineTests`），不在真机上实测：强退应用会打断其他会话 | PLAN v3 C3 |
| `claude://code/continue?session=…` | Claude 应用注册了这条路由，实际效果未验证；做成默认关闭的实验开关 | PLAN v3 C4 |

### 用户清单 U1–U7

由用户在真机上操作，`atm-probe watch` 同时记录。每项只记「通过 / 不通过 / 未做」。

| 编号 | 内容 | 是否必过 | 结果 |
| :-- | :-- | :-- | :-- |
| U1 | Claude 桌面端会话 A 跑一轮至少 10 秒的任务（不足 10 秒就换更长的任务重试）：卡片带标题出现在「正在运行」；回复后 5 秒内进入「等你处理」并弹出通知 | 必过 | 未做 |
| U2 | 点一张 Claude 桌面端卡片：Claude 应用切到前台 | 不必过 | 未做 |
| U3 | A 在「等你处理」时，回到 A 里发一句话：A 的卡片 5 秒内消失 | 必过 | 未做 |
| U4 | 同一目录的会话 A、B 各跑一轮主题不同、至少 10 秒的任务，两张卡片同时在「等你处理」：靠标题能分清 | 必过 | 未做 |
| U5 | 打开实验开关后点卡片：是否落到那个会话，有没有多出新会话 | 不必过 | 未做 |
| U6 | Codex 桌面端重复 U1–U3 | 不必过；不通过则 Codex 桌面端退回仅基础监测 | 未做 |
| U7 | 让桌面端弹一次权限确认：卡片是否显示「等待确认」 | 只记录 | 未做 |

U1 或 U3 不通过时，Claude 桌面端退回「仅基础监测」。

## 矩阵

每格取值只有四种：实测可读 / 需改配置 / 不可读 / 未验证。桌面端各格在用户清单完成前写「数据源已核对，端到端未验证」。

### Claude Code

数据源：`~/.claude/sessions/<pid>.json` 会话注册表（只读）。不读 transcript。标题取 `name`（`nameSource=derived` 时不用）。

| 信号 | CLI（终端 `claude`，`entrypoint=cli`） | 桌面端（Claude 应用，`entrypoint=claude-desktop`） |
| :-- | :-- | :-- |
| 运行中 | 实测可读：`status=busy`。数据源写下后 0.12 / 0.49 s 报出（首轮 / 后续轮）。[^c1] | 数据源已核对，端到端未验证[^v3] |
| 已完成 | 实测可读：`busy → idle`。回复出现后 0.09 / 0.51 s。[^c1] | 数据源已核对，端到端未验证[^v3] |
| 等待确认/输入 | 实测可读：`status=waiting`。审批框出现后 0.28 s。[^c4] | 未验证（U7 只记录）[^v3] |
| 异常中断 | 实测可读：进程在运行中被杀，注册表残留 `busy` 且进程已不在，0.08 s 判为中止。手动中止（Esc）写回 `idle`，显示为已完成（3f）。[^c3][^c2] | 数据源已核对，端到端未验证[^v3] |
| 你回到会话 | 实测可读：完成后在同一进程再次提交，`idle → busy`，0.50 s。[^c1] | 数据源已核对，端到端未验证[^v3] |
| 子会话归属 | 不可读：子代理在同一进程里后台运行，注册表没有独立条目，也没有父子字段（M1 首轮记录）。[^m1c] | 未验证 |

### Codex

数据源：`sessions/YYYY/MM/DD/rollout-*.jsonl`，只解析 `session_meta` 和 `task_started` / `task_complete` / `turn_aborted` / `user_message` 等事件的类型与时间戳，不保存消息内容。返工复测在隔离的 `CODEX_HOME` 里进行，探测器读的是该目录下的 `sessions`。标题取同级 `session_index.jsonl` 的 `thread_name`（同一 `id` 取最后一行）。

| 信号 | CLI（交互式 `codex`，`source=cli`） | 桌面端（Codex Desktop，`source=vscode`、`originator=Codex Desktop`） |
| :-- | :-- | :-- |
| 运行中 | 实测可读：`task_started`。数据源写下后 0.51 / 0.14 s 报出（首轮 / 后续轮）。[^x1] | 数据源已核对，端到端未验证[^v3] |
| 已完成 | 实测可读：`task_complete`。回复出现后 0.15 / 0.34 s。[^x1] | 数据源已核对，端到端未验证[^v3] |
| 等待确认/输入 | 不可读：审批请求不写入 rollout，审批框显示期间仍是 `task_started`；拒绝后写入 `turn_aborted`。[^x4] | 未验证（U7 只记录）[^v3] |
| 异常中断 | 实测可读：Esc 中止后写入 `turn_aborted`，0.10 s；进程被杀后，该工作目录下已无 `codex` 进程，0.06 s 判为中止。[^x2][^x3] | 数据源已核对，端到端未验证[^v3] |
| 你回到会话 | 实测可读：同一 rollout 出现新的 `task_started`，回车后 0.21 s。[^x1] | 数据源已核对，端到端未验证[^v3] |
| 子会话归属 | 实测可读：子会话有独立 rollout，`source.subagent.thread_spawn` 加 `parent_thread_id` 指向父会话；子会话写下 `task_started` 后 0.17 s 报出该子会话及其父会话（M1 首轮记录，当时 Codex 在真实目录里运行）。[^m1x] | 数据源已核对（`guardian` 等子线程有 `parent_thread_id`），端到端未验证；合成数据下子线程折叠进父会话[^v3] |

### Antigravity

数据源：`~/.gemini/antigravity-cli/conversation_summaries.db`（CLI）和 `~/.gemini/antigravity/conversation_summaries.db`（IDE）只读，只查询状态、时间戳、工作区、父会话字段和标题（PLAN v3 起），不查询预览和摘要；`presence/<id>.lock` 只看是否有进程持有。返工不做新的实测，下表全部来自 M1 首轮。

| 信号 | CLI（`agy`，以非交互的 `agy -p` 实测[^a0]） | GUI（Antigravity IDE） |
| :-- | :-- | :-- |
| 运行中 | 实测可读：`CASCADE_RUN_STATUS_RUNNING`。但 `agy -p` 启动开销大，进程启动后 6.8–13.8 s 才出现。[^a1] | 未验证[^g] |
| 已完成 | 实测可读：变为 `CASCADE_RUN_STATUS_IDLE` 且 `last_modified_time` 晚于 `last_user_input_time`，回复出现后 1.34–1.7 s。[^a1] | 未验证[^g] |
| 等待确认/输入 | 未验证：print 模式没有审批交互，交互式界面未实测。 | 未验证[^g] |
| 异常中断 | 不可读：Ctrl-C 后最终写回 `IDLE`，与正常完成相同；被杀后残留 `RUNNING`，用「presence 锁无人持有且 10 s 无更新」可以推断（0.33 s），但同一规则对子会话误报为中止（记录中的 s6）。[^a1] | 未验证[^g] |
| 你回到会话 | 实测可读：`--continue` 再次输入后，同一会话回到 `RUNNING`，`last_user_input_time` 更新；受启动开销影响，进程启动后 6.8 s 才观察到。[^a1] | 未验证[^g] |
| 子会话归属 | 未验证：子会话行的 `parent_conversation_id` 指向父会话、`nesting_depth > 0`，字段可读；但记录里只有子会话出现的时刻，没有它在数据源里的创建时间，测不出延迟，所以降级。[^a1] | 未验证[^g] |

### 平台代跑（托管）会话

- Claude Code：`entrypoint` 以 `sdk` 开头（例如 `sdk-cli`）的注册表条目归为托管。
- Codex：`codex exec` 的 rollout 为 `source=exec`，归为托管；进程退出后状态为「已结束」（M1 首轮记录）。[^m1h]
- 这两类按 A4-A 在 M2 里只进「正在运行」，带「托管」标记，不进「等你处理」。

## 实测方法与隔离（PLAN v2 改动 2）

- 驱动脚本 `scripts/run-scenarios.py` 每个场景在新建的、名字带运行标记的文件夹里启动 CLI。首轮提示作为命令行参数传入；之后的按键只经过画面闸门 `scripts/screen_gate.py`：每个 runtime 有一份测试画面白名单和各画面允许的按键，当前画面不在白名单里就立刻结束 CLI，不再写入任何字节；文字逐字输入，前一个字符回显、且画面仍是测试画面，才发下一个。终端查询（光标位置、设备属性、颜色、键盘模式）的回包也算写入，同样经过闸门并计入写入字节数：只在测试画面上，或 CLI 还没画出任何内容的空白画面上回复（Codex 在空白画面上发查询）；其他画面上一出现查询就结束 CLI，不回复。画面画出内容后连续 3 秒不在白名单里，即使没有任何写入也结束 CLI，该场景记为失败；两个 CLI 启动时的加载画面列入白名单，但不允许任何按键，连续停留 20 秒也结束 CLI（实测启动最长约 6 秒）。闸门的测试是 `python3 -m unittest scripts/test_screen_gate.py`。现有返工复测日志里的「byte(s) written」按当时的口径统计，不含这些回包；用新闸门回放这些批次的终端输出，每个 Claude 场景另有 14 字节回包、每个 Codex 场景另有 70 字节，都在白名单画面或空白的启动画面上发出。
- Codex：`CODEX_HOME` 指向系统临时目录里新建的文件夹，里面只有一份最小配置（固定模型、低推理强度、不检查更新、TUI 的一次性提示记账）和 `~/.codex/auth.json` 的副本（权限 600）。脚本退出时删除，出错、与原文件的比较出错（原文件被移走或变得不可读）或收到 SIGINT/SIGTERM/SIGHUP 时也删除，副本从不写回；比较出错时该批次记为 FAIL，以非 0 退出（`python3 -m unittest scripts/test_run_scenarios.py`）。批次结束后检查真实的 `~/.codex/sessions` 和 `session_index.jsonl` 里没有运行标记。
- Claude Code：在真实配置下运行。Claude Code 会沿用上级文件夹的信任设置，场景文件夹建在一个已经受信任的文件夹里（`--claude-trusted-parent`），所以不会出现文件夹信任框；Claude 的白名单里没有信任框，出现就停。
- 每批前后自动记录 `~/.claude/settings.json`、`~/.codex/config.toml`、`~/.codex/hooks.json` 的完整 SHA-256，必须逐字相同，否则脚本退出码非 0。两批的值见 [codex-cli-batch.md](probe-logs/codex-cli-batch.md) 和 [claude-code-cli-batch.md](probe-logs/claude-code-cli-batch.md)。

## 数据源的坑（M2 需要处理）

1. **SQLite 只读打开会改目录**：对 WAL 库，普通的 `mode=ro` 连接只要有 `-wal` 就会新建或改写 `-shm`。`SQLiteReader` 用 `mode=ro&readonly_shm=1` 打开，它只以只读方式映射已有的 `-shm`，从不新建；没有 `-shm` 时：`-wal` 不存在或为空，主文件就是完整数据，改用 `immutable=1` 读主文件；`-wal` 非空，读它需要 `-shm`，于是不打开，报「读取受限」。`ProbeReadOnlyTests` 在数据目录副本上跑 `atm-probe` 的全部子命令，前后比较文件清单和每个文件的 SHA-256。
2. **Antigravity IDE 库镜像 CLI 会话**：IDE 库里会出现 `source=CORTEX_TRAJECTORY_SOURCE_CLI` 的同 ID 行，状态与 CLI 库不一致；以 CLI 库为准，去重。
3. **Antigravity presence 锁**：IDE 下表示「当前打开的会话」，CLI 下在运行中途也可能释放，不能直接当作进程存活。
4. **Claude 注册表 `procStart`** 是 UTC 时间，没有时区标记；用它和进程实际启动时间比对，可以识别 PID 复用。
5. **轮次起点（`turnStartedAt`）**：Claude 注册表只保留最近一次状态变化，一轮结束后就看不到它从何时开始。探测器在第一次看到 `busy` 时记下 `statusUpdatedAt` 作为起点；首次看到时已是 `waiting`，或整轮落在两次轮询之间，起点记为未知（空），M2 的 10 秒过滤遇到未知起点不能过滤。Codex 取本轮最早的 `user_message` / `task_started`；一轮没有完成记录就出现新的 `task_started`（进程被杀后恢复会话），按新一轮计。
6. **僵尸进程**：被杀但还没被父进程回收的进程对 `kill(pid, 0)` 仍返回存在，需要检查 `SZOMB`。
7. **Codex 进程存活**：rollout 不记录 pid，也不会一直打开，只能按「同一工作目录下有没有、且在该会话最后活动之前就已启动的 `codex` 进程」推断；同一目录同时开着多个会话时仍可能误判。

## 复现

```bash
swift build
python3 -m unittest scripts/test_screen_gate.py scripts/test_run_scenarios.py scripts/test_hygiene_check.py
./scripts/hygiene-check.sh
# 每个场景都会起真实会话，消耗少量额度
python3 scripts/run-scenarios.py codex --out-dir docs/probe-logs
python3 scripts/run-scenarios.py claude --claude-trusted-parent <一个 Claude Code 已经信任的文件夹> --out-dir docs/probe-logs
# M2 AC9：经应用引擎（atm-probe monitor）的端到端，记录在 docs/probe-logs/m2/
python3 scripts/run-scenarios.py codex --scenarios ac9 --out-dir docs/probe-logs/m2
python3 scripts/run-scenarios.py claude --scenarios ac9 --claude-trusted-parent <同上> --out-dir docs/probe-logs/m2
```

Antigravity 和 `codex exec` 的记录来自 M1 首轮的驱动脚本（提交 `76ef804` 里的 `scripts/run-scenarios.py`，print 模式），返工后的脚本不再包含这两种模式。

[^c1]: [claude-code-cli-first-long.md](probe-logs/claude-code-cli-first-long.md)
[^c2]: [claude-code-cli-abort.md](probe-logs/claude-code-cli-abort.md)
[^c3]: [claude-code-cli-kill.md](probe-logs/claude-code-cli-kill.md)
[^c4]: [claude-code-cli-permission.md](probe-logs/claude-code-cli-permission.md)
[^x1]: [codex-cli-first-long.md](probe-logs/codex-cli-first-long.md)
[^x2]: [codex-cli-abort.md](probe-logs/codex-cli-abort.md)
[^x3]: [codex-cli-kill.md](probe-logs/codex-cli-kill.md)
[^x4]: [codex-cli-permission.md](probe-logs/codex-cli-permission.md)
[^m1c]: [m1/claude-code-cli-scenarios.md](probe-logs/m1/claude-code-cli-scenarios.md)（Claude Code `2.1.319`）
[^m1x]: [m1/codex-cli-scenarios.md](probe-logs/m1/codex-cli-scenarios.md)，观察表中 `s2` 一行
[^m1h]: [m1/codex-exec-hosted.md](probe-logs/m1/codex-exec-hosted.md)
[^a0]: 交互式 `agy` 在实测环境里会先弹出一个新的首次引导步骤（选择配色），完成后会写入用户的 agy 设置，所以没有走交互界面。
[^a1]: [m1/antigravity-cli-print.md](probe-logs/m1/antigravity-cli-print.md)
[^v3]: 见上文「桌面端（PLAN v3）」：数据源只读核对过，端到端由用户清单 U1–U7 验证，完成前不计为实测。
[^g]: GUI 入口需要人工在应用里操作，M1 没有现场实测。被动观察到：Claude 桌面端条目使用同一组 `status` 值（含 `waiting`）；Codex Desktop 的 rollout 格式与 CLI 相同，并有 `guardian` 子线程；Antigravity IDE 库结构与 CLI 库相同。这些只说明字段存在，没有测过状态变化和延迟。
