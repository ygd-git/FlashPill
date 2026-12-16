import CoreServices
import CryptoKit
import Darwin
import Foundation

public struct AppVersion: Comparable, Sendable, CustomStringConvertible {
  private let major: Int
  private let minor: Int
  private let patch: Int

  public init?(_ text: String) {
    let parts = text.dropFirst(text.hasPrefix("v") ? 1 : 0)
      .split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3,
      parts.allSatisfy({
        !$0.isEmpty && ($0.count == 1 || $0.first != "0") && $0.utf8.allSatisfy { (48...57).contains($0) }
      }),
      let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2])
    else { return nil }
    self.major = major
    self.minor = minor
    self.patch = patch
  }

  public var description: String { "\(major).\(minor).\(patch)" }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
  }
}

public struct ReleaseInfo: Sendable {
  public let version: AppVersion
  public let notes: String
  fileprivate let image: ReleaseAsset
  fileprivate let manifest: ReleaseAsset
}

enum ReleaseIssue: LocalizedError, Equatable {
  case metadata, asset, checksum, size, redirect, limited, timeout, unavailable, network, save

  var errorDescription: String? {
    switch self {
    case .metadata: "无法识别 GitHub 正式版信息，请稍后重试。"
    case .asset: "此版本缺少有效的安装包或校验文件，请前往 GitHub 查看发布信息。"
    case .checksum: "更新文件的 SHA-256 校验失败，已停止下载。请勿安装。"
    case .size: "更新文件过大或大小与发布信息不符，已停止下载。"
    case .redirect: "更新请求被重定向至非预期地址，已停止。"
    case .limited: "GitHub 暂时限制了访问，请稍后再试。"
    case .timeout: "连接 GitHub 超时，请稍后重试。"
    case .unavailable: "GitHub 上暂无可用的正式版或下载文件。"
    case .network: "无法从 GitHub 获取更新，请检查网络后重试。"
    case .save: "无法安全保存安装包，请检查目标文件夹权限和可用空间。"
    }
  }
}

private struct GitHubRelease: Decodable {
  let tag_name: String
  let draft: Bool
  let prerelease: Bool
  let body: String?
  let assets: [Asset]

  struct Asset: Decodable {
    let name: String
    let state: String
    let browser_download_url: String
    let size: Int
    let digest: String?
  }

  func asset(_ name: String, limit: Int) throws -> ReleaseAsset {
    let matches = assets.filter { $0.name == name }
    let address = "https://github.com/ygd-git/FlashPill/releases/download/\(tag_name)/\(name)"
    guard matches.count == 1, let item = matches.first, item.state == "uploaded",
      item.browser_download_url == address, let url = URL(string: address),
      (1...limit).contains(item.size)
    else { throw ReleaseIssue.asset }
    var hash: String?
    if let digest = item.digest {
      guard digest.hasPrefix("sha256:") else { throw ReleaseIssue.checksum }
      hash = try ReleaseAsset.normalizedHash(digest.dropFirst(7))
    }
    return ReleaseAsset(url: url, size: item.size, hash: hash)
  }
}

private struct ReleaseAsset: Sendable {
  let url: URL
  let size: Int
  let hash: String?

  static func normalizedHash(_ text: Substring) throws -> String {
    guard text.utf8.count == 64, text.utf8.allSatisfy({
      (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
    }) else { throw ReleaseIssue.checksum }
    return text.lowercased()
  }

  func verify(_ data: Data, expected: String? = nil) throws {
    try Task.checkCancellation()
    guard data.count == size else { throw ReleaseIssue.size }
    let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    try Task.checkCancellation()
    guard hash == nil || hash == actual, expected == nil || expected == actual else {
      throw ReleaseIssue.checksum
    }
  }
}

public struct ReleaseClient: Sendable {
  private static let latestURL = URL(string: "https://api.github.com/repos/ygd-git/FlashPill/releases/latest")!
  private let fetch: @Sendable (URL, Int) async throws -> Data

  public init() { fetch = { try await Self.request($0, limit: $1) } }

  // Offline test seam; public callers cannot substitute repository or asset addresses.
  init(fetch: @escaping @Sendable (URL, Int) async throws -> Data) { self.fetch = fetch }

  public func latest() async throws -> ReleaseInfo {
    try Task.checkCancellation()
    let data = try await fetch(Self.latestURL, 1024 * 1024)
    try Task.checkCancellation()
    guard let release = try? JSONDecoder().decode(GitHubRelease.self, from: data),
      !release.draft, !release.prerelease, let version = AppVersion(release.tag_name),
      release.tag_name == "v\(version)"
    else { throw ReleaseIssue.metadata }
    let imageName = "FlashPill-\(version).dmg"
    return try ReleaseInfo(
      version: version, notes: release.body ?? "",
      image: release.asset(imageName, limit: 32 * 1024 * 1024),
      manifest: release.asset(imageName + ".sha256", limit: 64 * 1024))
  }

  public func download(_ release: ReleaseInfo, to directory: URL) async throws -> URL {
    try Task.checkCancellation()
    guard directory.isFileURL, directory.host?.isEmpty != false || directory.host == "localhost"
    else { throw ReleaseIssue.save }
    let manifest = try await fetch(release.manifest.url, release.manifest.size)
    try release.manifest.verify(manifest)
    let expected = try Self.imageHash(in: manifest, imageName: release.image.url.lastPathComponent)
    if let digest = release.image.hash, digest != expected { throw ReleaseIssue.checksum }
    try Task.checkCancellation()
    let image = try await fetch(release.image.url, release.image.size)
    try release.image.verify(image, expected: expected)
    try Task.checkCancellation()
    do {
      return try Self.save(image, source: release.image.url, to: directory)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw ReleaseIssue.save
    }
  }

  // CI writes exactly one shasum record for this version's disk image.
  private static func imageHash(in data: Data, imageName: String) throws -> String {
    guard var line = String(data: data, encoding: .utf8) else { throw ReleaseIssue.checksum }
    if line.last?.isNewline == true { line.removeLast() }
    let suffix = line.dropFirst(64)
    guard suffix == "  " + imageName || suffix == " *" + imageName else { throw ReleaseIssue.checksum }
    return try ReleaseAsset.normalizedHash(line.prefix(64))
  }

  private static func save(_ data: Data, source: URL, to directory: URL) throws -> URL {
    // Stage on the destination volume. Never expose a partial or unquarantined .dmg.
    var staging = directory.appendingPathComponent(".FlashPill-\(UUID().uuidString).part")
    try data.write(to: staging, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: staging) }
    var values = URLResourceValues()
    values.quarantineProperties = [
      kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload,
      kLSQuarantineDataURLKey as String: source,
    ]
    try staging.setResourceValues(values)
    let imageName = source.lastPathComponent
    let stem = source.deletingPathExtension().lastPathComponent
    for index in 1...1000 {
      try Task.checkCancellation()
      let name = index == 1 ? imageName : "\(stem) (\(index)).dmg"
      let destination = directory.appendingPathComponent(name)
      if renamex_np(staging.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return destination }
      guard errno == EEXIST else { throw ReleaseIssue.save }
    }
    throw ReleaseIssue.save
  }

  private static func request(_ url: URL, limit: Int) async throws -> Data {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.timeoutIntervalForRequest = 20
    config.timeoutIntervalForResource = url == latestURL ? 30 : 180
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: url)
    request.setValue("FlashPill", forHTTPHeaderField: "User-Agent")
    if url == latestURL {
      request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    }
    do {
      let (bytes, response) = try await session.bytes(for: request, delegate: ReleaseRedirects())
      guard let http = response as? HTTPURLResponse else { throw ReleaseIssue.network }
      switch http.statusCode {
      case 200: break
      case 403, 429: throw ReleaseIssue.limited
      case 404: throw ReleaseIssue.unavailable
      case 300..<400: throw ReleaseIssue.redirect
      case 408, 504: throw ReleaseIssue.timeout
      default: throw ReleaseIssue.network
      }
      guard response.expectedContentLength <= Int64(limit) else { throw ReleaseIssue.size }
      // Enforce a hard limit even on chunked or transparently decompressed responses.
      var data = Data()
      for try await byte in bytes {
        guard data.count < limit else { throw ReleaseIssue.size }
        if data.count.isMultiple(of: 16384) { try Task.checkCancellation() }
        data.append(byte)
      }
      try Task.checkCancellation()
      return data
    } catch let error as ReleaseIssue {
      throw error
    } catch {
      if Task.isCancelled || error is CancellationError { throw CancellationError() }
      if (error as? URLError)?.code == .timedOut { throw ReleaseIssue.timeout }
      throw ReleaseIssue.network
    }
  }
}

// Only a pinned github.com asset may make one hop to GitHub's release CDN. No API redirects,
// forwarded headers, cookies, custom trust handling or disclosure of signed CDN URLs in errors.
final class ReleaseRedirects: NSObject, URLSessionTaskDelegate {
  static func permits(from source: URL, to target: URL) -> Bool {
    source.scheme == "https" && source.host == "github.com"
      && source.path.hasPrefix("/ygd-git/FlashPill/releases/download/")
      && target.scheme == "https" && target.port == nil && target.user == nil
      && target.password == nil && target.fragment == nil
      && ["release-assets.githubusercontent.com", "objects.githubusercontent.com",
          "github-releases.githubusercontent.com"].contains(target.host ?? "")
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? {
    guard let from = response.url, from == task.originalRequest?.url, let to = request.url,
      Self.permits(from: from, to: to)
    else { return nil }
    return URLRequest(url: to)
  }
}
