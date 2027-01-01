import XCTest
@testable import PHOTO
import ImageIO
import UniformTypeIdentifiers

final class PHOTOTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PHOTO-Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    // MARK: - Rust bridge / module skeleton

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
                "app-shell", "contact-sheet", "catalog", "ingest", "browse-pipeline",
                "refine-pipeline", "metadata-service", "relink-service", "export-service",
                "camera-support", "rust-bridge",
            ]
        )
    }

    // MARK: - Catalog

    func testCatalogCreatesSchemaAndPreservesUserFieldsOnRescan() async throws {
        let store = try CatalogStore(url: tempRoot.appendingPathComponent("catalog.sqlite3"))
        let integrity = try await store.integrityCheck()
        XCTAssertEqual(integrity, "ok")

        let root = tempRoot.appendingPathComponent("SSD", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let volumeID = try await store.registerVolume(VolumeCandidate(volumeUUID: "UUID-1", name: "SSD", rootPath: root.path))
        let folderID = try await store.folderID(volumeID: volumeID, relativePath: "2026")

        var asset = AssetRecord(
            volumeID: volumeID,
            folderID: folderID,
            relativePath: "2026/IMG_0001.jpg",
            filename: "IMG_0001.jpg",
            fileExtension: "jpg",
            kind: .jpeg,
            fileSize: 123,
            mtimeNS: 456
        )
        asset = try await store.upsertAsset(asset)
        try await store.updateAssetUserFields(id: asset.id, rating: 5, flag: .pick, colourLabel: .blue, externalLabelRaw: nil)

        asset.fileSize = 124
        let rescanned = try await store.upsertAsset(asset)
        XCTAssertEqual(rescanned.id, asset.id)
        XCTAssertEqual(rescanned.rating, 5)
        XCTAssertEqual(rescanned.colourLabel, .blue)
        let assetCount = try await store.assets().count
        XCTAssertEqual(assetCount, 1)
    }

    // MARK: - Ingest + Browse

    func testIngestScansImagesOnlyAndIndexesMetadata() async throws {
        let root = tempRoot.appendingPathComponent("volume", isDirectory: true)
        let folder = root.appendingPathComponent("2026/Italy", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try writeJPEG(url: folder.appendingPathComponent("DSC0001.RAF"), width: 64, height: 48)
        try writeJPEG(url: folder.appendingPathComponent("DSC0002.jpg"), width: 64, height: 48, make: "FUJIFILM", model: "X-H2S", date: "2026:01:02 03:04:05")
        try Data("not an image".utf8).write(to: folder.appendingPathComponent("notes.txt"))

        let probeURL = folder.appendingPathComponent("DSC0002.jpg")
        let probeData = try Data(contentsOf: probeURL)
        let probeHex = probeData.prefix(48).map { String(format: "%02X", $0) }.joined(separator: " ")
        let probeHasMake = probeData.range(of: Data("FUJIFILM".utf8)) != nil
        var probeProps: NSDictionary?
        if let probeSource = CGImageSourceCreateWithURL(probeURL as CFURL, nil),
           let copiedProps = CGImageSourceCopyPropertiesAtIndex(probeSource, 0, nil) {
            probeProps = copiedProps as NSDictionary
        }
        XCTAssertTrue(probeHasMake && probeProps?["TIFF"] != nil, "PROBE hasMake=\(probeHasMake) hex=\(probeHex) props=\(String(describing: probeProps))")

        let store = try CatalogStore(url: tempRoot.appendingPathComponent("catalog.sqlite3"))
        try await store.addCameraBody(CameraBodyRecord(make: "FUJIFILM", model: "X-H2S", nickname: "Body 1"))
        let summary = try await IngestService.scan(folderURL: folder, volumeRootOverride: root, store: store)

        XCTAssertEqual(summary.filesSeen, 2)
        XCTAssertEqual(summary.filesIndexed, 2)
        let assets = try await store.assets()
        XCTAssertEqual(assets.count, 2)
        let fuji = try XCTUnwrap(assets.first { $0.cameraModel == "X-H2S" })
        XCTAssertNotNil(fuji.cameraBodyID)
        XCTAssertEqual(fuji.captureTime?.contains("2026-01-02"), true)
    }

    func testCopyIngestVerifiesDestinationSHA() async throws {
        let sourceFolder = tempRoot.appendingPathComponent("card/DCIM", isDirectory: true)
        let destinationRoot = tempRoot.appendingPathComponent("SSD", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: true)
        let source = sourceFolder.appendingPathComponent("IMG_1.jpg")
        try writeJPEG(url: source, width: 48, height: 32)

        let store = try CatalogStore(url: tempRoot.appendingPathComponent("catalog.sqlite3"))
        let summary = try await IngestService.scan(folderURL: sourceFolder, copyDestinationRoot: destinationRoot, store: store)
        XCTAssertEqual(summary.filesCopied, 1)
        XCTAssertEqual(summary.filesVerified, 1)
        let destination = destinationRoot.appendingPathComponent("IMG_1.jpg")
        XCTAssertEqual(try FileFingerprint.sha256Hex(url: source), try FileFingerprint.sha256Hex(url: destination))
    }

    func testBrowseThumbnailNeverFullDecodes() throws {
        DecodeCounter.shared.reset()
        let folder = tempRoot.appendingPathComponent("thumbs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<40 {
            let url = folder.appendingPathComponent("IMG_\(index).jpg")
            try writeJPEG(url: url, width: 96, height: 64)
            let thumbnail = try XCTUnwrap(BrowsePipeline.thumbnail(url: url, maxPixelSize: 32))
            XCTAssertLessThanOrEqual(max(thumbnail.width, thumbnail.height), 32)
        }
        XCTAssertEqual(DecodeCounter.shared.value, 0)
    }

    // MARK: - Metadata

    func testSidecarPreservesUnknownNamespaceAndFields() throws {
        let file = tempRoot.appendingPathComponent("DSC0001.RAF")
        try Data("fake-raf".utf8).write(to: file)
        let sidecar = MetadataService.sidecarURL(for: file)
        let initial = """
        <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:acme="http://example.com/acme/">
            <rdf:Description rdf:about="" acme:Custom="keep-me">
              <acme:Note>do-not-touch</acme:Note>
            </rdf:Description>
          </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
        try Data(initial.utf8).write(to: sidecar)

        let metadata = PhotoMetadata(
            caption: " edited caption ",
            keywords: ["Tunis", "portrait"],
            hierarchicalKeywords: ["Tunis|Médina"],
            rating: 4,
            flag: .pick,
            colourLabel: .green
        )
        _ = try MetadataService.writeSidecar(metadata: metadata, for: file, backupDirectory: tempRoot.appendingPathComponent("backups"))
        let written = try String(contentsOf: sidecar, encoding: .utf8)
        XCTAssertTrue(written.contains("keep-me"))
        XCTAssertTrue(written.contains("do-not-touch"))
        XCTAssertTrue(written.contains("edited caption"))

        let parsed = MetadataService.loadMetadata(for: file)
        XCTAssertEqual(parsed.caption, "edited caption")
        XCTAssertEqual(parsed.rating, 4)
        XCTAssertEqual(parsed.colourLabel, .green)
        XCTAssertTrue(parsed.keywords.contains("Tunis"))
        XCTAssertTrue(parsed.hierarchicalKeywords.contains("Tunis|Médina"))
    }

    func testUnknownColourLabelAndRejectRatingRoundTrip() throws {
        let file = tempRoot.appendingPathComponent("DSC0002.RAF")
        try Data("fake-raf".utf8).write(to: file)
        let metadata = PhotoMetadata(rating: 0, flag: .reject, externalLabelRaw: "Lavender")
        _ = try MetadataService.writeSidecar(metadata: metadata, for: file, backupDirectory: tempRoot.appendingPathComponent("backups"))
        let parsed = MetadataService.loadMetadata(for: file)
        XCTAssertEqual(parsed.flag, .reject)
        XCTAssertNil(parsed.colourLabel)
        XCTAssertEqual(parsed.externalLabelRaw, "Lavender")
    }

    func testJPEGEmbeddedXMPRewritePreservesScanAndUnknownPacket() throws {
        let file = tempRoot.appendingPathComponent("IMG_0001.jpg")
        try writeJPEG(url: file, width: 80, height: 56)
        let original = try Data(contentsOf: file)

        let unknownPacket = Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:acme="http://example.com/acme/">
            <rdf:Description rdf:about="" acme:Custom="embedded-keep"/>
          </rdf:RDF>
        </x:xmpmeta>
        """.utf8)
        let withUnknown = try MetadataService.replacingXMP(inJPEGData: original, packet: unknownPacket)
        try withUnknown.write(to: file)

        _ = try MetadataService.embed(
            metadata: PhotoMetadata(caption: "Only caption changed", rating: 3),
            intoJPEGAt: file,
            backupDirectory: tempRoot.appendingPathComponent("backups")
        )

        let result = try Data(contentsOf: file)
        let resultText = String(decoding: result, as: UTF8.self)
        XCTAssertTrue(resultText.contains("embedded-keep"))
        XCTAssertTrue(resultText.contains("Only caption changed"))
        XCTAssertEqual(scanBytes(of: result), scanBytes(of: original))
        XCTAssertNotNil(BrowsePipeline.cgImage(url: file))
    }

    // MARK: - Relinking

    func testRelinkScoringThresholds() {
        var evidence = RelinkEvidence()
        evidence.filenameMatch = true
        #if false
        #endif
        XCTAssertEqual(RelinkScorer.score(evidence: evidence).score, 5)
        XCTAssertEqual(RelinkScorer.decision(topScore: 5, secondScore: nil), .insufficient)

        evidence.sizeMatch = true
        evidence.mtimeMatch = true
        evidence.filenameAndSizeInRenamedFolder = true
        XCTAssertEqual(RelinkScorer.score(evidence: evidence).score, 40)

        evidence.fastFingerprintMatch = true
        evidence.volumeNameMatch = true
        XCTAssertEqual(RelinkScorer.score(evidence: evidence).score, 70)
        XCTAssertEqual(RelinkScorer.decision(topScore: 70, secondScore: 40), .needsConfirmation)
        XCTAssertEqual(RelinkScorer.decision(topScore: 96, secondScore: 90), .ambiguous)
        XCTAssertEqual(RelinkScorer.decision(topScore: 96, secondScore: 70), .autoLinkable)
    }

    func testRelinkAfterFolderMove() async throws {
        let oldRoot = tempRoot.appendingPathComponent("old-volume", isDirectory: true)
        let newRoot = tempRoot.appendingPathComponent("new-volume", isDirectory: true)
        let oldFolder = oldRoot.appendingPathComponent("assignment-a", isDirectory: true)
        let newFolder = newRoot.appendingPathComponent("assignment-b", isDirectory: true)
        try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: newFolder, withIntermediateDirectories: true)
        let original = oldFolder.appendingPathComponent("DSC0001.RAF")
        try writeJPEG(url: original, width: 48, height: 32)

        let store = try CatalogStore(url: tempRoot.appendingPathComponent("catalog.sqlite3"))
        _ = try await IngestService.scan(folderURL: oldFolder, volumeRootOverride: oldRoot, store: store)
        let indexed = try await store.assets()
        let asset = try XCTUnwrap(indexed.first)
        let moved = newFolder.appendingPathComponent("DSC0001.RAF")
        try FileManager.default.moveItem(at: original, to: moved)

        let volumes = try await store.volumes()
        let candidates = try await RelinkService.generateCandidates(
            assets: [asset],
            volumesByID: Dictionary(uniqueKeysWithValues: volumes.map { ($0.id, $0) }),
            replacementFolder: newRoot,
            volumeRoot: newRoot,
            store: store
        )
        let top = try XCTUnwrap(candidates.max(by: { $0.score < $1.score }))
        XCTAssertGreaterThanOrEqual(top.score, 60)
        let updated = try await RelinkService.apply(candidate: top, to: asset, store: store)
        XCTAssertEqual(updated.relativePath, "assignment-b/DSC0001.RAF")
    }

    // MARK: - Refine / Export

    func testRefineRenderDoesNotModifyOriginal() throws {
        let file = tempRoot.appendingPathComponent("refine.jpg")
        try writeJPEG(url: file, width: 96, height: 64)
        let before = try FileFingerprint.sha256Hex(url: file)
        var adjustments = Adjustments()
        adjustments.brightness = 0.15
        adjustments.saturation = 0.4
        adjustments.contrast = 1.1
        let rendered = RefineService.render(url: file, adjustments: adjustments, maxDimension: 64)
        XCTAssertNotNil(rendered)
        XCTAssertEqual(try FileFingerprint.sha256Hex(url: file), before)
        XCTAssertGreaterThan(DecodeCounter.shared.value, 0)
    }

    func testJPEGSizeSearchRespectsCapAndFloor() {
        let compliant = ExportService.findJPEG(
            maxBytes: 600,
            qualityFloor: 0.50,
            startQuality: 0.90,
            encode: { quality, _ in Data(count: Int(1000 * quality)) }
        )
        XCTAssertNotNil(compliant)
        XCTAssertEqual(compliant?.compliant, true)
        XCTAssertLessThanOrEqual(compliant?.data.count ?? Int.max, 600)
        XCTAssertGreaterThanOrEqual(compliant?.quality ?? 0, 0.50)

        let failing = ExportService.findJPEG(
            maxBytes: 100,
            qualityFloor: 0.80,
            startQuality: 0.90,
            encode: { quality, _ in Data(count: Int(1000 * quality)) }
        )
        XCTAssertEqual(failing?.compliant, false)
        XCTAssertGreaterThan(failing?.data.count ?? 0, 100)
    }

    func testExportWritesVerifiedCappedJPEGWithMetadata() throws {
        let source = tempRoot.appendingPathComponent("source.jpg")
        try writeJPEG(url: source, width: 160, height: 120)
        let destination = tempRoot.appendingPathComponent("delivery", isDirectory: true)
        let asset = AssetRecord(
            volumeID: "volume",
            folderID: "folder",
            relativePath: "source.jpg",
            filename: "source.jpg",
            fileExtension: "jpg",
            kind: .jpeg,
            fileSize: 1000,
            mtimeNS: 1
        )
        let item = ExportJobItem(
            asset: asset,
            sourceURL: source,
            available: true,
            metadata: PhotoMetadata(caption: "Delivered caption", rating: 5, colourLabel: .red),
            adjustments: Adjustments(),
            existingXMPPacket: nil
        )
        let preset = ExportPreset(id: "test", name: "Test", maxBytes: 250_000, maxDimension: 128)
        let report = ExportService.export(items: [item], destination: destination, preset: preset)
        XCTAssertEqual(report.exportedCount, 1)
        let result = try XCTUnwrap(report.results.first)
        XCTAssertLessThanOrEqual(result.byteSize ?? Int64.max, 250_000)
        let output = try XCTUnwrap(result.outputPath).withCString { URL(fileURLWithPath: String(cString: $0)) }
        let metadata = try MetadataService.readEmbeddedMetadata(jpegURL: output)
        XCTAssertEqual(metadata.caption, "Delivered caption")
        XCTAssertEqual(metadata.rating, 5)
        XCTAssertEqual(metadata.colourLabel, .red)
    }

    func testOversizeExportAtFloorIsReportedNotClaimedCompliant() throws {
        let source = tempRoot.appendingPathComponent("source2.jpg")
        try writeJPEG(url: source, width: 160, height: 120)
        let asset = AssetRecord(
            volumeID: "volume",
            folderID: "folder",
            relativePath: "source2.jpg",
            filename: "source2.jpg",
            fileExtension: "jpg",
            kind: .jpeg,
            fileSize: 1000,
            mtimeNS: 1
        )
        let item = ExportJobItem(asset: asset, sourceURL: source, available: true, metadata: PhotoMetadata(), adjustments: Adjustments(), existingXMPPacket: nil)
        let preset = ExportPreset(id: "tiny", name: "Tiny", maxBytes: 10, qualityFloor: 0.90, maxDimension: 64)
        let report = ExportService.export(items: [item], destination: tempRoot.appendingPathComponent("delivery2"), preset: preset)
        XCTAssertEqual(report.exportedCount, 0)
        XCTAssertEqual(report.failedCount, 1)
        XCTAssertEqual(report.results.first?.compliantWithSizeLimit, false)
    }

    // MARK: - Camera support

    func testCameraSupportPackImportValidatesAndHashes() throws {
        let source = tempRoot.appendingPathComponent("profile.json")
        try Data("{}".utf8).write(to: source)
        let destination = tempRoot.appendingPathComponent("packs", isDirectory: true)
        let pack = try CameraSupportService.importPack(
            sourceURL: source,
            kind: "camera-profile",
            subject: "FUJIFILM X-H2S",
            licenceRef: "Test fixture licence",
            destinationDirectory: destination
        )
        XCTAssertEqual(pack.status, "installed")
        XCTAssertEqual(pack.sha256, FileFingerprint.sha256Hex(data: Data("{}".utf8)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pack.installPath ?? ""))

        let invalid = tempRoot.appendingPathComponent("bad.exe")
        try Data("nope".utf8).write(to: invalid)
        XCTAssertThrowsError(try CameraSupportService.importPack(sourceURL: invalid, kind: "camera-profile", subject: "X", licenceRef: "L", destinationDirectory: destination))
    }

    // MARK: - Helpers

    private func makeCGImage(width: Int, height: Int) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.25, green: 0.55, blue: 0.75, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.9, green: 0.45, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        return context.makeImage()!
    }

    private func writeJPEG(url: URL, width: Int, height: Int, make: String? = nil, model: String? = nil, date: String? = nil) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let image = makeCGImage(width: width, height: height)
        let clean = NSMutableData()
        let destination = CGImageDestinationCreateWithData(clean as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, ["LossyCompressionQuality": 0.9] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        var jpeg = Data(clean)
        if make != nil || model != nil || date != nil {
            // ImageIO's JPEG encoder drops TIFF/EXIF dictionaries passed via
            // CGImageDestination on this SDK, so fixtures splice a minimal
            // EXIF APP1 segment in by hand (same technique as production XMP).
            let segment = makeEXIFAPP1Segment(make: make, model: model, date: date)
            jpeg = splicedEXIF(segment: segment, into: jpeg)
        }
        try jpeg.write(to: url)
    }

    /// Minimal little-endian EXIF APP1: IFD0 with Make/Model/Orientation/
    /// DateTime + EXIF IFD pointer, EXIF IFD with DateTimeOriginal.
    private func makeEXIFAPP1Segment(make: String?, model: String?, date: String?) -> Data {
        func asciiBytes(_ string: String) -> [UInt8] { Array(string.utf8) + [0] }
        let makeBytes = make.map(asciiBytes)
        let modelBytes = model.map(asciiBytes)
        let dateBytes = date.map(asciiBytes)

        var ifd0Count = 1 // Orientation always present
        if makeBytes != nil { ifd0Count += 1 }
        if modelBytes != nil { ifd0Count += 1 }
        if dateBytes != nil { ifd0Count += 2 } // DateTime + ExifIFD pointer
        let exifCount = dateBytes != nil ? 1 : 0

        let ifd0Offset = 8
        let exifOffset = ifd0Offset + 2 + ifd0Count * 12 + 4
        var cursor = exifOffset + 2 + exifCount * 12 + 4
        func alloc(_ bytes: [UInt8]) -> UInt32 {
            let offset = UInt32(cursor)
            cursor += bytes.count
            if cursor % 2 != 0 { cursor += 1 }
            return offset
        }
        let makeOffset = makeBytes.map(alloc)
        let modelOffset = modelBytes.map(alloc)
        let dateOffset = dateBytes.map(alloc)

        var tiff: [UInt8] = []
        func u16(_ value: UInt16) { tiff.append(UInt8(value & 0xFF)); tiff.append(UInt8((value >> 8) & 0xFF)) }
        func u32(_ value: UInt32) { for shift in stride(from: 0, to: 32, by: 8) { tiff.append(UInt8((value >> shift) & 0xFF)) } }
        func entry(_ tag: UInt16, _ type: UInt16, _ count: UInt32, _ value: UInt32) {
            u16(tag); u16(type); u32(count); u32(value)
        }
        tiff.append(contentsOf: [0x49, 0x49]) // "II"
        u16(42)
        u32(UInt32(ifd0Offset))
        u16(UInt16(ifd0Count))
        if let bytes = makeBytes, let offset = makeOffset { entry(271, 2, UInt32(bytes.count), offset) }
        if let bytes = modelBytes, let offset = modelOffset { entry(272, 2, UInt32(bytes.count), offset) }
        entry(274, 3, 1, 1) // Orientation = 1, inline SHORT
        if let bytes = dateBytes, let offset = dateOffset { entry(306, 2, UInt32(bytes.count), offset) }
        if dateBytes != nil { entry(34665, 4, 1, UInt32(exifOffset)) }
        u32(0)
        if let bytes = dateBytes, let offset = dateOffset {
            u16(1)
            entry(36867, 2, UInt32(bytes.count), offset)
            u32(0)
        }
        func place(_ bytes: [UInt8]?, at offset: UInt32?) {
            guard let bytes, let offset else { return }
            while tiff.count < Int(offset) { tiff.append(0) }
            tiff.append(contentsOf: bytes)
            if tiff.count % 2 != 0 { tiff.append(0) }
        }
        place(makeBytes, at: makeOffset)
        place(modelBytes, at: modelOffset)
        place(dateBytes, at: dateOffset)

        var segment: [UInt8] = [0xFF, 0xE1]
        let length = UInt16(2 + 6 + tiff.count)
        segment.append(UInt8((length >> 8) & 0xFF))
        segment.append(UInt8(length & 0xFF))
        segment.append(contentsOf: Array("Exif".utf8) + [0, 0])
        segment.append(contentsOf: tiff)
        return Data(segment)
    }

    private func splicedEXIF(segment: Data, into jpeg: Data) -> Data {
        var result = [UInt8](jpeg)
        guard result.count > 6, result[0] == 0xFF, result[1] == 0xD8 else { return jpeg }
        var insertAt = 2
        if result[2] == 0xFF, result[3] == 0xE0 {
            let app0Length = (Int(result[4]) << 8) | Int(result[5])
            insertAt = 2 + 2 + app0Length
        }
        result.insert(contentsOf: segment, at: insertAt)
        return Data(result)
    }

    private func scanBytes(of data: Data) -> Data {
        let bytes = [UInt8](data)
        for index in 0..<(bytes.count - 1) where bytes[index] == 0xFF && bytes[index + 1] == 0xDA {
            return Data(bytes[index...])
        }
        return Data()
    }
}
