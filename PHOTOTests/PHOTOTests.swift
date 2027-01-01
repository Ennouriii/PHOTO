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
        let direct = BrowsePipeline.readImageMetadata(url: probeURL)
        XCTAssertEqual(direct.make, "FUJIFILM")
        XCTAssertEqual(direct.model, "X-H2S")
        XCTAssertEqual(direct.captureTime?.contains("2026-01-02"), true)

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

    // MARK: - Preview cache (v1.1)

    func testEmbeddedPreviewNeverFullDecodesRAWWithoutPreview() throws {
        // JPEG bytes under a RAW name and no embedded preview: browsing
        // thumbnails for RAW must return nil instead of decoding.
        let rawNamed = tempRoot.appendingPathComponent("nopreview.RAF")
        try writeJPEG(url: rawNamed, width: 48, height: 32)
        XCTAssertNil(BrowsePipeline.embeddedPreview(url: rawNamed, maxPixelSize: 320))
        XCTAssertNil(BrowsePipeline.thumbnail(url: rawNamed, maxPixelSize: 320))

        // The same bytes as JPEG may use the bounded thumbnail render.
        let jpegNamed = tempRoot.appendingPathComponent("thumb-ok.jpg")
        try writeJPEG(url: jpegNamed, width: 48, height: 32)
        XCTAssertNotNil(BrowsePipeline.thumbnail(url: jpegNamed, maxPixelSize: 320))
    }

    func testPreviewCacheServesOfflineAndInvalidatesOnChange() throws {
        let directory = tempRoot.appendingPathComponent("preview-cache", isDirectory: true)
        let source = tempRoot.appendingPathComponent("photo.jpg")
        try writeJPEG(url: source, width: 64, height: 48)
        let stat = try FileFingerprint.stat(url: source)
        let asset = AssetRecord(
            volumeID: "volume", folderID: "folder", relativePath: "photo.jpg",
            filename: "photo.jpg", fileExtension: "jpg", kind: .jpeg,
            fileSize: stat.size, mtimeNS: stat.mtimeNS
        )
        let cache = PreviewCache(directory: directory, maxBytes: 10_000_000)

        let first = try XCTUnwrap(cache.image(for: asset, sourceURL: source, maxPixelSize: 320))
        XCTAssertEqual(first.width, 64)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 1)

        // Volume disconnected: source gone, catalogued stat is the identity.
        try FileManager.default.removeItem(at: source)
        let offline = try XCTUnwrap(cache.image(for: asset, sourceURL: source, maxPixelSize: 320))
        XCTAssertEqual(offline.width, 64)

        // Source replaced on disk: live stat changes the key; no stale hit.
        try writeJPEG(url: source, width: 32, height: 24)
        let changed = try XCTUnwrap(cache.image(for: asset, sourceURL: source, maxPixelSize: 320))
        XCTAssertEqual(changed.width, 32)
    }

    func testPreviewCacheEvictionKeepsNewestAndClearEmpties() throws {
        let directory = tempRoot.appendingPathComponent("preview-cache-evict", isDirectory: true)
        var evicted: [String] = []
        let cache = PreviewCache(directory: directory, maxBytes: 1, onEvict: { evicted.append($0) })

        for index in 0..<4 {
            let source = tempRoot.appendingPathComponent("p\(index).jpg")
            try writeJPEG(url: source, width: 32, height: 24)
            let stat = try FileFingerprint.stat(url: source)
            let asset = AssetRecord(
                volumeID: "volume", folderID: "folder", relativePath: "p\(index).jpg",
                filename: "p\(index).jpg", fileExtension: "jpg", kind: .jpeg,
                fileSize: stat.size, mtimeNS: stat.mtimeNS
            )
            _ = cache.image(for: asset, sourceURL: source, maxPixelSize: 320)
        }

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 1)
        XCTAssertEqual(evicted.count, 3)

        cache.clearAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 0)
        XCTAssertEqual(cache.currentSizeBytes(), 0)
    }

    func testCatalogCacheFileRecordsRemoveAndClear() async throws {
        let store = try CatalogStore(url: tempRoot.appendingPathComponent("catalog-cache.sqlite3"))
        try await store.recordCacheFile(assetID: "a1", kind: "preview", relativePath: "k1.jpg", byteSize: 100, width: 10, height: 8, sourceFingerprint: "fp1")
        try await store.removeCacheFile(relativePath: "k1.jpg")
        try await store.recordCacheFile(assetID: "a1", kind: "preview", relativePath: "k2.jpg", byteSize: 120, width: 12, height: 9, sourceFingerprint: "fp2")
        let cleared = try await store.clearCacheFiles()
        XCTAssertEqual(cleared, 1)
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

    func testExportPreservesSourceEXIFAndPatchesPixelDimensions() throws {
        let source = tempRoot.appendingPathComponent("exif-source.jpg")
        try writeJPEG(url: source, width: 128, height: 96, make: "FUJIFILM", model: "X-H2S", date: "2026:01:02 03:04:05")
        let destination = tempRoot.appendingPathComponent("delivery-exif", isDirectory: true)
        let asset = AssetRecord(
            volumeID: "volume",
            folderID: "folder",
            relativePath: "exif-source.jpg",
            filename: "exif-source.jpg",
            fileExtension: "jpg",
            kind: .jpeg,
            fileSize: 1000,
            mtimeNS: 1
        )
        let item = ExportJobItem(
            asset: asset,
            sourceURL: source,
            available: true,
            metadata: PhotoMetadata(caption: "EXIF carry"),
            adjustments: Adjustments(),
            existingXMPPacket: nil
        )
        let preset = ExportPreset(id: "test-exif", name: "Test EXIF", maxBytes: 250_000, maxDimension: 64)
        let report = ExportService.export(items: [item], destination: destination, preset: preset)
        XCTAssertEqual(report.exportedCount, 1)
        let result = try XCTUnwrap(report.results.first)
        let output = try XCTUnwrap(result.outputPath).withCString { URL(fileURLWithPath: String(cString: $0)) }

        let meta = BrowsePipeline.readImageMetadata(url: output)
        XCTAssertEqual(meta.make, "FUJIFILM")
        XCTAssertEqual(meta.model, "X-H2S")
        XCTAssertEqual(meta.captureTime?.contains("2026-01-02"), true)
        XCTAssertEqual(meta.width, 64)

        // EXIF pixel dimensions must describe the delivered pixels, not the source.
        let sourceRef = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        let copiedProps = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(sourceRef, 0, nil))
        let props = copiedProps as NSDictionary
        let exif = props["{Exif}"] as? NSDictionary
        XCTAssertEqual((exif?["PixelXDimension"] as? NSNumber)?.intValue, meta.width)
        XCTAssertEqual((exif?["PixelYDimension"] as? NSNumber)?.intValue, meta.height)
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
            let segment = makeEXIFAPP1Segment(make: make, model: model, date: date, width: width, height: height)
            jpeg = splicedEXIF(segment: segment, into: jpeg)
        }
        try jpeg.write(to: url)
    }

    /// Camera-like little-endian EXIF APP1 (IFD0 + EXIF IFD), rich enough
    /// that ImageIO surfaces TIFF/EXIF dictionaries for it.
    private func makeEXIFAPP1Segment(make: String?, model: String?, date: String?, width: Int, height: Int) -> Data {
        struct PlannedEntry {
            var tag: UInt16
            var type: UInt16 // ASCII=2, SHORT=3, LONG=4, RATIONAL=5, UNDEFINED=7, SRATIONAL=10
            var payload: [UInt8]
        }
        func asciiPayload(_ string: String) -> [UInt8] { Array(string.utf8) + [0] }
        func shortPayload(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)] }
        func longPayload(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8((value >> (8 * $0)) & 0xFF) } }
        func rationalPayload(_ numerator: UInt32, _ denominator: UInt32) -> [UInt8] {
            longPayload(numerator) + longPayload(denominator)
        }
        func signedRationalPayload(_ numerator: Int32, _ denominator: Int32) -> [UInt8] {
            longPayload(UInt32(bitPattern: numerator)) + longPayload(UInt32(bitPattern: denominator))
        }

        let ifd0Offset = 8
        var ifd0: [PlannedEntry] = []
        if let make { ifd0.append(PlannedEntry(tag: 271, type: 2, payload: asciiPayload(make))) }
        if let model { ifd0.append(PlannedEntry(tag: 272, type: 2, payload: asciiPayload(model))) }
        ifd0.append(PlannedEntry(tag: 274, type: 3, payload: shortPayload(1)))
        ifd0.append(PlannedEntry(tag: 282, type: 5, payload: rationalPayload(300, 1)))
        ifd0.append(PlannedEntry(tag: 283, type: 5, payload: rationalPayload(300, 1)))
        ifd0.append(PlannedEntry(tag: 296, type: 3, payload: shortPayload(2)))
        ifd0.append(PlannedEntry(tag: 305, type: 2, payload: asciiPayload("PHOTO-Test")))
        if let date { ifd0.append(PlannedEntry(tag: 306, type: 2, payload: asciiPayload(date))) }
        ifd0.append(PlannedEntry(tag: 34665, type: 4, payload: [])) // ExifIFD pointer, filled below
        ifd0.sort { $0.tag < $1.tag }

        var exif: [PlannedEntry] = [
            PlannedEntry(tag: 33434, type: 5, payload: rationalPayload(1, 125)),
            PlannedEntry(tag: 33437, type: 5, payload: rationalPayload(28, 10)),
            PlannedEntry(tag: 34850, type: 3, payload: shortPayload(2)),
            PlannedEntry(tag: 34855, type: 3, payload: shortPayload(100)),
            PlannedEntry(tag: 36864, type: 7, payload: Array("0232".utf8)),
        ]
        if let date {
            exif.append(PlannedEntry(tag: 36867, type: 2, payload: asciiPayload(date)))
            exif.append(PlannedEntry(tag: 36868, type: 2, payload: asciiPayload(date)))
        }
        exif.append(contentsOf: [
            PlannedEntry(tag: 37377, type: 10, payload: signedRationalPayload(7, 1)),
            PlannedEntry(tag: 37378, type: 5, payload: rationalPayload(3, 1)),
            PlannedEntry(tag: 37379, type: 10, payload: signedRationalPayload(0, 1)),
            PlannedEntry(tag: 37383, type: 3, payload: shortPayload(5)),
            PlannedEntry(tag: 37385, type: 3, payload: shortPayload(16)),
            PlannedEntry(tag: 37386, type: 5, payload: rationalPayload(50, 1)),
            PlannedEntry(tag: 40960, type: 3, payload: shortPayload(1)),
            PlannedEntry(tag: 40962, type: 4, payload: longPayload(UInt32(width))),
            PlannedEntry(tag: 40963, type: 4, payload: longPayload(UInt32(height))),
        ])
        exif.sort { $0.tag < $1.tag }

        let exifOffset = ifd0Offset + 2 + ifd0.count * 12 + 4
        if let pointerIndex = ifd0.firstIndex(where: { $0.tag == 34665 }) {
            ifd0[pointerIndex].payload = longPayload(UInt32(exifOffset))
        }

        let unitSize: [UInt16: Int] = [2: 1, 3: 2, 4: 4, 5: 8, 7: 1, 10: 8]
        func valueCount(_ entry: PlannedEntry) -> UInt32 {
            UInt32(entry.payload.count) / UInt32(unitSize[entry.type] ?? 1)
        }

        var cursor = exifOffset + 2 + exif.count * 12 + 4
        var ifd0Offsets: [UInt16: UInt32] = [:]
        var exifOffsets: [UInt16: UInt32] = [:]
        for entry in ifd0 where entry.payload.count > 4 {
            ifd0Offsets[entry.tag] = UInt32(cursor)
            cursor += entry.payload.count
            if cursor % 2 != 0 { cursor += 1 }
        }
        for entry in exif where entry.payload.count > 4 {
            exifOffsets[entry.tag] = UInt32(cursor)
            cursor += entry.payload.count
            if cursor % 2 != 0 { cursor += 1 }
        }

        var tiff: [UInt8] = []
        func u16(_ value: UInt16) { tiff.append(UInt8(value & 0xFF)); tiff.append(UInt8((value >> 8) & 0xFF)) }
        func u32(_ value: UInt32) { for shift in stride(from: 0, to: 32, by: 8) { tiff.append(UInt8((value >> shift) & 0xFF)) } }
        func writeIFD(_ entries: [PlannedEntry], offsets: [UInt16: UInt32]) {
            u16(UInt16(entries.count))
            for entry in entries {
                u16(entry.tag)
                u16(entry.type)
                u32(valueCount(entry))
                if entry.payload.count <= 4 {
                    tiff.append(contentsOf: entry.payload)
                    for _ in entry.payload.count..<4 { tiff.append(0) }
                } else {
                    u32(offsets[entry.tag] ?? 0)
                }
            }
            u32(0)
        }
        tiff.append(contentsOf: [0x49, 0x49]) // "II"
        u16(42)
        u32(UInt32(ifd0Offset))
        writeIFD(ifd0, offsets: ifd0Offsets)
        writeIFD(exif, offsets: exifOffsets)
        func place(_ entries: [PlannedEntry], offsets: [UInt16: UInt32]) {
            for entry in entries where entry.payload.count > 4 {
                guard let offset = offsets[entry.tag] else { continue }
                while tiff.count < Int(offset) { tiff.append(0) }
                tiff.append(contentsOf: entry.payload)
                if tiff.count % 2 != 0 { tiff.append(0) }
            }
        }
        place(ifd0, offsets: ifd0Offsets)
        place(exif, offsets: exifOffsets)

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
