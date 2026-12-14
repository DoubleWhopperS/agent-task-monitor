import AppKit
import MonitorCore
import SwiftUI

/// The popover panel: 「等你处理」, 「正在运行」, 「近期已处理」 (collapsed), and the Runtime status page.
/// Built from plain SwiftUI shapes and text so that `--render-demo` draws it exactly as shown.
struct PanelView: View {
    @Bindable var model: AppModel
    /// Offscreen rendering: no scroll view, natural height.
    var rendering = false
    /// The height while the bottom edge is being dragged.
    @State private var dragHeight: Double?
    /// Where a drag started: the panel's height and the pointer's height on the screen.
    @State private var dragStart: (height: Double, pointerY: Double)?
    /// The panel's laid-out height, the starting point of a first drag.
    @State private var shownHeight: Double = Preferences.panelMinHeight

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch model.page {
            case .tasks: tasks
            case .status: RuntimeStatusPage(runtimes: model.snapshot.runtimes) { model.page = .tasks }
            case .settings: SettingsPage(model: model)
            }
            if !rendering { ResizeHandle(gesture: resize) }
        }
        .frame(width: 380, alignment: .top)
        .frame(minHeight: rendering ? nil : fixedHeight ?? Preferences.panelMinHeight,
               maxHeight: rendering ? nil : fixedHeight ?? 600, alignment: .top)
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { shownHeight = proxy.size.height }
                .onChange(of: proxy.size.height) { _, height in shownHeight = height }
        })
        .background(Palette.background)
    }

    /// The height being dragged, else the one the user set last (kept on the screen); nil: the default range.
    private var fixedHeight: Double? {
        if let dragHeight { return dragHeight }
        return model.preferences.panelHeight.map { Preferences.clampedPanelHeight($0, maxHeight: model.panelMaxHeight) }
    }

    /// Dragging the bottom edge. The pointer is read in screen coordinates, which do not move while the panel
    /// grows below its fixed top; the height is saved when the drag ends.
    private var resize: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { _ in
                let pointerY = NSEvent.mouseLocation.y
                if dragStart == nil {
                    dragStart = (fixedHeight ?? shownHeight, pointerY)
                    model.onPanelResizing?(true)
                }
                guard let start = dragStart else { return }
                dragHeight = Preferences.clampedPanelHeight(start.height + start.pointerY - pointerY,
                                                            maxHeight: model.panelMaxHeight)
            }
            .onEnded { _ in
                if let dragHeight { model.update { $0.panelHeight = dragHeight } }
                dragHeight = nil
                dragStart = nil
                model.onPanelResizing?(false)
            }
    }

    private var tasks: some View {
        let panel = model.panel
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Agent 任务").font(.system(size: 14, weight: .semibold))
                if model.preferences.privacyMode { Tag(text: "隐私模式", color: .gray) }
                if model.isMuted { Tag(text: "已静音", color: .gray) }
                Spacer()
                Text("等你处理 \(panel.counts.attention) · 正在运行 \(panel.counts.running)")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
            FilterBar(selection: $model.filter).padding(.horizontal, 14).padding(.bottom, 10)
            Divider()
            if rendering {
                sections(panel).padding(14)
            } else {
                ScrollView { sections(panel).padding(14) }
            }
            Divider()
            if let notice = model.notice {
                Text(notice).font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.top, 8)
            }
            HStack(spacing: 14) {
                Button("Runtime 状态") { model.page = .status }
                Button("设置") { model.page = .settings }
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
            }
            .buttonStyle(LinkStyle())
            .padding(.horizontal, 14).padding(.vertical, 9)
        }
    }

    private func sections(_ panel: PanelModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(PanelModel.sections, id: \.self) { section in
                switch section {
                case .attention:
                    SectionHeader(title: section.title, count: panel.attention.count)
                    if panel.attention.isEmpty { EmptyRow(text: "没有等你处理的任务") }
                    ForEach(panel.attention) { card in
                        AttentionCardView(card: card,
                                          markHandled: { model.markHandled(card.id) },
                                          open: { model.openCard(card.id) })
                    }
                case .running:
                    SectionHeader(title: section.title, count: panel.running.count).padding(.top, 6)
                    if panel.running.isEmpty { EmptyRow(text: "没有正在运行的任务") }
                    ForEach(panel.running) { card in RunningCardView(card: card, open: { model.openCard(card.id) }) }
                case .handled:
                    HStack {
                        DisclosureHeader(title: section.title, count: panel.handled.count, expanded: $model.handledExpanded)
                        if model.handledExpanded && !panel.handled.isEmpty {
                            Button("清空") { model.clearHandled() }.buttonStyle(LinkStyle())
                        }
                    }
                    .padding(.top, 6)
                    if model.handledExpanded {
                        if panel.handled.isEmpty {
                            EmptyRow(text: "最近 \(Preferences.retentionLabel(model.preferences.handledRetentionHours))没有已处理的任务")
                        }
                        ForEach(panel.handled) { HandledRow(card: $0) }
                    }
                }
            }
        }
    }
}

// MARK: - Cards

struct AttentionCardView: View {
    let card: AttentionCard
    let markHandled: () -> Void
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                CardHeadline(text: card.headline)
                Button("标记已处理", action: markHandled).buttonStyle(SmallButtonStyle())
            }
            HStack(spacing: 6) {
                RuntimeBadge(runtime: card.runtime, text: card.source)
                CardDetail(text: card.detail)
                Spacer(minLength: 0)
            }
            CardSummary(text: card.summary)
            Text(card.statusText).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.reason(card.reason))
            if !card.subagentText.isEmpty {
                Text(card.subagentText).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.reason(card.reason).opacity(0.45)))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .help("点击回到这个会话所在的应用（终端、编辑器或桌面端），并移到「近期已处理」")
    }
}

struct RunningCardView: View {
    let card: RunningCard
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            CardHeadline(text: card.headline)
            HStack(spacing: 6) {
                RuntimeBadge(runtime: card.runtime, text: card.source)
                ForEach(card.badges, id: \.self) { Tag(text: $0, color: .gray) }
                CardDetail(text: card.detail)
                Spacer(minLength: 0)
            }
            CardSummary(text: card.summary)
            Text(([card.runningText, card.lastActiveText] + (card.subagentText.isEmpty ? [] : [card.subagentText])).joined(separator: " · "))
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .padding(10)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .help("点击回到这个会话所在的应用（终端、编辑器或桌面端）")
    }
}

struct HandledRow: View {
    let card: HandledCard

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            CardHeadline(text: card.headline)
            HStack(spacing: 6) {
                Circle().fill(Palette.runtime(card.runtime)).frame(width: 6, height: 6)
                Text(([card.detail, card.statusText].filter { !$0.isEmpty }).joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
    }
}

// MARK: - Runtime status page

struct RuntimeStatusPage: View {
    let runtimes: [RuntimeStatus]
    let back: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("‹ 返回", action: back).buttonStyle(LinkStyle())
                Spacer()
                Text("Runtime 状态").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("‹ 返回").font(.system(size: 12)).hidden()
            }
            if runtimes.isEmpty { EmptyRow(text: "正在读取…") }
            ForEach(runtimes) { status in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(status.runtime.displayName).font(.system(size: 13, weight: .semibold))
                        Spacer()
                        if status.readLimited { Tag(text: "读取受限", color: .red) }
                        Tag(text: status.connection.label, color: Palette.connection(status.connection))
                    }
                    Text("\(status.sessions) 个会话 · \(status.waiting.label)").font(.system(size: 12)).foregroundStyle(.secondary)
                    Text(status.note).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 8))
            }
            Text("只读取各 runtime 自己的状态和会话标题，不读对话记录，不修改它们的配置，也不联网。")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
    }
}

// MARK: - Small parts

/// A card's first line, in the boldest type of the card: the session's title, else what tells it apart, else the
/// project (`PanelCard.headline`). At most two lines, then an ellipsis, so a long title never stretches the card.
struct CardHeadline: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 13, weight: .semibold)).monospacedDigit()
            .lineLimit(2).truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The project beside the runtime tags, smaller and fainter than the headline; nothing when the headline is the
/// project. It gives way first when the row is short of room.
struct CardDetail: View {
    let text: String

    var body: some View {
        if !text.isEmpty {
            Text(text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                .layoutPriority(-1)
        }
    }
}

/// The latest step, when the source records one (demo data only); nothing in privacy mode.
struct CardSummary: View {
    let text: String

    var body: some View {
        if !text.isEmpty { Text(text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
    }
}

struct SectionHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold))
            Text("\(count)").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            Spacer()
        }
    }
}

struct DisclosureHeader: View {
    let title: String
    let count: Int
    @Binding var expanded: Bool

    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                Text(title).font(.system(size: 12, weight: .semibold))
                Text("\(count)").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)，\(count) 个，\(expanded ? "已展开" : "已折叠")")
    }
}

struct EmptyRow: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).padding(.vertical, 4)
    }
}

/// The panel's bottom edge: a grip to drag up or down to change the panel's height.
struct ResizeHandle<Drag: Gesture>: View {
    let gesture: Drag

    var body: some View {
        Capsule().fill(Color.secondary.opacity(0.4)).frame(width: 36, height: 4)
            .frame(maxWidth: .infinity).frame(height: 12)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .gesture(gesture)
            .accessibilityElement()
            .accessibilityLabel("拖动调整面板高度")
    }
}

struct RuntimeBadge: View {
    let runtime: Runtime
    let text: String

    var body: some View {
        Tag(text: text, color: Palette.runtime(runtime))
    }
}

struct Tag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text).font(.system(size: 10, weight: .medium)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }
}

/// Runtime filter as a segmented row.
struct FilterBar: View {
    @Binding var selection: RuntimeFilter

    var body: some View {
        HStack(spacing: 2) {
            ForEach(RuntimeFilter.allCases) { filter in
                Text(filter.label).font(.system(size: 11, weight: selection == filter ? .semibold : .regular))
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
                    .background(selection == filter ? Palette.selected : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .onTapGesture { selection = filter }
                    .accessibilityAddTraits(selection == filter ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(2)
        .background(Color.gray.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct SmallButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Color.gray.opacity(configuration.isPressed ? 0.3 : 0.16), in: RoundedRectangle(cornerRadius: 5))
    }
}

struct LinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12)).foregroundStyle(Color.accentColor.opacity(configuration.isPressed ? 0.6 : 1))
    }
}

enum Palette {
    static let background = Color(nsColor: .windowBackgroundColor)
    static let card = Color.gray.opacity(0.09)
    static let selected = Color.accentColor.opacity(0.2)

    static func reason(_ reason: AttentionReason) -> Color {
        switch reason {
        case .completed: return .green
        case .waiting: return .orange
        case .aborted: return .red
        }
    }

    static func runtime(_ runtime: Runtime) -> Color {
        switch runtime {
        case .claudeCode: return .brown
        case .codex: return .blue
        case .antigravity: return .purple
        }
    }

    static func connection(_ status: ConnectionStatus) -> Color {
        switch status {
        case .connected: return .green
        case .basicOnly: return .orange
        case .needsAuthorization: return .yellow
        case .notInstalled, .unsupported: return .gray
        }
    }
}

/// The menu bar icon and count, drawn by SwiftUI for `--render-demo`.
struct MenuBarIconView: View {
    let state: MenuBarState

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: state.symbolName).font(.system(size: 14, weight: .medium))
            if !state.title.isEmpty { Text(state.title).font(.system(size: 13, weight: .medium)).monospacedDigit() }
        }
        .foregroundStyle(MenuBarIcon.isHighlighted(state) ? Color.orange : Color.black.opacity(0.85))
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(Color(white: 0.93))
    }
}
