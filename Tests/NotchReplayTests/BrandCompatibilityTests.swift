import XCTest
@testable import FlashPillCore

final class BrandCompatibilityTests: XCTestCase {
    @MainActor func testFreshInstallAndLegacyFolder() async throws {
        let fm = FileManager.default
        let movies = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: movies, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: movies) }
        let legacy = movies.appendingPathComponent("NotchReplay", isDirectory: true)
        XCTAssertEqual(SettingsStore.defaultFolder(in: movies).lastPathComponent, "FlashPill")
        try fm.createDirectory(at: legacy, withIntermediateDirectories: false)
        XCTAssertEqual(SettingsStore.defaultFolder(in: movies), legacy)
        XCTAssertFalse(fm.fileExists(atPath: movies.appendingPathComponent("FlashPill").path))
    }

    @MainActor func testExistingSettingsRemainUsable() async throws {
        let name = "FlashPill.migration.\(UUID())"
        let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        prefs.set("/Volumes/Test/Clips", forKey: "notchreplay.saveDirectoryPath")
        prefs.set(120.0, forKey: "notchreplay.bufferDurationSeconds")
        prefs.set(0.65, forKey: "notchreplay.idleOpacity")
        prefs.set(true, forKey: "notchreplay.recordSystemAudio")
        let settings = SettingsStore(defaults: prefs)
        XCTAssertEqual(settings.saveDirectoryPath, "/Volumes/Test/Clips")
        XCTAssertEqual(settings.bufferDurationSeconds, 120)
        XCTAssertEqual(settings.idleOpacity, 0.65)
        XCTAssertTrue(settings.recordSystemAudio)
        XCTAssertFalse(settings.recordMicrophone)
    }
}
