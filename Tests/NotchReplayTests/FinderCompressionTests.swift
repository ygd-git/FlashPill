import Foundation
import XCTest
@testable import FlashPillCore

final class FinderCompressionTests: XCTestCase {
    func testFinderMovieSelection() throws {
        for ext in ["MP4", "mov", "M4V"] {
            let movie = URL(fileURLWithPath: "/tmp/相机素材/现场 01 #1.\(ext)")
            XCTAssertEqual(MovieSelection.single([movie]), movie)
            XCTAssertNil(MovieSelection.single([movie, movie]))
            XCTAssertNil(MovieSelection.single([movie, URL(fileURLWithPath: "/tmp/notes.txt")]))
        }
        XCTAssertNil(MovieSelection.single([]))
        XCTAssertNil(MovieSelection.single([URL(fileURLWithPath: "/tmp/photo.jpg")]))
        XCTAssertNil(MovieSelection.single([try XCTUnwrap(URL(string: "https://example.org/test.mov"))]))
        XCTAssertNil(MovieSelection.single([try XCTUnwrap(URL(string: "file://remote/clip.mp4"))]))
    }

    func testFinderServiceDeclarationsMatchDocumentTypes() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let plist = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any])
        let docs = try XCTUnwrap(info["CFBundleDocumentTypes"] as? [[String: Any]])
        let types = try XCTUnwrap(docs.first?["LSItemContentTypes"] as? [String])
        let services = try XCTUnwrap(info["NSServices"] as? [[String: Any]])
        XCTAssertEqual(services.count, 2)
        XCTAssertEqual(Set(services.compactMap { $0["NSMessage"] as? String }), ["configureCompression", "quickCompress"])
        for service in services {
            XCTAssertEqual(service["NSPortName"] as? String, info["CFBundleName"] as? String)
            XCTAssertEqual(service["NSSendFileTypes"] as? [String], types)
            XCTAssertEqual((service["NSRequiredContext"] as? [String:String])?["NSApplicationIdentifier"], "com.apple.finder")
            XCTAssertNil(service["NSReturnTypes"])
        }
    }
}
