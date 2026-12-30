import AppKit
import SwiftUI

/// The panel's colors: ink on paper, plus three quiet colors for how much is used. No red.
enum Palette {
    static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }

    /// A color with one value for light mode and one for dark mode.
    static func pair(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light) }
    }

    /// Text and filled marks: warm off-black, or warm off-white in dark mode.
    static let ink = pair(0x1F1F1D, 0xEDECE8)
    /// The panel's background, and text on ink: warm off-white, or graphite in dark mode.
    static let paper = pair(0xF7F6F3, 0x1C1C1A)
    /// Secondary text.
    static let mute = pair(0x7A7974, 0x9A9994)
    static let sage = pair(0x5F8A6B, 0x8FB69A)
    static let ochre = pair(0xB3852F, 0xD4AC5E)
    static let clay = pair(0xB5603C, 0xDB8C69)
    static let slate = pair(0x51697D, 0x9DB2C4)

    /// Sage while little is used, ochre from 70%, clay from 90%.
    static func used(_ used: Double) -> NSColor { used >= 90 ? clay : used >= 70 ? ochre : sage }
}


/// One limit of a team: how much of it is used and when it resets.
struct PanelBar: Equatable {
    /// "5 小时", "周", "Fable".
    var label: String
    /// Percent used (nil: not known).
    var used: Double?
    /// "14:05", "明天 02:10", "周五 12:00"; "未开始" for a 5-hour window nothing was used of; "" when not known.
    var resets: String
    /// The tooltip: "周额度已用 35%，12月21日 07:00 重置（还有 4 天 4 小时）".
    var help: String
}

/// One team in the list.
struct PanelRow: Identifiable, Equatable {
    var id: String { org }
    var org: String
    var name: String
    var short: String
    var role: RaceRole
    /// Its limits, each with a bar: the 5-hour window, the week, and each model's own week.
    var bars: [PanelBar]
    /// "3 小时 40 分后到 90%", "2 天 3 小时后回来 · Fable 周 87%".
    var detail: String
}

/// One item of the last switch's report under the headline: "会话" and what it says there,
/// one line per part.
struct StatusItem: Equatable {
    var label: String
    var lines: [String]
}

/// One line of the timetable: what happens when.
struct PlanStep: Identifiable, Equatable {
    enum Kind: Equatable {
        case now
        /// A switch to another team.
        case change
        /// The team's free reset is used and it stays in use.
        case reset
        /// Something that needs the user: no team left, or automatic switching is off.
        case alert
    }
    var id: Int
    var kind: Kind
    /// "现在", "15:19", "明天 02:10".
    var time: String
    /// "切到 Borealis Team".
    var text: String
    /// "1 小时 34 分后".
    var away: String
    /// The limit that brings it about, for the tooltip: "Atlas Team 5 小时到 90%".
    var why: String
}

/// A switch or reset that is about to happen, or a switch waiting for sessions.
struct Banner: Equatable {
    var text: String
    var detail: String?
    /// The titles of the sessions a switch waits for.
    var sessions: [String] = []
    var switchNow = false
}

struct PanelActions {
    var switchTo: (String) -> Void = { _ in }
    var cancelPending: () -> Void = {}
    var switchNow: () -> Void = {}
    var toggleAuto: () -> Void = {}
    var refresh: () -> Void = {}
    var refreshTeams: () -> Void = {}
    var status: () -> Void = {}
    var setup: () -> Void = {}
    var forceChrome: () -> Void = {}
    var toggleLogin: () -> Void = {}
    var openLogs: () -> Void = {}
    var openConfig: () -> Void = {}
    var quit: () -> Void = {}
    /// The panel's language: true for English.
    var setEnglish: (Bool) -> Void = { _ in }
}

enum HeaderTone { case normal, busy, alert }

final class PanelModel: ObservableObject {
    @Published var rows: [PanelRow] = []
    @Published var headline = "正在读取用量…"
    @Published var subline = ""
    @Published var banner: Banner?
    @Published var status = ""
    /// `status` taken apart: its lines without a label ("已切到 Team b"), then its labelled items.
    @Published var statusTitle: [String] = []
    @Published var statusItems: [StatusItem] = []
    @Published var updated = ""
    /// The timetable: the team in use now, then each change that is coming, in order.
    @Published var steps: [PlanStep] = []
    /// What the timetable goes by ("按最近的速度估算：5 小时额度每小时用 18%").
    @Published var planNote = ""
    /// What comes after its last line ("之后到 明天 13:29 额度都够用").
    @Published var planEnd = ""
    /// That last line says no team is left: it is drawn in the alert color.
    @Published var planEndAlert = false
    /// Once no team is left for Fable: how long another model lasts ("Fable 用完后改用 Opus 5.6：
    /// 还能用 6 小时 20 分，到 22:00"), on which teams, and why (the tooltip).
    @Published var fallback = ""
    /// The most the panel can be tall on the screen it opens on (nil: no limit, as in pictures).
    @Published var maxHeight: CGFloat?
    @Published var fallbackDetail = ""
    @Published var fallbackHelp = ""
    @Published var busy = false
    @Published var autoOn = true
    @Published var loginOn = false
    /// The panel speaks English (the config's `language` is "en"); otherwise Chinese.
    @Published var english = false
    /// The header's mark turns clay when something needs attention, slate while switching.
    @Published var tone: HeaderTone = .normal
    /// Whether the panel is open.
    @Published var active = false
    var actions = PanelActions()
}

private extension Color {
    init(_ c: NSColor) { self.init(nsColor: c) }
}

/// A one-pixel line between parts of the panel.
private struct Hairline: View {
    var body: some View { Rectangle().fill(Color(Palette.ink).opacity(0.09)).frame(height: 1) }
}

private struct PanelHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    // Views that do not give a height give 0: the panel's own is the largest.
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct PanelView: View {
    @ObservedObject var model: PanelModel
    static let width: CGFloat = 580
    /// How tall everything is, as laid out in full.
    @State private var height: CGFloat = 0

    var body: some View {
        // Everything is shown in full; only on a screen too short for it does the panel scroll.
        Group {
            if let cap = model.maxHeight, height > cap {
                ScrollView(.vertical) { content }.frame(width: Self.width, height: cap)
            } else {
                content
            }
        }
        .onPreferenceChange(PanelHeight.self) { height = $0 }
    }

    /// The text in the language the panel speaks.
    private func t(_ zh: String, _ en: String) -> String { model.english ? en : zh }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let b = model.banner { banner(b) }
            Hairline()
            plan
            Hairline()
            VStack(spacing: 0) {
                let widths = BarWidths(model.rows, english: model.english)
                // The two columns of every bar line: how much is used, and when that limit resets.
                HStack(spacing: 0) {
                    Spacer()
                    HStack(spacing: BarWidths.gap) {
                        Text(t("已用额度", "Used")).frame(maxWidth: .infinity, alignment: .trailing)
                        Text(BarWidths.resetsTitle(english: model.english)).frame(width: widths.resets, alignment: .trailing)
                    }
                    .font(.system(size: 9.5))
                    .foregroundColor(Color(Palette.mute))
                    .frame(width: widths.total)
                }
                .padding(.horizontal, 6)
                .padding(.top, 2)
                ForEach(Array(model.rows.enumerated()), id: \.element.id) { i, row in
                    if i > 0 { Hairline().padding(.leading, RoleChip.width(english: model.english) + 18) }
                    TeamRow(row: row, busy: model.busy, widths: widths, english: model.english) { model.actions.switchTo(row.name) }
                }
            }
            .padding(.vertical, -6)
            Hairline()
            commands
        }
        .padding(18)
        .frame(width: Self.width)
        .foregroundColor(Color(Palette.ink))
        .background(Color(Palette.paper))
        .background(GeometryReader { Color.clear.preference(key: PanelHeight.self, value: $0.size.height) })
    }

    // MARK: header

    private var header: some View {
        let mark: NSColor = model.tone == .alert ? Palette.clay : model.tone == .busy ? Palette.slate : Palette.ink
        return HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 1.5).fill(Color(mark)).frame(width: 3)
            VStack(alignment: .leading, spacing: 5) {
                Text(model.headline)
                    .font(.system(size: 21, weight: .medium).monospacedDigit())
                    .tracking(-0.3)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.subline.isEmpty {
                    Text(model.subline)
                        .font(.system(size: 11.5))
                        .foregroundColor(Color(Palette.mute))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !model.status.isEmpty {
                    statusBlock.padding(.top, 3)
                }
            }
            Spacer(minLength: 8)
            Text(model.updated)
                .font(.system(size: 10).monospacedDigit())
                .foregroundColor(Color(Palette.mute))
                .padding(.top, 7)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The last switch's report as a list: what happened on top, then one row per part with its
    /// label in a column of its own and each of its points on a line.
    private var statusBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(model.statusTitle.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: 11.5, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(model.statusItems.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.label)
                        .font(.system(size: 11))
                        .foregroundColor(Color(Palette.mute))
                        .frame(width: 60, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(item.lines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11))
                                .foregroundColor(Color(Palette.ink).opacity(0.8))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    // MARK: banner

    private func banner(_ b: Banner) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "hourglass")
                .font(.system(size: 12))
                .foregroundColor(Color(Palette.ochre))
            VStack(alignment: .leading, spacing: 2) {
                Text(b.text).font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                if let d = b.detail {
                    Text(d).font(.system(size: 10.5)).foregroundColor(Color(Palette.mute)).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(b.sessions.enumerated()), id: \.offset) { _, title in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("–").foregroundColor(Color(Palette.mute))
                        Text(title).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 11.5))
                }
            }
            Spacer(minLength: 4)
            if b.switchNow {
                QuietButton(title: t("现在就切", "Switch now"), filled: true) { model.actions.switchNow() }
            }
            QuietButton(title: t("取消", "Cancel"), filled: false) { model.actions.cancelPending() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(Palette.ochre).opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(Palette.ochre).opacity(0.32), lineWidth: 1))
    }

    // MARK: timetable

    private var plan: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(t("接下来 24 小时", "Next 24 hours")).font(.system(size: 11.5, weight: .medium))
                Spacer(minLength: 8)
                Text(model.planNote)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundColor(Color(Palette.mute))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.steps.isEmpty {
                VStack(spacing: 0) {
                    ForEach(model.steps) { step in
                        PlanRow(step: step, first: step.id == model.steps.first?.id,
                                last: step.id == model.steps.last?.id && model.planEnd.isEmpty)
                    }
                    if !model.planEnd.isEmpty {
                        HStack(spacing: 10) {
                            Rail(top: true, bottom: false, dashed: true) { EmptyView() }
                            Text(model.planEnd)
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundColor(Color(model.planEndAlert ? Palette.clay : Palette.mute))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 20)
                    }
                }
            }
            if !model.fallback.isEmpty {
                // What is left with another model once no team is left for Fable.
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(Color(Palette.slate))
                        .frame(width: 9)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.fallback)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundColor(Color(Palette.slate))
                            .fixedSize(horizontal: false, vertical: true)
                        if !model.fallbackDetail.isEmpty {
                            Text(model.fallbackDetail)
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundColor(Color(Palette.mute))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
                .help(model.fallbackHelp)
            }
        }
    }

    // MARK: commands

    private var commands: some View {
        let a = model.actions
        let tools: [(String, String, () -> Void, Bool, String)] = [
            ("person.2", t("刷新 team", "Teams"), a.refreshTeams, true, t("读 Desktop 的 team 菜单，刷新 team 列表", "Read Desktop's team menu and refresh the team list")),
            ("globe", t("强切 Chrome", "Chrome"), a.forceChrome, true,
             t("强制把 Chrome 扩展切到 Desktop 的 team（重启 Chrome）", "Force the Chrome extension onto Desktop's team (restarts Chrome)")),
            ("waveform.path.ecg", t("查看状态", "Status"), a.status, true, t("Desktop、Chrome 扩展和连接的状态", "The state of Desktop, the Chrome extension and their connection")),
            ("square.and.arrow.down", t("一次性准备", "Setup"), a.setup, true,
             t("安装辅助脚本并打开扩展的跟随模式（会重启 Chrome 一次）", "Install the helper and turn on the extension's follow mode (restarts Chrome once)")),
            ("doc.text", t("日志", "Logs"), a.openLogs, false, t("打开日志文件夹", "Open the log folder")),
            ("slider.horizontal.3", t("编辑配置", "Config"), a.openConfig, false, t("打开配置文件", "Open the config file")),
            ("power", t("退出", "Quit"), a.quit, false, t("退出 ClaudeTeamHop", "Quit ClaudeTeamHop")),
        ]
        return VStack(spacing: 10) {
            HStack(spacing: 6) {
                SwitchButton(title: t("自动切换", "Auto-switch"), on: model.autoOn, help: t("到阈值自动切换", "Switch teams by itself at the threshold"),
                             english: model.english, action: a.toggleAuto)
                SwitchButton(title: t("登录时启动", "Open at login"), on: model.loginOn, help: t("登录这台 Mac 时启动", "Start when you log in to this Mac"),
                             english: model.english, action: a.toggleLogin)
                Spacer(minLength: 8)
                LanguageSwitch(english: model.english, set: a.setEnglish)
                QuietButton(title: t("刷新用量", "Refresh"), filled: false, icon: "arrow.clockwise") { a.refresh() }
                    .help(t("立即刷新所有 team 的用量", "Read every team's usage now"))
            }
            HStack(spacing: 0) {
                ForEach(tools.indices, id: \.self) { i in
                    let it = tools[i]
                    if i > 0 { Spacer(minLength: 0) }
                    ToolButton(icon: it.0, title: it.1, disabled: it.3 && model.busy, help: it.4, action: it.2)
                }
            }
        }
    }
}

// MARK: parts

/// A team's place, told by weight instead of color: filled ink for the current team, an ink
/// outline for the next, a faint outline for the ones that can be used, plain gray for the rest.
private struct RoleChip: View {
    var role: RaceRole
    var english = false

    /// English words are longer: the chip is wider.
    static func width(english: Bool) -> CGFloat { english ? 52 : 44 }

    var text: String {
        switch role {
        case .running: return english ? "Current" : "当前"
        case .next: return english ? "Next" : "下一个"
        case .ready: return english ? "Ready" : "可用"
        case .bench: return english ? "Waiting" : "等恢复"
        }
    }

    var body: some View {
        let ink = Color(Palette.ink)
        let shape = RoundedRectangle(cornerRadius: 4)
        Text(text)
            .font(.system(size: 9.5, weight: .medium))
            .tracking(0.3)
            .foregroundColor(Color(role == .running ? Palette.paper : role == .bench ? Palette.mute : Palette.ink))
            .frame(width: Self.width(english: english), height: 18)
            .background(shape.fill(role == .running ? ink : .clear))
            .overlay(shape.strokeBorder(role == .next ? ink.opacity(0.85) : Color(Palette.ink).opacity(role == .ready ? 0.2 : 0), lineWidth: 1))
    }
}

/// How wide the columns of the bar lines are: as wide as their longest text, so that no label and
/// no reset time is cut short.
struct BarWidths {
    static let bar: CGFloat = 70, percent: CGFloat = 32, space: CGFloat = 6, gap: CGFloat = 10
    static func resetsTitle(english: Bool) -> String { english ? "Resets" : "重置时间" }
    var label: CGFloat
    var resets: CGFloat

    var total: CGFloat { label + Self.space + Self.bar + Self.space + Self.percent + Self.gap + resets }

    init(_ rows: [PanelRow], english: Bool = false) {
        func width(_ texts: [String], _ font: NSFont) -> CGFloat {
            texts.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }.max() ?? 0
        }
        let bars = rows.flatMap(\.bars)
        label = width([english ? "Week" : "5 小时"] + bars.map(\.label), .systemFont(ofSize: 9.5)) + 1
        resets = max(width([Self.resetsTitle(english: english)], .systemFont(ofSize: 9.5)),
                     width(bars.map(\.resets), .monospacedDigitSystemFont(ofSize: 10, weight: .regular))) + 1
    }
}

private struct TeamRow: View {
    var row: PanelRow
    var busy: Bool
    var widths: BarWidths
    var english = false
    var tap: () -> Void
    @State private var hover = false

    var clickable: Bool { row.role != .running && !busy }

    var body: some View {
        HStack(spacing: 12) {
            RoleChip(role: row.role, english: english)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .font(.system(size: 12.5, weight: row.role == .running ? .semibold : .medium))
                    .foregroundColor(Color(row.role == .bench ? Palette.mute : Palette.ink))
                    .fixedSize(horizontal: false, vertical: true)
                Text(row.detail).font(.system(size: 10.5)).foregroundColor(Color(Palette.mute)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            VStack(spacing: 4) {
                ForEach(row.bars.indices, id: \.self) { UsedBar(bar: row.bars[$0], widths: widths) }
            }
            .frame(width: widths.total)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(Palette.ink).opacity(hover && clickable ? 0.05 : 0)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { if clickable { tap() } }
        .help(clickable ? (english ? "Click to switch to \(row.name)" : "点一下切到 \(row.name)") : row.name)
    }
}

/// One limit: its name, a bar that fills up as it is used, the percent used, and when it resets.
private struct UsedBar: View {
    var bar: PanelBar
    var widths: BarWidths

    var body: some View {
        HStack(spacing: 0) {
            Text(bar.label).font(.system(size: 9.5)).foregroundColor(Color(Palette.mute))
                .lineLimit(1)
                .frame(width: widths.label, alignment: .leading)
                .padding(.trailing, BarWidths.space)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(Palette.ink).opacity(0.10))
                    if let used = bar.used, used >= 0.5 {
                        Capsule().fill(Color(Palette.used(used)))
                            .frame(width: max(3, geo.size.width * min(100, used) / 100))
                    }
                }
            }
            .frame(width: BarWidths.bar, height: 3)
            Text(bar.used.map { "\(Int($0.rounded()))%" } ?? "–")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .frame(width: BarWidths.percent + BarWidths.space, alignment: .trailing)
            Text(bar.resets)
                .font(.system(size: 10).monospacedDigit())
                .foregroundColor(Color(Palette.mute))
                .lineLimit(1)
                .frame(width: widths.resets + BarWidths.gap, alignment: .trailing)
        }
        .animation(.easeOut(duration: 0.8), value: bar.used)
        .help(bar.help)
    }
}

/// The line down the left of the timetable, with a mark on it.
private struct Rail<Mark: View>: View {
    var top: Bool
    var bottom: Bool
    var dashed = false
    @ViewBuilder var mark: () -> Mark

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                line(top)
                line(bottom)
            }
            mark()
        }
        .frame(width: 9)
    }

    private func line(_ shown: Bool) -> some View {
        GeometryReader { geo in
            Path { p in
                p.move(to: CGPoint(x: geo.size.width / 2, y: 0))
                p.addLine(to: CGPoint(x: geo.size.width / 2, y: geo.size.height))
            }
            .stroke(Color(Palette.ink).opacity(shown ? 0.22 : 0), style: StrokeStyle(lineWidth: 1, dash: dashed ? [2, 2] : []))
        }
    }
}

/// One line of the timetable: a mark on the rail, the time, what happens, and how far off it is.
private struct PlanRow: View {
    var step: PlanStep
    var first: Bool
    var last: Bool

    var body: some View {
        let paper = Color(Palette.paper), ink = Color(Palette.ink)
        HStack(spacing: 10) {
            Rail(top: !first, bottom: !last) {
                switch step.kind {
                case .now: Circle().fill(ink).frame(width: 7, height: 7)
                case .alert: Circle().fill(Color(Palette.clay)).frame(width: 7, height: 7)
                default: Circle().fill(paper).overlay(Circle().strokeBorder(ink.opacity(0.75), lineWidth: 1.2)).frame(width: 7, height: 7)
                }
            }
            Text(step.time)
                .font(.system(size: 11, weight: step.kind == .now ? .medium : .regular).monospacedDigit())
                .foregroundColor(Color(step.kind == .now ? Palette.ink : Palette.mute))
                .frame(width: 62, alignment: .leading)
            Text(step.text)
                .font(.system(size: 11.5, weight: step.kind == .now ? .medium : .regular))
                .foregroundColor(Color(step.kind == .alert ? Palette.clay : Palette.ink))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(step.away)
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundColor(Color(Palette.mute))
                .lineLimit(1)
                .fixedSize()
        }
        .frame(minHeight: 22)
        .help(step.why)
    }
}

/// An on/off setting: its name with a small switch, drawn in ink.
private struct SwitchButton: View {
    var title: String
    var on: Bool
    var help: String
    var english = false
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        let ink = Color(Palette.ink)
        Button(action: action) {
            HStack(spacing: 7) {
                Capsule()
                    .fill(on ? ink.opacity(0.88) : ink.opacity(0.16))
                    .frame(width: 24, height: 14)
                    .overlay(alignment: on ? .trailing : .leading) {
                        Circle().fill(Color(Palette.paper)).frame(width: 10, height: 10).padding(.horizontal, 2)
                    }
                Text(title).font(.system(size: 11)).foregroundColor(Color(on ? Palette.ink : Palette.mute)).lineLimit(1)
            }
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(ink.opacity(hover ? 0.06 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: on)
        .help(help + (english ? (on ? " (now on; click to turn off)" : " (now off; click to turn on)")
                              : (on ? "（现在：开，点一下关掉）" : "（现在：关，点一下打开）")))
    }
}

/// The panel's language: 中 or EN, the one in use filled with ink.
private struct LanguageSwitch: View {
    var english: Bool
    var set: (Bool) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        HStack(spacing: 0) {
            part("中", on: !english) { set(false) }
            part("EN", on: english) { set(true) }
        }
        .padding(2)
        .overlay(shape.strokeBorder(Color(Palette.ink).opacity(0.22), lineWidth: 1))
        .help(english ? "Panel language: English (点「中」换成中文)" : "面板语言：中文（click EN for English）")
    }

    private func part(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(Color(on ? Palette.paper : Palette.mute))
                .frame(width: 24, height: 18)
                .background(RoundedRectangle(cornerRadius: 3.5).fill(on ? Color(Palette.ink) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: on)
    }
}

/// A tool that is used now and then: a plain line icon over its name.
private struct ToolButton: View {
    var icon: String
    var title: String
    var disabled: Bool
    var help: String
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .regular))
                    .frame(width: 22, height: 16)
                Text(title).font(.system(size: 10)).opacity(0.78).lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 6)
            .frame(minWidth: 44, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(Palette.ink).opacity(hover ? 0.06 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .onHover { hover = $0 }
        .help(help)
    }
}

/// A small button in the panel's own style: filled ink, or a thin outline.
private struct QuietButton: View {
    var title: String
    var filled: Bool
    var icon: String? = nil
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.system(size: 10, weight: .medium)) }
                Text(title).font(.system(size: 11, weight: .medium))
            }
                .foregroundColor(Color(filled ? Palette.paper : Palette.ink))
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(shape.fill(filled ? Color(Palette.ink).opacity(hover ? 0.82 : 1) : Color(Palette.ink).opacity(hover ? 0.07 : 0)))
                .overlay(shape.strokeBorder(Color(Palette.ink).opacity(filled ? 0 : 0.22), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Fills the popover, its arrow included, with the panel's paper color, so that what is behind
/// the popover does not tint it.
final class PaperView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() { layer?.backgroundColor = Palette.paper.cgColor }

    /// Puts a paper view at the back of the frame the popover draws itself in.
    static func back(_ popover: NSPopover) {
        guard let frame = popover.contentViewController?.view.window?.contentView?.superview,
              !frame.subviews.contains(where: { $0 is PaperView }) else { return }
        frame.addSubview(PaperView(frame: frame.bounds), positioned: .below, relativeTo: frame.subviews.first)
    }
}

// MARK: status item icon

enum StatusIcon {
    /// A ring that fills as the current team is used, in percent: an empty ring when nothing is
    /// used, a full one when it is used up, a faint ring alone when that is unknown.
    /// Drawn as a template so it follows the menu bar's color.
    static func image(used: Double?) -> NSImage {
        let img = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let radius: CGFloat = 5.9
            let track = NSBezierPath()
            track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            track.lineWidth = 1.8
            NSColor.black.withAlphaComponent(0.3).setStroke()
            track.stroke()
            if let used, used > 0 {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * min(1, used / 100), clockwise: true)
                arc.lineWidth = 1.8
                arc.lineCapStyle = .round
                NSColor.black.setStroke()
                arc.stroke()
            }
            return true
        }
        img.isTemplate = true
        return img
    }
}

// MARK: a picture of the panel

enum PanelPicture {
    /// Draws the panel with `model` into a PNG at `url`.
    @MainActor
    static func write(_ model: PanelModel, to url: URL, scale: CGFloat = 2, dark: Bool = false) -> Bool {
        let view = PanelView(model: model)
            .environment(\.colorScheme, dark ? .dark : .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        var drawn: CGImage?
        (NSAppearance(named: dark ? .darkAqua : .aqua) ?? .currentDrawing()).performAsCurrentDrawingAppearance { drawn = renderer.cgImage }
        guard let cg = drawn else { return false }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: url)) != nil
    }
}
