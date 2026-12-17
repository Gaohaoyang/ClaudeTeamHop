import XCTest
@testable import ClaudeTeamHop

/// 12-17: a switch's report under the headline was one paragraph of eight parts, too long to
/// take in. The panel lists it: what happened on top, then a row per labelled part, each point
/// on its own line.
final class StatusTextTests: XCTestCase {
    let report = "已切到 Team b｜原因：自动：Fable 周用量 100%，到了切换阈值；等满 10m0s，还有 1 个会话在跑"
        + "｜会话：新增 3 个、更新 15 个｜Desktop：已切到 Team b，并重启了 Desktop（0m5s）"
        + "｜Chrome：扩展已跟到 Team b（未重启 Chrome）；Desktop 现在没连 Chrome，下次用时会连上｜登录：不需要｜接力：已送达 1/1；换模型 2/2"
        + "｜Connector：Team b 里还要连：Hex（已在 Chrome 打开 connector 设置页并放到最前面：点它们旁边的 Connect 授权一次；以后不用再连）；Team b 没开放 Google Drive"

    func testAReportIsListed() {
        let (title, items) = StatusText.parse(report)
        XCTAssertEqual(title, ["已切到 Team b"])
        XCTAssertEqual(items.map(\.label), ["原因", "会话", "Desktop", "Chrome", "登录", "接力", "Connector"])
        XCTAssertEqual(items[0].lines, ["自动：Fable 周用量 100%，到了切换阈值", "等满 10m0s，还有 1 个会话在跑"])
        XCTAssertEqual(items[5].lines, ["已送达 1/1", "换模型 2/2"])
    }

    /// A "；" or "：" inside brackets belongs to the point it is in.
    func testBracketsStayWhole() {
        let connector = StatusText.parse(report).items.last
        XCTAssertEqual(connector?.lines, ["Team b 里还要连：Hex（已在 Chrome 打开 connector 设置页并放到最前面：点它们旁边的 Connect 授权一次；以后不用再连）",
                                          "Team b 没开放 Google Drive"])
    }

    /// A sentence with a "：" in it is not a label.
    func testOtherStatusesStayOneLine() {
        for s in ["✓ 刚用掉 Team b 的免费重置：5 小时 96% → 0%", "演练，没有真的切 team：本来会切到 Team b", "Switched to Team b", "正在刷新用量…"] {
            let (title, items) = StatusText.parse(s)
            XCTAssertEqual(title, [s]); XCTAssertTrue(items.isEmpty, s)
        }
    }

    /// The note that Chrome stays behind comes first, in English too.
    func testANoteBeforeTheReportIsOnTop() {
        XCTAssertEqual(StatusText.parse("Chrome 扩展先留在 Team a，Desktop 重连 Chrome 后自动跟过来｜已切到 Team b｜会话：新增 1 个").title,
                       ["Chrome 扩展先留在 Team a，Desktop 重连 Chrome 后自动跟过来", "已切到 Team b"])
        XCTAssertEqual(StatusText.parse("The Chrome extension stays on Team a for now | Switched to Team b").title,
                       ["The Chrome extension stays on Team a for now", "Switched to Team b"])
    }
}
