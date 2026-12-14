import MonitorCore
import SwiftUI

/// The settings page. Like the rest of the panel it is built from plain SwiftUI shapes and text (no
/// AppKit-backed controls), so that `--render-demo` draws it exactly as shown.
struct SettingsPage: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("‹ 返回") { model.page = .tasks }.buttonStyle(LinkStyle())
                Spacer()
                Text("设置").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("‹ 返回").font(.system(size: 12)).hidden()
            }

            SettingGroup(title: "补提醒", caption: model.preferences.reminderDescription) {
                ChoiceBar(choices: Preferences.reminderIntervalChoices, selection: model.preferences.reminderIntervalMinutes,
                          label: Preferences.intervalLabel) { value in model.update { $0.reminderIntervalMinutes = value } }
            }

            SettingGroup(title: "临时静音", caption: muteCaption) {
                HStack(spacing: 6) {
                    ForEach([(30, "30 分钟"), (60, "1 小时"), (240, "4 小时")], id: \.0) { minutes, label in
                        Button(label) { model.mute(for: TimeInterval(minutes * 60)) }.buttonStyle(SmallButtonStyle())
                    }
                    if model.isMuted {
                        Button("取消静音") { model.unmute() }.buttonStyle(SmallButtonStyle())
                    }
                    Spacer()
                }
            }

            SwitchRow(title: "提示音", caption: "通知弹出时播放系统提示音", isOn: model.preferences.sound) { on in
                model.update { $0.sound = on }
            }
            SwitchRow(title: "隐私模式", caption: "卡片只显示 runtime、项目名、状态和时长，适合投屏或录屏",
                      isOn: model.preferences.privacyMode) { on in model.update { $0.privacyMode = on } }
            SwitchRow(title: "实验：打开 Claude 桌面端的对应会话",
                      caption: "点 Claude 桌面端的卡片时，用 Claude 应用的会话链接打开那个会话；未经验证，可能新开一个会话。打不开时照常切到 Claude 应用",
                      isOn: model.preferences.experimentalSessionLinks) { on in model.update { $0.experimentalSessionLinks = on } }
            SwitchRow(title: "开机自启", caption: loginCaption,
                      isOn: model.loginItem == .enabled || model.loginItem == .requiresApproval,
                      enabled: model.loginItem != .unavailable) { on in model.setLaunchAtLogin(on) }

            SettingGroup(title: "「近期已处理」保留", caption: "超过保留时长的已处理任务会自动移除") {
                HStack(spacing: 8) {
                    ChoiceBar(choices: Preferences.handledRetentionChoices, selection: model.preferences.handledRetentionHours,
                              label: Preferences.retentionLabel) { value in model.update { $0.handledRetentionHours = value } }
                    Button("清空") { model.clearHandled() }.buttonStyle(SmallButtonStyle())
                }
            }

            Text("设置只保存在本机的应用数据目录里。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(14)
    }

    private var muteCaption: String {
        guard model.isMuted, let until = model.preferences.mutedUntil else {
            return "静音期间不弹通知，「等你处理」和菜单栏计数照常；到期的补提醒不会事后补发"
        }
        return "已静音至 \(until.formatted(date: .omitted, time: .shortened))"
    }

    private var loginCaption: String {
        if model.isDemo { return "登录 Mac 后自动打开 · 演示模式下不改动登录项" }
        var text = "登录 Mac 后自动打开 · \(model.loginItem.label)"
        if let error = model.loginItemError { text += " · 设置失败：\(error)" }
        return text
    }
}

struct SettingGroup<Content: View>: View {
    let title: String
    let caption: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12, weight: .semibold))
            content
            Text(caption).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One choice out of a few, as a segmented row.
struct ChoiceBar<Value: Hashable>: View {
    let choices: [Value]
    let selection: Value
    let label: (Value) -> String
    let choose: (Value) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(choices, id: \.self) { value in
                Text(label(value)).font(.system(size: 11, weight: selection == value ? .semibold : .regular))
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
                    .background(selection == value ? Palette.selected : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .onTapGesture { choose(value) }
                    .accessibilityAddTraits(selection == value ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(2)
        .background(Color.gray.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// A title, a caption and an on/off switch drawn with shapes.
struct SwitchRow: View {
    let title: String
    let caption: String
    let isOn: Bool
    var enabled = true
    let set: (Bool) -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(caption).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? Color.accentColor : Color.gray.opacity(0.3)).frame(width: 30, height: 18)
                Circle().fill(Color.white).frame(width: 14, height: 14).padding(2).shadow(radius: 0.5)
            }
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
            .onTapGesture { if enabled { set(!isOn) } }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(title)
            .accessibilityValue(isOn ? "开" : "关")
        }
    }
}
