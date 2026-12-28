@testable import HyprVoxKit
import Foundation
import XCTest

final class SupportFolderMoveTests: XCTestCase {
    func testMovesTheOldFolderOnceAndLeavesALink() throws {
        let fm = FileManager.default
        let support = fm.temporaryDirectory.appendingPathComponent("hyprvox-move-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: support) }
        let old = support.appendingPathComponent("CallScribe/Models", isDirectory: true)
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("m".utf8).write(to: old.appendingPathComponent("a.gguf"))

        AppGroup.moveSupportFolderFromOldName(in: support)

        let moved = support.appendingPathComponent("HyprVox/Models/a.gguf")
        XCTAssertTrue(fm.fileExists(atPath: moved.path), "the files are in HyprVox")
        let link = try fm.destinationOfSymbolicLink(atPath: support.appendingPathComponent("CallScribe").path)
        XCTAssertTrue(link.hasSuffix("HyprVox"), "CallScribe is a link to HyprVox")
        XCTAssertTrue(fm.fileExists(atPath: support.appendingPathComponent("CallScribe/Models/a.gguf").path), "old paths still open")

        AppGroup.moveSupportFolderFromOldName(in: support) // second launch: nothing to do
        XCTAssertTrue(fm.fileExists(atPath: moved.path))
    }

    func testLeavesAnExistingHyprVoxFolderAlone() throws {
        let fm = FileManager.default
        let support = fm.temporaryDirectory.appendingPathComponent("hyprvox-move-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: support) }
        try fm.createDirectory(at: support.appendingPathComponent("CallScribe"), withIntermediateDirectories: true)
        try fm.createDirectory(at: support.appendingPathComponent("HyprVox"), withIntermediateDirectories: true)
        AppGroup.moveSupportFolderFromOldName(in: support)
        let type = try fm.attributesOfItem(atPath: support.appendingPathComponent("CallScribe").path)[.type] as? FileAttributeType
        XCTAssertEqual(type, .typeDirectory, "both exist: nothing moves")
    }
}
