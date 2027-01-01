import XCTest
@testable import PHOTO

final class PHOTOTests: XCTestCase {
    func testRustABIVersionIsAvailable() {
        XCTAssertEqual(RustBridge.abiVersion, 1)
    }

    func testRustBatchChecksumEmptyInput() {
        XCTAssertEqual(RustBridge.batchChecksum([]), 0xcbf2_9ce4_8422_2325)
    }

    func testRustBatchChecksumKnownVector() {
        XCTAssertEqual(
            RustBridge.batchChecksum([Data("foobar".utf8)]),
            0x8594_4171_f739_67e8
        )
    }

    func testRustBatchChecksumConcatenatesChunks() {
        XCTAssertEqual(
            RustBridge.batchChecksum([Data("ab".utf8), Data("c".utf8)]),
            RustBridge.batchChecksum([Data("abc".utf8)])
        )
    }

    func testModuleSkeletonPreservesApprovedMap() {
        XCTAssertEqual(
            ModuleStatus.all.map(\.id),
            [
                "app-shell",
                "contact-sheet",
                "catalog",
                "ingest",
                "browse-pipeline",
                "refine-pipeline",
                "metadata-service",
                "relink-service",
                "export-service",
                "camera-support",
                "rust-bridge",
            ]
        )
    }
}
