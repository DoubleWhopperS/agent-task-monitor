# agent-task-monitor

macOS menu bar monitor for local AI agent sessions (Claude Code, Codex, Antigravity) — never forget a parallel task.

同时开着几个 agent 会话时，它在菜单栏告诉你：哪些还在跑，哪些已经跑完、在等你确认或异常中断。终端里的 CLI 和 Claude、Codex 的桌面端都算在内，卡片上显示 runtime 给会话起的标题。跑完的任务会进「等你处理」并发一条系统通知，没处理的话 15 分钟和 45 分钟后各再提醒一次。你标记已处理、点卡片回到会话、在会话里继续输入或关掉会话，它就离开「等你处理」。

<p>
<img src="docs/assets/panel.png" width="320" alt="面板：等你处理、正在运行、近期已处理（演示数据）">
<img src="docs/assets/settings.png" width="320" alt="设置页（演示数据）">
</p>

图中全部是演示数据，由 `--render-demo` 生成，清单和 sha256 见 [docs/assets/MANIFEST.txt](docs/assets/MANIFEST.txt)。

## 功能

- **菜单栏三种状态**：没有任务时只有图标；只有运行中的任务时显示数量；有等你处理的任务时图标变橙并显示数量。只要还有没处理的任务，橙色就一直在。

  <img src="docs/assets/menubar-idle.png" height="24" alt="没有任务"> <img src="docs/assets/menubar-running.png" height="24" alt="4 个任务正在运行"> <img src="docs/assets/menubar-attention.png" height="24" alt="3 个任务等你处理">
- **面板**：从上到下是「等你处理」（等待最久的在前，显示原因和已等时长）、「正在运行」（已运行时长、最近活跃时间、子会话数）、「近期已处理」（默认折叠，可一键清空）。可以按 runtime 筛选。
- **会话标题**：三个分区的卡片，第一行都是 runtime 自己给会话起的标题（Claude 的会话名、Codex 的线程名、Antigravity 的会话标题），是卡片里字最粗的一行，过长时最多显示两行、末尾省略；项目名（工作目录的最后一级）改用小一号的灰字，放在 runtime 标签旁。同一目录开着几个会话时靠标题区分。没有标题、且同一 runtime 同一项目下有两张以上这样的卡片时，第一行改为会话的开始时间和会话 ID 的前 6 位；开始时间和前 6 位都相同的几张，再按开始先后加上编号，如「（2）」，不会显示更多位的 ID。没有标题、又没有同类卡片时，第一行就是项目名。「近期已处理」的卡片只和同一分区的卡片比较；会话关闭或超出读取范围后，它们继续显示本次运行见过的标题、开始时间和 ID 前缀（只留在内存里，卡片离开「近期已处理」或被清空后一并丢弃）。
- **提醒**：任务进入「等你处理」时发一条系统通知，标题是「项目名 · 会话标题 · 已完成」（没有标题或在隐私模式下不带标题）；一直没处理的，按设置的间隔补提醒两次，之后只保留菜单栏和面板里的提示，不再弹窗。不满 10 秒的一轮不打扰你。横幅左侧是本应用的图标，右侧的缩略图是对应 runtime 的应用图标：Claude Code（CLI 和桌面端）用 Claude 应用的，Codex 用 Codex 应用（ChatGPT.app）的，Antigravity 用 Antigravity 应用的；本机没装对应应用、图标读不出或通知中心拒收这张缩略图时，不带缩略图照常发出（被拒收的会去掉缩略图重发一次）。
- **什么算已处理**：点「标记已处理」；点卡片回到会话；在会话里继续输入或确认；会话在空闲时被关闭。只打开面板看一眼不算。
- **点卡片回到会话**：「等你处理」和「正在运行」的卡片都可以点。桌面端的会话切到 Claude 应用或 ChatGPT 应用（Codex 桌面端在 ChatGPT 应用里），Antigravity IDE 里的会话切到 Antigravity 应用；其他会话找到所在的应用（终端或编辑器）就把它切到前台；找不到，或同一目录里有几个会话、分不清是哪个应用时，就把工作目录和会话标识复制到剪贴板。「等你处理」的任务在两种情况下都移到「近期已处理」；「正在运行」的任务保持原样。只用系统的 `NSRunningApplication` 激活应用，不用 AppleScript，也不需要“辅助功能”或“自动化”权限。只能回到应用，定位不到具体的终端标签页。
- **设置**：补提醒间隔（5–60 分钟或关闭）、临时静音（30 分钟 / 1 小时 / 4 小时）、提示音、隐私模式、开机自启、「近期已处理」保留时长（1 小时到 7 天）和清空；另有一个默认关闭的实验开关，见下一条。
- **实验：打开 Claude 桌面端的对应会话**：打开后，点 Claude 桌面端的卡片会交给系统打开 `claude://code/continue?session=<会话编号>`，这是 Claude 应用注册的一条没有公开文档的链接，可能是续接而不是切到原会话，所以默认关闭；系统打不开时照常切到 Claude 应用。Codex 桌面端和 Antigravity 只切到应用。
- **隐私模式**：卡片只显示 runtime、项目名、状态和时长，第一行改为项目名，不显示会话标题、会话 ID 前缀和摘要，通知里也不带标题，适合投屏或录屏。
- **Runtime 状态页**：每个 runtime 的连接状态（已连接 / 未检测到安装 / 需授权配置 / 仅基础监测 / 暂不支持）、是否读取受限，以及能否识别「等待确认」。

## 支持矩阵

终端 CLI 依据 M1 实测；桌面端依据 PLAN v3 对数据源的核对，端到端还要靠用户清单验证。细节见 [docs/support-matrix.md](docs/support-matrix.md)。

| Runtime | 入口 | 等级 | 「等待确认」 |
| :-- | :-- | :-- | :-- |
| Claude Code | 终端 CLI | 完整支持 | 能识别 |
| Codex | 终端 CLI | 完整支持 | 不能识别，等待时显示为运行中 |
| Claude Code | 桌面端（Claude 应用） | 完整支持（数据源已核对，端到端未验证） | 未验证 |
| Codex | 桌面端（ChatGPT 应用里的 Codex） | 完整支持（数据源已核对，端到端未验证） | 未验证 |
| Claude Code、Codex | IDE 插件（VS Code、JetBrains） | 未验证，按仅基础监测显示 | 未验证 |
| Antigravity | 全部 | 仅基础监测 | 未验证 |
| 任意 | 托管（SDK、`exec` 等平台驱动的会话） | 托管 | — |

- **完整支持**：跑完、等待确认（能识别时）或异常中断的任务进「等你处理」并发通知。
- **仅基础监测**：只在「正在运行」里显示，带「仅基础监测」标记；不进「等你处理」，不发通知。
- **托管**：在「正在运行」里带「托管」标记；不进「等你处理」，不发通知。
- 子会话（subagent）不单独成卡，计入父会话卡片的「含 N 个子会话」。

## 构建安装

需要 macOS 14 以上和 Swift 6 工具链（Xcode 16 或 Command Line Tools）。没有第三方依赖，也不需要 Apple 开发者账号。

```bash
git clone https://github.com/DoubleWhopperS/agent-task-monitor.git
cd agent-task-monitor
scripts/build-app.sh               # 生成 build/AgentTaskMonitor.app（菜单栏应用，不占 Dock，ad-hoc 签名）
open build/AgentTaskMonitor.app    # 首次运行时系统会询问是否允许通知，请选「允许」
```

- 应用图标在菜单栏，点开是面板；面板底部有「设置」和「退出」。
- 面板最下沿的小横条可以上下拖，调整面板高度（最矮 420 点，最高到屏幕底部）；调过的高度记在 `preferences.json` 里，下次打开沿用。
- 错过了通知授权弹窗：到「系统设置 → 通知 → Agent Task Monitor」打开「允许通知」，提醒样式选「横幅」。
- 重新构建后，通知横幅左侧仍是旧图标或空白方块：通知中心缓存了旧图标。退出应用，依次运行下面两条命令（第一条让系统重新登记这个应用，第二条重启通知中心，系统会自动拉起），再重新打开应用：
  ```bash
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f build/AgentTaskMonitor.app
  killall NotificationCenter
  ```
- 开机自启使用系统的登录项。打开开关后如果显示需要允许，到「系统设置 → 通用 → 登录项」里允许。

其他用法：

```bash
open build/AgentTaskMonitor.app --args --demo             # 用演示数据运行：不读会话、不发通知、不改登录项
swift run AgentTaskMonitor --render-demo out/             # 把面板、状态页、设置页和三种菜单栏图标画成 PNG
swift run AgentTaskMonitor --render-demo out/ --privacy   # 隐私模式下的面板（panel-privacy.png）
swift run atm-probe snapshot                              # 命令行查看各 runtime 当前的会话（只显示别名和标题长度）
swift run atm-probe dump-state                            # 查看应用的「等你处理」、已处理和通知计数
swift test                                                # 全部测试
```

从 `swift run` 启动时没有应用包，不会发系统通知，也不能开机自启；通知请求仍会记进状态目录的日志。

## 隐私说明

- **只读，读状态和会话标题**：只读取各 runtime 自己写下的状态和会话标题，不读对话记录，不读对话正文，不保存消息文本。读的位置和字段：

  | Runtime | 从哪里读 | 读哪个字段 |
  | :-- | :-- | :-- |
  | Claude Code（桌面端和 CLI） | `~/.claude/sessions/` 下的会话注册表 | 状态、时间戳，以及 `name`、`nameSource`；桌面端另读 `hostSessionId`（只给实验开关用）。`nameSource=derived`（由目录名生成）的名字不当标题 |
  | Codex | `~/.codex/sessions/` 下的 rollout，和 `~/.codex/session_index.jsonl` | rollout 只解析事件类型和时间戳；`session_index.jsonl` 只取 `id`、`thread_name` |
  | Antigravity | `conversation_summaries.db` | 状态、时间戳、工作区、父会话，以及 `title` 列；预览和摘要不读 |

  标题是 runtime 对对话内容的概括，会出现在面板、截图和通知里。**标题不落盘**：只留在内存里，不写进下面任何一个文件，也不进日志；`atm-probe` 只输出标题的长度。没有标题时用来区分卡片的会话 ID 前缀同样不落盘，也不进通知。应用重启后，或 Codex 会话已超出 48 小时的读取范围时，「等你处理」卡片的标题、开始时间和会话 ID 会从对应 rollout 的第一行和 `session_index.jsonl` 只读找回一次，同样只留在内存里。隐私模式下卡片和通知都不显示标题和 ID 前缀。
- **通知里的标题**：通知标题带会话标题时，它会留在系统的通知中心里；锁屏上是否显示由「系统设置 → 通知 → 显示预览」决定。
- **通知缩略图**：发通知时按 bundle id（`com.anthropic.claudefordesktop`、`com.openai.codex`、`com.google.antigravity`）通过系统的 Launch Services 找到本机安装的应用，只读取它的图标，生成 PNG 写在本应用自己的临时目录（`$TMPDIR/AgentTaskMonitor-notification-icons/`），系统把它收进通知中心。不读这些应用的数据目录，仓库里也不含任何第三方图标。隐私模式下照样显示：通知正文本来就写着是哪个 runtime。
- **不联网**：代码里没有任何网络调用。
- **应用自己的数据**只写在 `~/Library/Application Support/AgentTaskMonitor/`：
  - `ledger.json`：等你处理和已处理的条目；
  - `notifications.jsonl`：通知请求日志，不含项目名；
  - `state.json`：最近一次快照；
  - `preferences.json`：设置。

  会话 ID 和工作目录路径只存哈希；卡片上显示的项目名（工作目录的最后一级）以明文保存在本机。删掉这个目录即清空。
- 「近期已处理」的清空和保留时长只决定面板里显示什么。为了不让处理过的任务重新进入「等你处理」，已处理的条目在 `ledger.json` 里至少保留 24 小时，之后自动删除。
- **回到会话**用到的工作目录、会话 ID、进程号和 Claude 桌面端的 `hostSessionId` 只在运行时留在内存里，不写盘。应用重启后，或 Codex 会话已超出 48 小时的读取范围时，点卡片会重新读一次对应 rollout 的第一行（`session_meta`，只取会话 ID 和工作目录）。点 Codex 卡片时，还会读在该目录最早一个仍在运行的 codex 启动之后写过的 rollout 的第一行（同样只取会话 ID、工作目录和时间），找出同一目录里还可能有进程在承载的会话，用来判断剩下的进程各属于谁；读过的内容只留在内存里。只有找不到会话所在的应用时，才把工作目录和会话标识复制到剪贴板，这是你点卡片触发的。
- `atm-probe` 的输出不含会话 ID、路径、标题或消息内容，标题只输出长度。

## 配置写入与恢复

本应用**不写入任何 runtime 的配置**：不改 `~/.claude/settings.json`、`~/.codex/config.toml`、`~/.codex/hooks.json`，也不写三个 runtime 的数据目录。M1 实测后，完整支持所需的信号都能只读拿到，所以没有做配置引导，未实现配置写入，也就没有需要恢复的配置。

应用会改动的系统设置只有两项，都由你操作，也都可以撤回：

- **通知权限**：在「系统设置 → 通知 → Agent Task Monitor」里修改或关闭。
- **开机自启**：只有你在设置里打开开关时才登记登录项；在设置里关掉，或在「系统设置 → 通用 → 登录项」里移除即可。

要把应用恢复到初始状态，退出后删除 `~/Library/Application Support/AgentTaskMonitor/`。

## 已知限制

- 只有 2 秒轮询，没有文件监听：状态变化最多晚 2 秒左右出现。
- 任务处理后，通知中心里已经发出的通知不会撤回。
- Claude Code 里按 Esc 中止的一轮显示为「已完成」。
- Codex 会话空闲超过 48 小时后（超出读取窗口）再退出，它的卡片不会自动清掉，需要手动标记已处理。
- Antigravity，以及 Claude Code、Codex 的 IDE 插件只做基础监测：只在「正在运行」里显示，不进「等你处理」，不发通知。
- 桌面端的完整支持只核对过数据源，端到端（卡片出现和消失的时机、通知、点卡片）还没在真机上验证；「进程在运行中消失」只用合成数据测过。
- Codex 桌面端的所有会话由一个应用进程承载，只能按「Codex 应用（ChatGPT.app，bundle `com.openai.codex`）是否还在运行」判断会话是否存活，同名的 ChatGPT 聊天应用不算：应用退出时，正在运行的会话记为异常中断，已完成的卡片按「会话已关闭」移走。应用开着时，一轮只要没有结束记录（例如应用在这一轮中途崩溃后重开）就一直显示为正在运行，直到超出 48 小时读取范围。
- Claude 桌面端和 Codex 桌面端弹出权限确认时能否显示「等待确认」未验证。
- 在桌面端点开会话看了结果、但没有再输入时，卡片不会自动消失，需要点卡片或「标记已处理」（与 CLI 一致）。
- 终端里的 `claude` 很可能只有由目录名生成的名字（`nameSource=derived`），这时卡片没有标题，走开始时间和 ID 前缀的兜底；可以在会话里用 `/rename` 起名。未验证。
- 通知缩略图取自桌面应用：只用 CLI、没装对应的桌面应用时，通知不带缩略图。重新构建后，通知中心可能还缓存着旧的应用图标，需要重新登记一次（见「构建安装」）。
- 应用重启后，已经关闭的 Claude Code 会话（注册文件已随会话删除）没有可读的来源，它在「近期已处理」里的卡片只显示项目名，同一项目的几张可能分不清；超出 48 小时读取范围的 Codex 会话同理。标题和 ID 前缀不落盘，所以重启后找不回来。
- Codex 的会话 ID 以创建时间开头，同一分钟开的会话前 6 位可能相同，这时卡片只能靠编号「（1）」「（2）」区分，编号按开始先后排；其中一张处理掉后，剩下的编号会重排。
- Codex CLI 等待确认时显示为「正在运行」，不会提醒。
- 应用启动时已经结束的任务不会补进「等你处理」。
- 静音期间到期的补提醒不会事后补发；改了补提醒间隔后，按新间隔已经过去的补提醒也不补发。同一任务累计最多补提醒两次，改间隔或重启都不会重新计数：例如第 15 分钟已提醒过、再把间隔调成 60 分钟，下一次（也是最后一次）补提醒在第 180 分钟。
- 点卡片只能回到应用（终端、编辑器、Claude 应用、ChatGPT 应用、Antigravity 应用），定位不到具体的标签页或会话（实验开关打开时的 Claude 桌面端除外）；会话跑在 tmux 等脱离图形界面的环境里，或同一目录里有几个同类会话、分别开在不同应用里，或其中有会话的进程已经退出、分不清剩下的进程属于谁时，会改为复制工作目录和会话标识。
- 未验证：ad-hoc 签名的应用重新构建后是否需要重新允许通知。

## 卸载

1. 在设置里关掉「开机自启」（或在「系统设置 → 通用 → 登录项」里移除 Agent Task Monitor）。
2. 在面板底部点「退出」。
3. 删除 `AgentTaskMonitor.app`（默认在仓库的 `build/` 下）。
4. 删除应用数据：`rm -rf ~/Library/Application\ Support/AgentTaskMonitor`。
5. 可选：在「系统设置 → 通知」里删除或关闭 Agent Task Monitor 的通知设置。

本应用没有改动任何 runtime 的配置，卸载时不需要恢复它们。

## License

MIT，见 [LICENSE](LICENSE)。
