#if compiler(>=6.0) && canImport(Testing)
import Foundation
import Testing
import FlashPillCore

@Suite("更新提醒与隐私选择")
struct UpdatePolicyTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("首次不联网；同意才检查，手动不改变授权")
    func consent() {
        var p = UpdatePolicy()
        #expect(p.consent == nil)
        #expect(p.nextEvent(at: now) == nil)
        p.recordCheck(at: now)
        #expect(p.nextEvent(at: now) == nil)
        p.consent = true
        #expect(p.nextEvent(at: now) == .check(now.addingTimeInterval(86400)))
        p.consent = false
        #expect(p.nextEvent(at: now.addingTimeInterval(180000)) == nil)
    }

    @Test("启动、常驻和失败重试共用 24 小时间隔；时钟回拨不永久卡住")
    func interval() {
        var p = UpdatePolicy()
        p.consent = true
        #expect(p.nextEvent(at: now) == .check(now))
        p.recordCheck(at: now)
        let due = now.addingTimeInterval(86400)
        #expect(p.nextEvent(at: due.addingTimeInterval(-1)) == .check(due))
        #expect(p.nextEvent(at: due.addingTimeInterval(31)) == .check(due.addingTimeInterval(31)))
        let past = now.addingTimeInterval(-90000)
        #expect(p.nextEvent(at: past) == .check(past))
    }

    @Test("按版本跳过并持久化，手动或下一版仍显示")
    func skip() throws {
        var p = UpdatePolicy()
        p.skip("2.5.0")
        let saved = try JSONDecoder().decode(UpdatePolicy.self, from: JSONEncoder().encode(p))
        #expect(!saved.canPresent("2.5.0", manual: false, at: now))
        #expect(saved.canPresent("2.5.0", manual: true, at: now))
        #expect(saved.canPresent("2.5.1", manual: false, at: now))
    }

    @Test("离线也支持一次本地提醒，自动检查已开启时延至提醒到期再联网")
    func later() throws {
        var p = UpdatePolicy()
        p.skip("2.5.0")
        p.remindLater("2.5.0", at: now)
        p = try JSONDecoder().decode(UpdatePolicy.self, from: JSONEncoder().encode(p))
        let due = now.addingTimeInterval(86400)
        #expect(p.skipped == nil)
        #expect(p.nextEvent(at: now) == .reminder(due, "2.5.0"))
        #expect(!p.canPresent("2.5.0", manual: false, at: now))
        #expect(p.canPresent("2.5.0", manual: true, at: now))
        #expect(p.canPresent("2.5.0", manual: false, at: due))
        p.consent = true
        #expect(p.nextEvent(at: now) == .check(due))
        p.clearReminder()
        p.consent = false
        #expect(p.nextEvent(at: due) == nil)
    }
}

@Test("更新说明仅保留正文和标题，不加载链接或重复显示安装附录")
func releaseNotesText() {
    let lines = ReleaseSummary.lines("### 亮点\n- **回放** `MP4`\n[文档](https://example.org)\n### 安装 · macOS 14+\n附件")
    #expect(lines.map(\.text) == ["亮点", "• 回放 MP4", "文档"])
    #expect(lines.first?.heading == true)
    #expect(ReleaseSummary.lines("更新内容\n## 安装与校验\n脚本").map(\.text) == ["更新内容"])
    #expect(ReleaseSummary.lines("").count == 1)
}
#endif
