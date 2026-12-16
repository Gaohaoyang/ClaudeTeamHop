import AppKit
import SwiftUI

/// The panel's colors: one per role, plus amber and orange for warnings. No red.
enum Palette {
    static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }
    static let running = rgb(0x1d3fd8)
    static let next = rgb(0x0F6E56)
    static let ready = rgb(0x639922)
    static let bench = rgb(0x8a8f99)
    static let gold = rgb(0xEF9F27)
    static let amber = rgb(0xBA7517)
    static let orange = rgb(0xD85A30)

    static func role(_ r: RaceRole) -> NSColor {
        switch r {
        case .running: return running
        case .next: return next
        case .ready: return ready
        case .bench: return bench
        }
    }

    /// Green while plenty is left, amber below 30%, orange below 10%.
    static func left(_ left: Double) -> NSColor { left < 10 ? orange : left < 30 ? amber : ready }
}


/// One team in the list.
struct PanelRow: Identifiable, Equatable {
    var id: String { org }
    var org: String
    var name: String
    var short: String
    var role: RaceRole
    var fiveLeft: Double?
    var weekLeft: Double?
    /// "3 小时 40 分后到 90%", "2 天 3 小时后回来 · Fable 周 87%".
    var detail: String
}

/// A strip of the forecast: the stretch one team is in use.
struct LegBar: Identifiable, Equatable {
    var id: Int
    var short: String
    var fraction: Double
    var color: NSColor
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
    /// The header turns orange when something needs attention, teal while switching.
    @Published var tone: HeaderTone = .normal
    /// Whether the panel is open.
    @Published var active = false
    var actions = PanelActions()
}

private extension Color {
    init(_ c: NSColor) { self.init(nsColor: c) }
}

struct PanelView: View {
    @ObservedObject var model: PanelModel
    static let width: CGFloat = 520

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let b = model.banner { banner(b) }
            statusLine
            forecast
            VStack(spacing: 0) {
                ForEach(model.rows) { row in
                    TeamRow(row: row, busy: model.busy) { model.actions.switchTo(row.name) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
            commands
        }
        .padding(12)
        .frame(width: Self.width)
    }

    // MARK: header

    private var header: some View {
        let base: NSColor = model.tone == .alert ? Palette.orange : model.tone == .busy ? Palette.next : Palette.running
        return VStack(alignment: .leading, spacing: 4) {
            Text(model.headline)
                .font(.system(size: 19, weight: .bold))
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)
            if !model.subline.isEmpty {
                Text(model.subline)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(
            LinearGradient(colors: [Color(base), Color(base.blended(withFraction: 0.35, of: .black) ?? base)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)))
    }

    // MARK: banner and status

    private func banner(_ b: Banner) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "hourglass")
                .foregroundColor(Color(Palette.amber))
            VStack(alignment: .leading, spacing: 2) {
                Text(b.text).font(.system(size: 12, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                if let d = b.detail {
                    Text(d).font(.system(size: 10)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if b.switchNow {
                Button("现在就切") { model.actions.switchNow() }.controlSize(.small)
            }
            Button("取消") { model.actions.cancelPending() }.controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(Palette.gold).opacity(0.16)))
    }

    private var statusLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(model.status.isEmpty ? " " : model.status)
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Text(model.updated).font(.system(size: 10)).foregroundColor(.secondary)
        }
    }

    // MARK: forecast

    private var forecast: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.forecastText).font(.system(size: 11, weight: .medium))
            if !model.legs.isEmpty { strip }
        }
    }

    private var strip: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                HStack(spacing: 1.5) {
                    ForEach(model.legs) { leg in
                        ZStack {
                            if leg.idle {
                                Rectangle().fill(Color.secondary.opacity(0.18))
                            } else {
                                Rectangle().fill(Color(leg.color))
                            }
                            if leg.fraction * geo.size.width > 18 {
                                Text(leg.short)
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundColor(leg.idle ? .secondary : .white)
                                    .lineLimit(1)
                            }
                        }
                        .help(leg.range)
                        .frame(width: max(2, leg.fraction * (geo.size.width - CGFloat(model.legs.count) * 1.5)))
                    }
                }
            }
            .frame(height: 16)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            HStack {
                Text("现在")
                Spacer()
                Text(model.forecastEnd)
            }
            .font(.system(size: 9))
            .foregroundColor(.secondary)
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
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
            ForEach(items.indices, id: \.self) { i in
                let it = items[i]
                CommandButton(icon: it.0, title: it.1, on: it.2, disabled: it.4 && model.busy, help: it.5, action: it.3)
            }
        }
    }
}

// MARK: parts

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
        Text(text)
            .font(.system(size: 9.5, weight: .bold))
            .foregroundColor(.white)
            .frame(width: 40, height: 17)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color(Palette.role(role))))
    }
}

private struct TeamRow: View {
    var row: PanelRow
    var busy: Bool
    var tap: () -> Void
    @State private var hover = false

    var clickable: Bool { row.role != .running && !busy }

    var body: some View {
        HStack(spacing: 8) {
            RoleChip(role: row.role)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name).font(.system(size: 12, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                Text(row.detail).font(.system(size: 10)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            VStack(spacing: 3) {
                LeftBar(label: "5 小时", left: row.fiveLeft)
                LeftBar(label: "周", left: row.weekLeft)
            }
            .frame(width: 150)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(
            row.role == .running ? Color(Palette.running).opacity(0.10) : Color.primary.opacity(hover && clickable ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { if clickable { tap() } }
        .help(clickable ? "点一下切到 \(row.name)" : row.name)
    }
}

private struct LeftBar: View {
    var label: String
    var left: Double?

    var body: some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 9)).foregroundColor(.secondary).frame(width: 28, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.18))
                    if let left {
                        Capsule().fill(Color(Palette.left(left)))
                            .frame(width: max(3, geo.size.width * left / 100))
                    }
                }
            }
            .frame(height: 5)
            Text(left.map { "\(Int($0.rounded()))%" } ?? "–")
                .font(.system(size: 9, weight: .medium).monospacedDigit())
                .frame(width: 30, alignment: .trailing)
        }
        .animation(.easeOut(duration: 0.8), value: left)
    }
}

private struct CommandButton: View {
    var icon: String
    var title: String
    var on: Bool?
    var disabled: Bool
    var help: String
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 14, weight: .medium))
                Text(title).font(.system(size: 9.5)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            .foregroundColor(on == true ? .white : .primary)
            .background(RoundedRectangle(cornerRadius: 8).fill(
                on == true ? Color(Palette.running) : Color.primary.opacity(hover ? 0.10 : 0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .onHover { hover = $0 }
        .help(help + (on.map { $0 ? "（现在：开）" : "（现在：关）" } ?? ""))
    }
}

// MARK: status item icon

enum BatonIcon {
    /// A baton with two motion lines, drawn as a template so it follows the menu bar's color.
    static func image() -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { _ in
            NSColor.black.set()
            let rod = NSBezierPath(roundedRect: NSRect(x: -1.8, y: -6.5, width: 3.6, height: 13), xRadius: 1.8, yRadius: 1.8)
            var t = AffineTransform(translationByX: 11, byY: 8)
            t.rotate(byDegrees: -42)
            rod.transform(using: t)
            rod.fill()
            for (y, w) in [(10.5, 5.0), (6.5, 7.0)] {
                let line = NSBezierPath(roundedRect: NSRect(x: 0.5, y: y, width: w, height: 1.6), xRadius: 0.8, yRadius: 0.8)
                line.fill()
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
    static func write(_ model: PanelModel, to url: URL, scale: CGFloat = 2) -> Bool {
        let view = PanelView(model: model).background(Color(NSColor.windowBackgroundColor))
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let cg = renderer.cgImage else { return false }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: url)) != nil
    }
}
