#if compiler(>=6.0) && canImport(Testing)
import CryptoKit
import Foundation
import Testing

@testable import FlashPillCore

@Suite("GitHub 正式版与下载校验") struct ReleaseClientTests {
  private static let api = "https://api.github.com/repos/ygd-git/FlashPill/releases/latest"
  private static let base = "https://github.com/ygd-git/FlashPill/releases/download/v2.10.0/"
  private static let hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  private static let valid = "\(hash)  FlashPill-2.10.0.dmg\n"

  // The transport never opens a socket. Each accepted URL is independent of the metadata under test.
  private func fixture(
    tag: String = "v2.10.0", draft: Bool = false, prerelease: Bool = false,
    imageFields: [String: Any] = [:], manifestFields: [String: Any] = [:],
    duplicate: Bool = false, missing: Bool = false, manifest: String = Self.valid,
    image: String = "abc", allowDownload: Bool = false, cancelOnImage: Bool = false
  ) throws -> ReleaseClient {
    let sums = Data(manifest.utf8)
    let digest = SHA256.hash(data: sums).map { String(format: "%02x", $0) }.joined()
    var dmg: [String: Any] = [
      "name": "FlashPill-2.10.0.dmg", "state": "uploaded", "size": 3,
      "browser_download_url": Self.base + "FlashPill-2.10.0.dmg", "digest": "sha256:" + Self.hash,
    ]
    var checksums: [String: Any] = [
      "name": "FlashPill-2.10.0.dmg.sha256", "state": "uploaded", "size": sums.count,
      "browser_download_url": Self.base + "FlashPill-2.10.0.dmg.sha256", "digest": "sha256:" + digest,
    ]
    dmg.merge(imageFields) { _, new in new }
    checksums.merge(manifestFields) { _, new in new }
    var assets = [dmg]
    if !missing { assets.append(checksums) }
    if duplicate { assets.append(dmg) }
    let metadata = try JSONSerialization.data(withJSONObject: [
      "tag_name": tag, "draft": draft, "prerelease": prerelease, "body": "示例说明", "assets": assets,
    ])
    return ReleaseClient { url, limit in
      if url.absoluteString == Self.api { return metadata }
      guard allowDownload else {
        Issue.record("检查版本不应下载附件")
        throw ReleaseIssue.network
      }
      if url.absoluteString == Self.base + "FlashPill-2.10.0.dmg.sha256" {
        #expect(limit == sums.count)
        return sums
      }
      if url.absoluteString == Self.base + "FlashPill-2.10.0.dmg" {
        #expect(limit == 3)
        if cancelOnImage { withUnsafeCurrentTask { $0?.cancel() } }
        return Data(image.utf8)
      }
      Issue.record("请求了意外的 URL")
      throw ReleaseIssue.network
    }
  }

  @Test func semanticVersions() throws {
    let version = try #require(AppVersion("v2.10.0"))
    #expect(version.description == "2.10.0")
    #expect(version == AppVersion("2.10.0"))
    #expect(AppVersion("0.0.0") != nil)
    #expect(["10.0.0", "2.10.0", "2.9.11", "2.9.2"].compactMap(AppVersion.init).sorted()
      .map(\.description) == ["2.9.2", "2.9.11", "2.10.0", "10.0.0"])
    for text in ["", "v", "V2.4.0", "vv2.4.0", " 2.4.0", "2.4.0\n", "2.4", "2..4.0", "2.4.0.",
                 "2.4.0.1", "2.4.0-beta", "2.4.0+1", "02.4.0", "2.+4.0", "2.4.-1", "２.4.0",
                 "99999999999999999999999.1.0"] {
      #expect(AppVersion(text) == nil)
    }
  }

  @Test func metadataOnly() async throws {
    let release = try await fixture().latest()
    #expect(release.version.description == "2.10.0")
    #expect(release.notes == "示例说明")
    for client in try [fixture(draft: true), fixture(prerelease: true), fixture(tag: "2.10.0"),
                       fixture(tag: "v2.10.0-rc1"), fixture(tag: "v2.10.0/../other")] {
      await #expect(throws: ReleaseIssue.metadata) { try await client.latest() }
    }
  }

  @Test func rejectsUntrustedOrAmbiguousAssets() async throws {
    for client in try [
      fixture(imageFields: ["name": "FlashPill-2.9.0.dmg"]), fixture(missing: true), fixture(duplicate: true), fixture(imageFields: ["state": "open"]),
      fixture(imageFields: ["name": "FlashPill-2.10.0.dmg.exe"]), fixture(imageFields: ["size": 0]),
      fixture(imageFields: ["size": 33 * 1024 * 1024]), fixture(manifestFields: ["size": 65537]),
      fixture(imageFields: ["browser_download_url": Self.base + "FlashPill-2.10.0.dmg?other=1"]),
      fixture(manifestFields: ["browser_download_url": "https://example.org/FlashPill-2.10.0.dmg.sha256"]),
      fixture(tag: "v2.11.0"),
    ] {
      await #expect(throws: ReleaseIssue.asset) { try await client.latest() }
    }
    for digest in ["sha1:" + Self.hash, "sha256:abcd", "sha256:" + String(repeating: "z", count: 64)] {
      let client = try fixture(imageFields: ["digest": digest])
      await #expect(throws: ReleaseIssue.checksum) { try await client.latest() }
    }
  }

  @Test func onlyGitHubReleaseCDN() throws {
    let asset = try #require(URL(string: Self.base + "FlashPill-2.10.0.dmg"))
    let cdn = try #require(URL(string: "https://release-assets.githubusercontent.com/path?sig=abc"))
    #expect(ReleaseRedirects.permits(from: asset, to: cdn))
    #expect(!ReleaseRedirects.permits(from: URL(string: Self.api)!, to: cdn))
    #expect(!ReleaseRedirects.permits(from: cdn, to: cdn))
    for target in ["http://release-assets.githubusercontent.com/path", "https://github.com/path",
                   "https://release-assets.githubusercontent.com.example.org/path",
                   "https://user@objects.githubusercontent.com/path", "https://objects.githubusercontent.com:8080/"] {
      #expect(!ReleaseRedirects.permits(from: asset, to: URL(string: target)!))
    }
  }

  private func makeDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
  }

  @Test func verifiesAndPreservesExistingFiles() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let original = directory.appendingPathComponent("FlashPill-2.10.0.dmg")
    try Data("existing".utf8).write(to: original)
    for client in try [
      fixture(allowDownload: true),
      fixture(imageFields: ["digest": NSNull()], manifestFields: ["digest": NSNull()],
              manifest: "\(Self.hash.uppercased()) *FlashPill-2.10.0.dmg\r\n", allowDownload: true),
    ] {
      let release = try await client.latest()
      let saved = try await client.download(release, to: directory)
      #expect(saved.pathExtension == "dmg")
      #expect(try Data(contentsOf: saved) == Data("abc".utf8))
      #expect(try saved.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties != nil)
      #expect(try Data(contentsOf: original) == Data("existing".utf8))
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 3)
  }

  @Test func rejectsInvalidChecksumsAndTruncation() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let bad = String(repeating: "0", count: 64)
    let h = Self.hash
    var clients = try [
      fixture(imageFields: ["digest": "sha256:" + bad], allowDownload: true),
      fixture(manifestFields: ["digest": "sha256:" + bad], allowDownload: true),
      fixture(image: "xyz", allowDownload: true),
      fixture(imageFields: ["digest": NSNull()], image: "xyz", allowDownload: true),
    ]
    for line in ["\(h)  FlashPill-2.9.0.dmg", Self.valid + "\(h)  FlashPill.app.zip", "\(h)  FlashPill.app.zip", "\(h)  FlashPill-2.10.0.dmg.bak", "\(h)  ../FlashPill-2.10.0.dmg",
                 "\(h) FlashPill-2.10.0.dmg", "abcd  FlashPill-2.10.0.dmg", "\(bad)  FlashPill-2.10.0.dmg",
                 Self.valid + "\(h)  FlashPill-2.10.0.dmg", Self.valid + "\(bad)  FlashPill-2.10.0.dmg"] {
      clients.append(try fixture(manifest: line, allowDownload: true))
    }
    for client in clients {
      let release = try await client.latest()
      await #expect(throws: ReleaseIssue.checksum) { try await client.download(release, to: directory) }
    }
    let truncated = try fixture(image: "ab", allowDownload: true)
    let release = try await truncated.latest()
    await #expect(throws: ReleaseIssue.size) { try await truncated.download(release, to: directory) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
  }

  @Test func cancellationDoesNotPublish() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let client = try fixture(allowDownload: true, cancelOnImage: true)
    let release = try await client.latest()
    let task = Task { try await client.download(release, to: directory) }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
  }
}
#endif
