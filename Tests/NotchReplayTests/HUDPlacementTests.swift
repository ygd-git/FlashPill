import XCTest
@testable import FlashPillCore

final class HUDPlacementTests: XCTestCase {
    private let area = CGRect(x: -1920, y: 60, width: 1920, height: 984)

    func testCornerExpansionKeepsPillStationaryAndCardVisible() {
        for x in [area.minX, area.midX, area.maxX] {
            for y in [area.minY, area.midY, area.maxY] {
                let location = HUDPlacement(screenID: "left", center: CGPoint(x: x, y: y), in: area)
                let pill = location.pill(in: area)
                let open = HUDLayout(pill: pill, bounds: area, expanded: true)
                XCTAssertTrue(area.contains(open.window))
                XCTAssertEqual(open.opensUp, y == area.minY)
                XCTAssertEqual(open.grip.offsetBy(dx: open.window.minX, dy: open.window.minY), pill)
                XCTAssertEqual(HUDLayout(pill: pill, bounds: area, expanded: false).window, pill)
            }
        }
    }

    func testPersistenceAndScreenResize() throws {
        let drop = HUDPlacement(screenID: "display-A", center: CGPoint(x: area.maxX, y: area.minY), in: area)
        let saved = try JSONEncoder().encode(drop)
        let restored = try JSONDecoder().decode(HUDPlacement.self, from: saved)
        XCTAssertEqual(restored.screenID, "display-A")
        let newScreen = CGRect(x: 200, y: -1000, width: 1280, height: 920)
        let pill = restored.pill(in: newScreen)
        XCTAssertEqual(pill.maxX, newScreen.maxX)
        XCTAssertEqual(pill.minY, newScreen.minY)
        XCTAssertEqual(restored.pill(in: area), drop.pill(in: area))
    }

    func testDefaultNotchIsStillCentered() {
        let notch = CGRect(x: -1060, y: 1012, width: 200, height: 32)
        let layout = HUDLayout(pill: notch, bounds: area, expanded: true)
        XCTAssertFalse(layout.opensUp)
        XCTAssertEqual(layout.window.midX, notch.midX)
        XCTAssertEqual(layout.window.maxY, notch.maxY)
        XCTAssertEqual(layout.grip.midX, layout.window.width / 2)
    }
}

extension HUDPlacementTests {
    func testDockUsesActualNotchAndRawDropPoint() {
        let dock = HUDDock(screen: area, notchWidth: 160, notchHeight: 34)
        XCTAssertEqual(dock.pill, CGRect(x: -1066, y: 1010, width: 212, height: 34))
        XCTAssertTrue(dock.accepts(CGPoint(x: -1068, y: 995))) // near left wing
        XCTAssertTrue(dock.accepts(CGPoint(x: -960, y: 1044))) // exact top edge
        XCTAssertFalse(dock.accepts(CGPoint(x: -960, y: 1045))) // display above
        XCTAssertFalse(dock.accepts(CGPoint(x: -960, y: 940)))
        XCTAssertFalse(dock.accepts(CGPoint(x: -700, y: 1034)))
        let external = HUDDock(screen: area, notchWidth: 0, notchHeight: 0)
        XCTAssertEqual(external.pill.size, HUDPlacement.floatingSize)
        XCTAssertEqual(external.pill.midX, area.midX)
        XCTAssertTrue(external.accepts(CGPoint(x: -960, y: 1004)))
        XCTAssertFalse(external.accepts(CGPoint(x: -802, y: 1024)))
    }

    func testDockPersistsScreenAndReadsLegacyFloatingLocation() throws {
        let legacy = Data(#"{"screenID":"left","x":0.5,"y":1}"#.utf8)
        let old = try JSONDecoder().decode(HUDPlacement.self, from: legacy)
        XCTAssertFalse(old.isDocked)
        XCTAssertEqual(old.pill(in: area).maxY, area.maxY)
        let saved = try JSONEncoder().encode(HUDPlacement(dockedTo: "right"))
        let restored = try JSONDecoder().decode(HUDPlacement.self, from: saved)
        XCTAssertTrue(restored.isDocked)
        XCTAssertEqual(restored.screenID, "right")
        let detached = HUDPlacement(screenID: "right", center: .zero, in: area)
        XCTAssertFalse(detached.isDocked)
    }

    func testIdleOnlyFadesAnUnattendedPill() {
        XCTAssertEqual(HUDIdle.delay, 3)
        XCTAssertEqual(HUDIdle.opacity(0.35, idle: true), 0.35)
        XCTAssertEqual(HUDIdle.opacity(0.1, idle: false), 1)
        XCTAssertEqual(HUDIdle.opacity(-1, idle: true), 0.1)
        XCTAssertEqual(HUDIdle.opacity(2, idle: true), 1)
        XCTAssertEqual(HUDIdle.opacity(0.1, idle: true, microphoneIndicator: true), 1)
        for mask in 0..<16 {
            XCTAssertEqual(HUDIdle.canFade(inside: mask & 1 != 0, pressed: mask & 2 != 0,
                expanded: mask & 4 != 0, toast: mask & 8 != 0), mask == 0)
        }
    }

    @MainActor func testIdleOpacityPreference() async throws {
        let name = "FlashPill.hud.tests.\(UUID())"
        let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        let original = SettingsStore(defaults: prefs)
        XCTAssertEqual(original.idleOpacity, 0.35)
        original.idleOpacity = 0.7
        XCTAssertEqual(SettingsStore(defaults: prefs).idleOpacity, 0.7)
        original.idleOpacity = 1
        XCTAssertEqual(SettingsStore(defaults: prefs).idleOpacity, 1)
    }
}
