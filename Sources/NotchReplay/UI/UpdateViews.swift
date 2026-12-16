import AppKit
import SwiftUI
import FlashPillCore

struct UpdateChoice: View {
    @ObservedObject var center: UpdateCenter
    var body: some View {
        if center.policy.consent == nil {
            VStack(alignment: .leading, spacing: 6) {
                Text("自动检查新版本？").font(.headline)
                Text("开启后，每 24 小时最多查询一次 GitHub，不上传录屏或声音。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("保持关闭") { center.optIn(false) }
                    Button("开启自动检查") { center.optIn(true) }
                }.controlSize(.small)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

struct AboutPane: View {
    @ObservedObject var center: UpdateCenter
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 66, height: 66)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("FlashPill 闪回胶囊").font(.system(size: 23, weight: .bold, design: .rounded))
                            Text(verbatim: "v" + center.installed).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Text("先发生，再决定要不要记录。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("软件更新", systemImage: "arrow.triangle.2.circlepath").font(.headline)
                            Spacer()
                            Link("更新日志 ↗", destination: ProjectLinks.releases)
                            Button("检查更新") { center.check() }.buttonStyle(.borderedProminent)
                        }
                        if center.policy.consent == nil {
                            UpdateChoice(center: center)
                        } else {
                            Toggle("自动检查新版本", isOn: Binding(get: { center.policy.consent == true }, set: { center.optIn($0) }))
                                .toggleStyle(.switch).controlSize(.small)
                            Text("仅在运行期间检查 GitHub，每 24 小时最多一次。下载和安装都需要你确认。")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if center.localBuild {
                            Text("本机签名版 · 建议沿用原签名升级。改装社区版可能需要重新授权屏幕录制和麦克风。")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if let date = center.policy.lastAttempt {
                            Text("上次检查：\(date.formatted(date: .abbreviated, time: .shortened))  \(center.lastResult ?? "")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let v = center.policy.skipped {
                            HStack { Text("已跳过 \(v)"); Button("恢复提醒") { center.restoreReminders() } }
                                .controlSize(.small)
                        } else if let date = center.policy.reminderDate {
                            HStack {
                                Text("下次提醒：\(date.formatted(date: .abbreviated, time: .shortened))")
                                Button("取消提醒") { center.restoreReminders() }
                            }.controlSize(.small)
                        }
                    }.padding(10)
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("建议与反馈", systemImage: "bubble.left.and.bubble.right").font(.headline)
                        Text("在浏览器中填写并提交公开的 GitHub 表单，请勿附上私人录屏或日志。")
                            .font(.callout).foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            issue("反馈问题", "ladybug", "bug_report.yml", .orange)
                            issue("提出建议", "lightbulb", "feature_request.yml", .blue)
                            issue("录制与导出", "film", "compatibility.yml", .teal)
                        }
                    }.padding(10)
                }
                HStack(spacing: 17) {
                    Link("官方网站 ↗", destination: ProjectLinks.website)
                    Link("隐私说明 ↗", destination: ProjectLinks.privacy)
                    Spacer()
                    Link(destination: ProjectLinks.repository) { Label("在 GitHub 上加星", systemImage: "star") }
                }.font(.callout)
                Text("回放在本机处理。更新和反馈不会自动上传音画、日志或保存路径。")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: 770)
        }.frame(maxWidth: .infinity)
    }

    private func issue(_ label: String, _ icon: String, _ template: String, _ color: Color) -> some View {
        Link(destination: ProjectLinks.issue(template)) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(color)
                Text(label).fontWeight(.medium).foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
            }.padding(12).frame(maxWidth: .infinity).background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain)
    }
}

struct UpdateView: View {
    @ObservedObject var center: UpdateCenter
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 54, height: 54)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.title2.bold())
                    Text("FlashPill  ·  当前版本 \(center.installed)").foregroundStyle(.secondary)
                }
                Spacer()
                Link("发布页 ↗", destination: ProjectLinks.releases).font(.callout)
            }
            Divider()
            switch center.phase {
            case .checking, .idle:
                progress("正在查询 GitHub 最新正式版…")
            case .current(let version):
                status("checkmark.circle.fill", .green, version.description == center.installed
                       ? "你正在使用最新正式版。" : "GitHub 最新正式版为 \(version)，低于本机版本。无需更新。")
                UpdateChoice(center: center)
                done
            case .available(let release):
                notes(release)
                if center.localBuild {
                    Label("当前为本机签名版。下载的是社区版，切换签名可能需要重新授权屏幕录制和麦克风。", systemImage: "exclamationmark.triangle")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("跳过此版本") { center.skip(release.version.description) }
                    Spacer()
                    Button("稍后提醒") { center.later(release.version.description) }.help("24 小时后提醒，应用未运行时下次启动提醒")
                    #if arch(arm64)
                    Button("下载并校验") { center.download(release) }.buttonStyle(.borderedProminent)
                    #else
                    Link("社区包仅支持 Apple Silicon ↗", destination: ProjectLinks.releases)
                    #endif
                }
            case .reminder(let version):
                status("clock.fill", .blue, "你之前选择稍后提醒。上次发现了 \(version)，请联网确认最新正式版。")
                HStack {
                    Button("跳过此版本") { center.skip(version) }; Spacer()
                    Button("稍后提醒") { center.later(version) }
                    Button("检查更新") { center.check() }.buttonStyle(.borderedProminent)
                }
            case .downloading(let release):
                progress("正在下载 \(release.version) 并校验 SHA-256…")
            case .verified(let url):
                status("checkmark.shield.fill", .green, "已校验 \(url.lastPathComponent)，保存在下载文件夹。")
                Text("先保存需要的回放，等导出完成后退出 FlashPill。打开磁盘映像，将新版拖入「应用程序」再启动。升级可能需要重新授权屏幕录制和麦克风。")
                    .fixedSize(horizontal: false, vertical: true)
                Text("SHA-256 仅核对文件完整性。此应用使用临时签名，未经 Apple 公证。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("完成") { center.close() }; Spacer()
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.borderedProminent)
                }
            case .failed(let message):
                status("exclamationmark.triangle.fill", .orange, message)
                retry { center.check() }
            case .downloadFailed(let release, let message):
                status("exclamationmark.triangle.fill", .orange, message)
                retry { center.download(release) }
            }
        }.padding(22).frame(maxWidth: .infinity, maxHeight: .infinity)
            .tint(Color(red: 0.89, green: 0.25, blue: 0.18))
    }

    private var title: String {
        switch center.phase {
        case .idle, .checking: "检查更新"
        case .current: "暂无可用更新"
        case .available(let release): "发现新版本 \(release.version)"
        case .reminder: "更新提醒"
        case .downloading: "正在获取安装包"
        case .verified: "安装包已就绪"
        case .failed: "暂时无法检查更新"
        case .downloadFailed: "未完成下载或校验"
        }
    }
    private func notes(_ release: ReleaseInfo) -> some View {
        let lines = ReleaseSummary.lines(release.notes)
        return VStack(alignment: .leading, spacing: 9) {
            Text("本次更新").font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(lines.indices, id: \.self) { i in
                        let line = lines[i]
                        Text(verbatim: line.text).font(line.heading ? .headline : .body)
                            .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.textSelection(.enabled)
            }.padding(12).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            Text("社区版仅支持 Apple Silicon。下载不中断回放，安装需手动完成。稍后提醒为 24 小时后。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private func progress(_ message: String) -> some View {
        VStack(spacing: 14) {
            Spacer(); ProgressView().controlSize(.regular); Text(message).foregroundStyle(.secondary); Spacer()
            HStack { Spacer(); Button("取消") { center.close() }.keyboardShortcut(.cancelAction) }
        }.frame(maxWidth: .infinity)
    }
    private func status(_ icon: String, _ color: Color, _ message: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title).foregroundStyle(color)
            Text(message).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
    private var done: some View {
        HStack { Spacer(); Button("完成") { center.close() }.keyboardShortcut(.defaultAction) }
    }
    private func retry(action: @escaping () -> Void) -> some View {
        HStack {
            Button("关闭") { center.close() }; Spacer()
            Button("重试", action: action).buttonStyle(.borderedProminent)
        }
    }
}
