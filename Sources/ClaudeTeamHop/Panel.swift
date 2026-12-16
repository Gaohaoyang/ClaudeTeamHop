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

    /// How dark a team's stretch of the forecast is: the current team is solid ink, later ones fade.
    static func shade(_ r: RaceRole) -> Double {
        switch r {
        case .running: return 0.88
        case .next: return 0.30
        case .ready: return 0.17
        case .bench: return 0.09
        }
    }

    /// Sage while little is used, ochre from 70%, clay from 90%.
    static func used(_ used: Double) -> NSColor { used >= 90 ? clay : used >= 70 ? ochre : sage }
}


/// One team in the list.
struct PanelRow: Identifiable, Equatable {
    var id: String { org }
    var org: String
    var name: String
    var short: String
    var role: RaceRole
    /// Percent used of the 5-hour window and of the tighter week.
    var fiveUsed: Double?
    var weekUsed: Double?
    /// "3 小时 40 分后到 90%", "2 天 3 小时后回来 · Fable 周 87%".
    var detail: String
}

/// A strip of the forecast: the stretch one team is in use.
struct LegBar: Identifiable, Equatable {
    var id: Int
    var short: String
    var fraction: Double
    /// How dark the strip is, 0…1 of ink.
    var shade: Double
    /// "Borealis 今天 13:00 – 明天 02:10，5 小时到 90%", for the tooltip.
    var range = ""
    /// No team can be used in this stretch.
    var idle = false
}

/// A switch or reset that is about to happen, or a switch waiting for sessions.
struct Banner: Equatable {
    var text: String
    var detail: String?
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
}

enum HeaderTone { case normal, busy, alert }

final class PanelModel: ObservableObject {
    @Published var rows: [PanelRow] = []
    @Published var headline = "正在读取用量…"
    @Published var subline = ""
    @Published var banner: Banner?
    @Published var status = ""
    @Published var updated = ""
    @Published var legs: [LegBar] = []
    @Published var forecastText = ""
    @Published var forecastEnd = ""
    @Published var busy = false
    @Published var autoOn = true
    @Published var loginOn = false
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

struct PanelView: View {
    @ObservedObject var model: PanelModel
    static let width: CGFloat = 520

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let b = model.banner { banner(b) }
            Hairline()
            forecast
            Hairline()
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Text("已用额度").font(.system(size: 9.5)).tracking(0.5).foregroundColor(Color(Palette.mute))
                }
                .padding(.horizontal, 6)
                .padding(.top, 2)
                ForEach(Array(model.rows.enumerated()), id: \.element.id) { i, row in
                    if i > 0 { Hairline().padding(.leading, 62) }
                    TeamRow(row: row, busy: model.busy) { model.actions.switchTo(row.name) }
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
                    Text(model.status)
                        .font(.system(size: 11))
                        .foregroundColor(Color(Palette.mute))
                        .fixedSize(horizontal: false, vertical: true)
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
            }
            Spacer(minLength: 4)
            if b.switchNow {
                QuietButton(title: "现在就切", filled: true) { model.actions.switchNow() }
            }
            QuietButton(title: "取消", filled: false) { model.actions.cancelPending() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(Palette.ochre).opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(Palette.ochre).opacity(0.32), lineWidth: 1))
    }

    // MARK: forecast

    private var forecast: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.forecastText).font(.system(size: 11.5, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            if !model.legs.isEmpty { strip }
        }
    }

    private var strip: some View {
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(model.legs) { leg in
                        ZStack {
                            if leg.idle {
                                Rectangle().fill(Color(Palette.ink).opacity(0.05))
                            } else {
                                Rectangle().fill(Color(Palette.ink).opacity(leg.shade))
                            }
                            if leg.fraction * geo.size.width > 18 {
                                Text(leg.short)
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundColor(Color(leg.idle ? Palette.mute : leg.shade > 0.45 ? Palette.paper : Palette.ink))
                                    .lineLimit(1)
                            }
                        }
                        .help(leg.range)
                        .frame(width: max(2, leg.fraction * (geo.size.width - CGFloat(model.legs.count) * 2)))
                    }
                }
            }
            .frame(height: 18)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            HStack {
                Text("现在")
                Spacer()
                Text(model.forecastEnd)
            }
            .font(.system(size: 9.5).monospacedDigit())
            .foregroundColor(Color(Palette.mute))
        }
    }

    // MARK: commands

    private var commands: some View {
        let a = model.actions
        let items: [(String, String, Bool?, () -> Void, Bool, String)] = [
            ("bolt.horizontal.circle", "自动切换", model.autoOn, a.toggleAuto, false, "到阈值自动切换：开/关"),
            ("arrow.clockwise", "刷新用量", nil, a.refresh, false, "立即刷新所有 team 的用量"),
            ("list.bullet.rectangle", "刷新 team", nil, a.refreshTeams, true, "读 Desktop 的 team 菜单，刷新 team 列表"),
            ("stethoscope", "查看状态", nil, a.status, true, "Desktop、Chrome 扩展和连接的状态"),
            ("wrench.and.screwdriver", "一次性准备", nil, a.setup, true, "安装辅助脚本并打开扩展的跟随模式（会重启 Chrome 一次）"),
            ("arrow.triangle.2.circlepath", "强切 Chrome", nil, a.forceChrome, true, "强制把 Chrome 扩展切到 Desktop 的 team（重启 Chrome）"),
            ("power", "登录启动", model.loginOn, a.toggleLogin, false, "登录时启动：开/关"),
            ("doc.text.magnifyingglass", "日志", nil, a.openLogs, false, "打开日志文件夹"),
            ("slider.horizontal.3", "编辑配置", nil, a.openConfig, false, "打开配置文件"),
            ("xmark.circle", "退出", nil, a.quit, false, "退出 ClaudeTeamHop"),
        ]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 5), spacing: 2) {
            ForEach(items.indices, id: \.self) { i in
                let it = items[i]
                CommandButton(icon: it.0, title: it.1, on: it.2, disabled: it.4 && model.busy, help: it.5, action: it.3)
            }
        }
    }
}

// MARK: parts

/// A team's place, told by weight instead of color: filled ink for the current team, an ink
/// outline for the next, a faint outline for the ones that can be used, plain gray for the rest.
private struct RoleChip: View {
    var role: RaceRole

    var text: String {
        switch role {
        case .running: return "当前"
        case .next: return "下一个"
        case .ready: return "可用"
        case .bench: return "等恢复"
        }
    }

    var body: some View {
        let ink = Color(Palette.ink)
        let shape = RoundedRectangle(cornerRadius: 4)
        Text(text)
            .font(.system(size: 9.5, weight: .medium))
            .tracking(0.3)
            .foregroundColor(Color(role == .running ? Palette.paper : role == .bench ? Palette.mute : Palette.ink))
            .frame(width: 44, height: 18)
            .background(shape.fill(role == .running ? ink : .clear))
            .overlay(shape.strokeBorder(role == .next ? ink.opacity(0.85) : Color(Palette.ink).opacity(role == .ready ? 0.2 : 0), lineWidth: 1))
    }
}

private struct TeamRow: View {
    var row: PanelRow
    var busy: Bool
    var tap: () -> Void
    @State private var hover = false

    var clickable: Bool { row.role != .running && !busy }

    var body: some View {
        HStack(spacing: 12) {
            RoleChip(role: row.role)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .font(.system(size: 12.5, weight: row.role == .running ? .semibold : .medium))
                    .foregroundColor(Color(row.role == .bench ? Palette.mute : Palette.ink))
                    .fixedSize(horizontal: false, vertical: true)
                Text(row.detail).font(.system(size: 10.5)).foregroundColor(Color(Palette.mute)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            VStack(spacing: 6) {
                UsedBar(label: "5 小时", used: row.fiveUsed)
                UsedBar(label: "周", used: row.weekUsed)
            }
            .frame(width: 156)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(Palette.ink).opacity(hover && clickable ? 0.05 : 0)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { if clickable { tap() } }
        .help(clickable ? "点一下切到 \(row.name)" : row.name)
    }
}

/// How much of a limit is used: the bar fills up as it is used.
private struct UsedBar: View {
    var label: String
    var used: Double?

    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 9.5)).foregroundColor(Color(Palette.mute)).frame(width: 30, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(Palette.ink).opacity(0.10))
                    if let used, used >= 0.5 {
                        Capsule().fill(Color(Palette.used(used)))
                            .frame(width: max(3, geo.size.width * min(100, used) / 100))
                    }
                }
            }
            .frame(height: 3)
            Text(used.map { "\(Int($0.rounded()))%" } ?? "–")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .frame(width: 32, alignment: .trailing)
        }
        .animation(.easeOut(duration: 0.8), value: used)
        .help(used.map { "\(label)已用 \(Int($0.rounded()))%" } ?? "\(label)用量未知")
    }
}

private struct CommandButton: View {
    var icon: String
    var title: String
    /// For a switch: whether it is on. A small lamp in the corner shows it.
    var on: Bool?
    var disabled: Bool
    var help: String
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 14))
                    .frame(width: 20, height: 18)
                    .overlay(alignment: .topTrailing) {
                        if let on {
                            Circle()
                                .fill(on ? Color(Palette.sage) : .clear)
                                .overlay(Circle().strokeBorder(Color(Palette.ink).opacity(on ? 0 : 0.3), lineWidth: 1))
                                .frame(width: 6, height: 6)
                                .offset(x: 8, y: -2)
                        }
                    }
                Text(title).font(.system(size: 9.5)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(Palette.ink).opacity(hover ? 0.06 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .onHover { hover = $0 }
        .help(help + (on.map { $0 ? "（现在：开）" : "（现在：关）" } ?? ""))
    }
}

/// A small button in the panel's own style: filled ink, or a thin outline.
private struct QuietButton: View {
    var title: String
    var filled: Bool
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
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
