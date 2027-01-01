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
        // cache_files.asset_id has a foreign key — register a real parent.
        let volumeID = try await store.registerVolume(VolumeCandidate(volumeUUID: "cache-vol", name: "CacheVol", rootPath: tempRoot.path))
        let folderID = try await store.folderID(volumeID: volumeID, relativePath: "cache-folder")
        let assetID = "asset-cache-test"
        _ = try await store.upsertAsset(AssetRecord(
            id: assetID, volumeID: volumeID, folderID: folderID,
            relativePath: "cache-folder/MOCK.jpg", filename: "MOCK.jpg", fileExtension: "jpg",
            kind: .jpeg, fileSize: 1, mtimeNS: 1, fingerprintSHA256: "abc123"
        ))
        try await store.recordCacheFile(assetID: assetID, kind: "thumb512", relativePath: "k1.jpg", byteSize: 100, width: 10, height: 8, sourceFingerprint: "fp1")
        try await store.removeCacheFile(relativePath: "k1.jpg")
        try await store.recordCacheFile(assetID: assetID, kind: "thumb512", relativePath: "k2.jpg", byteSize: 120, width: 12, height: 9, sourceFingerprint: "fp2")
        let cleared = try await store.clearCacheFiles()
        XCTAssertEqual(cleared, 1)
    }

    // MARK: - Volume recognition (v1.1 §4)

    func testVolumeRefreshRecognizesMovedRenamedAndOffline() async throws {
        let store = try CatalogStore(url: tempRoot.appendingPathComponent("catalog-vol.sqlite3"))
        let rootA = tempRoot.appendingPathComponent("SSD-A", isDirectory: true)
        try FileManager.default.createDirectory(at: rootA, withIntermediateDirectories: true)
        let candidateA = VolumeCandidate(volumeUUID: "UUID-1", name: "SSD", rootPath: rootA.path)
        let volumeID = try await store.registerVolume(candidateA)
        XCTAssertEqual(VolumeIdentity.markerUUID(at: rootA), "UUID-1")

        // Same physical volume reconnected elsewhere, renamed.
        let rootB = tempRoot.appendingPathComponent("SSD-B", isDirectory: true)
        try FileManager.default.createDirectory(at: rootB, withIntermediateDirectories: true)
        try FileManager.default.moveItem(
            at: rootA.appendingPathComponent(".photo-volume.json"),
            to: rootB.appendingPathComponent(".photo-volume.json")
        )
        var candidateB = VolumeCandidate(volumeUUID: "UUID-1", name: "Archive SSD", rootPath: rootB.path)
        let report = try await store.refreshVolumesFromMounted([candidateB])
        XCTAssertEqual(report.recognized, 1)
        XCTAssertEqual(report.moved, 1)
        XCTAssertEqual(report.renamed, 1)
        XCTAssertEqual(report.offline, 0)
        let volumes = try await store.volumes()
        XCTAssertEqual(volumes.first?.id, volumeID)
        XCTAssertEqual(volumes.first?.rootPath, rootB.path)
        XCTAssertEqual(volumes.first?.name, "Archive SSD")
        XCTAssertEqual(volumes.first?.isOnlineCached, true)

        // Marker-only recognition when no filesystem UUID is available.
        candidateB.volumeUUID = nil
        let report2 = try await store.refreshVolumesFromMounted([candidateB])
        XCTAssertEqual(report2.recognized, 1)
        XCTAssertEqual(report2.moved, 0)

        // Unmounted: marked offline, catalog remains readable.
        let report3 = try await store.refreshVolumesFromMounted([])
        XCTAssertEqual(report3.offline, 1)
        let after = try await store.volumes()
        XCTAssertEqual(after.first?.isOnlineCached, false)
    }

    // MARK: - Metadata round-trips (v1.1 §3)

    func testMetadataRoundTripJPEGPreservesIPTCGPSAndUnknownXMP() throws {
        let file = tempRoot.appendingPathComponent("roundtrip.jpg")
        try writeJPEG(url: file, width: 64, height: 48, make: "FUJIFILM", model: "X-H2S",
                      date: "2026:01:02 03:04:05", gps: (latitude: 36.8065, longitude: 10.1815))
        var data = try Data(contentsOf: file)
        data = spliced(segment: iptcAPP13Segment(), into: data)
        let packet = Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:acme="http://example.com/acme/"><rdf:Description rdf:about="" acme:Custom="keep-me-intact"><acme:Note>untouched</acme:Note></rdf:Description></rdf:RDF></x:xmpmeta>
        """.utf8)
        data = try MetadataService.replacingXMP(inJPEGData: data, packet: packet)
        try data.write(to: file)
        let originalBytes = try Data(contentsOf: file)

        let before = BrowsePipeline.readImageMetadata(url: file)
        XCTAssertEqual(before.make, "FUJIFILM")
        XCTAssertEqual(before.gpsLatitude ?? 0, 36.8065, accuracy: 0.001)
        XCTAssertEqual(before.gpsLongitude ?? 0, 10.1815, accuracy: 0.001)

        _ = try MetadataService.embed(
            metadata: PhotoMetadata(caption: "Edited caption only.", rating: 2),
            intoJPEGAt: file,
            backupDirectory: tempRoot.appendingPathComponent("backups-rt")
        )

        let afterBytes = try Data(contentsOf: file)
        // The IPTC APP13 segment survives the XMP rewrite byte-for-byte.
        XCTAssertNotNil(afterBytes.range(of: iptcAPP13Segment()))
        let after = BrowsePipeline.readImageMetadata(url: file)
        XCTAssertEqual(after.make, "FUJIFILM")
        XCTAssertEqual(after.model, "X-H2S")
        XCTAssertEqual(after.gpsLatitude ?? 0, 36.8065, accuracy: 0.001)
        XCTAssertEqual(after.gpsLongitude ?? 0, 10.1815, accuracy: 0.001)
        XCTAssertEqual(scanBytes(of: afterBytes), scanBytes(of: originalBytes))

        let xmp = try MetadataService.readEmbeddedMetadata(jpegURL: file)
        XCTAssertEqual(xmp.caption, "Edited caption only.")
        XCTAssertEqual(xmp.rating, 2)
        let xmpText = String(decoding: afterBytes, as: UTF8.self)
        XCTAssertTrue(xmpText.contains("keep-me-intact"))
        XCTAssertTrue(xmpText.contains("untouched"))
    }

    func testMetadataRoundTripSidecarPreservesAllFields() throws {
        let file = tempRoot.appendingPathComponent("RT0001.RAF")
        try Data("fake-raf".utf8).write(to: file)
        let sidecar = MetadataService.sidecarURL(for: file)
        let initial = """
        <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" xmlns:aux="http://ns.adobe.com/exif/1.0/aux/" xmlns:acme="http://example.com/acme/">
            <rdf:Description rdf:about="" xmp:Rating="3" xmp:Label="Blue" photoshop:Headline="Original headline" aux:Lens="XF 50mm f/2" acme:Custom="keep-me">
              <dc:description><rdf:Alt><rdf:li xml:lang="x-default">Original caption.</rdf:li></rdf:Alt></dc:description>
              <dc:creator><rdf:Seq><rdf:li>A. Photographer</rdf:li></rdf:Seq></dc:creator>
              <dc:rights><rdf:Alt><rdf:li xml:lang="x-default">(c) Tester</rdf:li></rdf:Alt></dc:rights>
              <dc:subject><rdf:Bag><rdf:li>Tunis</rdf:li><rdf:li>street</rdf:li></rdf:Bag></dc:subject>
              <acme:Note>do-not-touch</acme:Note>
            </rdf:Description>
          </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
        try Data(initial.utf8).write(to: sidecar)

        var metadata = MetadataService.loadMetadata(for: file)
        XCTAssertEqual(metadata.caption, "Original caption.")
        XCTAssertEqual(metadata.rating, 3)
        metadata.rating = 5 // the one field that changes

        _ = try MetadataService.writeSidecar(metadata: metadata, for: file, backupDirectory: tempRoot.appendingPathComponent("backups-rt2"))

        let reparsed = MetadataService.loadMetadata(for: file)
        XCTAssertEqual(reparsed.rating, 5)
        XCTAssertEqual(reparsed.caption, "Original caption.")
        XCTAssertEqual(reparsed.headline, "Original headline")
        XCTAssertEqual(reparsed.creator, "A. Photographer")
        XCTAssertEqual(reparsed.copyright, "(c) Tester")
        XCTAssertEqual(Set(reparsed.keywords), ["Tunis", "street"])
        XCTAssertEqual(reparsed.colourLabel, .blue)

        let written = try String(contentsOf: sidecar, encoding: .utf8)
        XCTAssertTrue(written.contains("keep-me"))
        XCTAssertTrue(written.contains("do-not-touch"))
        XCTAssertTrue(written.contains("XF 50mm f/2"))
    }

    func testExportPreservesGPSCoordinates() throws {
        let source = tempRoot.appendingPathComponent("gps-source.jpg")
        try writeJPEG(url: source, width: 64, height: 48, make: "FUJIFILM", model: "X-T2",
                      date: "2026:01:02 03:04:05", gps: (latitude: 36.8065, longitude: 10.1815))
        let destination = tempRoot.appendingPathComponent("delivery-gps", isDirectory: true)
        let asset = AssetRecord(
            volumeID: "volume", folderID: "folder", relativePath: "gps-source.jpg",
            filename: "gps-source.jpg", fileExtension: "jpg", kind: .jpeg,
            fileSize: 1000, mtimeNS: 1
        )
        let item = ExportJobItem(
            asset: asset, sourceURL: source, available: true,
            metadata: PhotoMetadata(caption: "GPS carry"),
            adjustments: Adjustments(), existingXMPPacket: nil
        )
        let preset = ExportPreset(id: "test-gps", name: "Test GPS", maxBytes: 250_000, maxDimension: 64)
        let report = ExportService.export(items: [item], destination: destination, preset: preset)
        XCTAssertEqual(report.exportedCount, 1)
        let result = try XCTUnwrap(report.results.first)
        let output = try XCTUnwrap(result.outputPath).withCString { URL(fileURLWithPath: String(cString: $0)) }
        let meta = BrowsePipeline.readImageMetadata(url: output)
        XCTAssertEqual(meta.gpsLatitude ?? 0, 36.8065, accuracy: 0.001)
        XCTAssertEqual(meta.gpsLongitude ?? 0, 10.1815, accuracy: 0.001)
    }

    // MARK: - Batch cull & offline queue (v1.1 §5)

    func testBatchMetadataWritesQueueOfflineAndFlushOnReconnect() async throws {
        let store = try CatalogStore(url: tempRoot.appendingPathComponent("catalog-batch.sqlite3"))
        let volumeID = try await store.registerVolume(VolumeCandidate(volumeUUID: "batch-vol", name: "BatchVol", rootPath: tempRoot.path))
        let folderID = try await store.folderID(volumeID: volumeID, relativePath: "batch")
        let folderURL = tempRoot.appendingPathComponent("batch", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let online = folderURL.appendingPathComponent("ONLINE.jpg")
        let offline = folderURL.appendingPathComponent("OFFLINE.jpg")
        try writeJPEG(url: online, width: 32, height: 24)
        try writeJPEG(url: offline, width: 32, height: 24)
        let onlineID = "online-asset"
        _ = try await store.upsertAsset(AssetRecord(
            id: onlineID, volumeID: volumeID, folderID: folderID,
            relativePath: "batch/ONLINE.jpg", filename: "ONLINE.jpg", fileExtension: "jpg",
            kind: .jpeg, fileSize: 100, mtimeNS: 1, fingerprintSHA256: "h-on"
        ))
        let offlineID = "offline-asset"
        _ = try await store.upsertAsset(AssetRecord(
            id: offlineID, volumeID: volumeID, folderID: folderID,
            relativePath: "batch/OFFLINE.jpg", filename: "OFFLINE.jpg", fileExtension: "jpg",
            kind: .jpeg, fileSize: 100, mtimeNS: 1, fingerprintSHA256: "h-off"
        ))

        // Volume offline: apply to catalog and queue the file writes.
        let patch = PhotoMetadata(keywords: ["batch"], rating: 5, flag: .pick, colourLabel: .red)
        let queued = try await store.queueBatchMetadata(assetIDs: [onlineID, offlineID], patch: patch)
        XCTAssertEqual(queued, 2)
        let queuedAsset = try await store.asset(id: onlineID)
        XCTAssertEqual(queuedAsset?.rating, 5)

        // Reconnect one volume: its write flushes, the other stays queued.
        let flushed = try await store.flushPendingMetadataWrites(
            resolveURL: { id in id == onlineID ? online : nil },
            backupDirectory: tempRoot.appendingPathComponent("backups-batch")
        )
        XCTAssertEqual(flushed.written, 1)
        XCTAssertEqual(flushed.remaining, 1)
        let remaining = try await store.pendingMetadataWrites()
        XCTAssertEqual(remaining.map { $0.assetID }, [offlineID])
        XCTAssertEqual(MetadataService.loadMetadata(for: online).rating, 5)

        // The second volume reconnects — queue drains completely.
        let drained = try await store.flushPendingMetadataWrites(
            resolveURL: { id in id == offlineID ? offline : nil },
            backupDirectory: tempRoot.appendingPathComponent("backups-batch")
        )
        XCTAssertEqual(drained.written, 1)
        XCTAssertEqual(drained.remaining, 0)
        let drainedPending = try await store.pendingMetadataWrites()
        XCTAssertTrue(drainedPending.isEmpty)
    }

    // MARK: - Export presets/templates/cancellation (v1.1 §6)

    func testExportSeedPresetsIncludeDeliveryCaps() throws {
        let ids = ExportPreset.seedPresets.map { $0.id }
        XCTAssertTrue(ids.contains("delivery-5mb"))
        XCTAssertTrue(ids.contains("delivery-10mb"))
        XCTAssertTrue(ids.contains("delivery-20mb"))
        XCTAssertEqual(ExportPreset.seedPresets.first { $0.id == "delivery-5mb" }?.maxBytes, 5 * 1024 * 1024)
        XCTAssertEqual(ExportPreset.seedPresets.first { $0.id == "delivery-10mb" }?.maxBytes, 10 * 1024 * 1024)
        XCTAssertEqual(ExportPreset.seedPresets.first { $0.id == "delivery-20mb" }?.maxBytes, 20 * 1024 * 1024)
    }

    func testFilenameTemplateExpansionIsSanitized() throws {
        let ctx = ExportFilenameContext(
            originalFilename: "DSC 0001_final.RAF", sequence: 7,
            captureDate: Date(timeIntervalSince1970: 1_767_322_800),
            assetID: "ignored"
        )
        XCTAssertEqual(ExportService.expandFilenameTemplate("{name}-{seq}", context: ctx), "DSC-0001_final-0007")
        XCTAssertEqual(ExportService.expandFilenameTemplate("{date}", context: ctx), "2026-01-02")
        XCTAssertEqual(ExportService.expandFilenameTemplate("photo-{unknown}", context: ctx), "photo-{unknown}")
    }

    func testExportCancellationStopsBatch() throws {
        let source = tempRoot.appendingPathComponent("cancel-source.jpg")
        try writeJPEG(url: source, width: 48, height: 32)
        let items = (0..<3).map { index in
            ExportJobItem(
                asset: AssetRecord(id: "cancel-\(index)", volumeID: "v", folderID: "f",
                                   relativePath: "cancel-source.jpg", filename: "cancel-source.jpg",
                                   fileExtension: "jpg", kind: .jpeg, fileSize: 1000, mtimeNS: 1),
                sourceURL: source, available: true,
                metadata: PhotoMetadata(), adjustments: Adjustments(), existingXMPPacket: nil
            )
        }
        let preset = ExportPreset(id: "test-cancel", name: "Test Cancel", maxBytes: 250_000, maxDimension: 48)
        final class CancelSignal: @unchecked Sendable { var value = false }
        let signal = CancelSignal()
        let report = ExportService.export(
            items: items,
            destination: tempRoot.appendingPathComponent("delivery-cancel", isDirectory: true),
            preset: preset,
            progress: { _, _ in signal.value = true },
            isCancelled: { signal.value }
        )
        XCTAssertEqual(report.exportedCount, 1)
        XCTAssertEqual(report.results.count, 3)
        XCTAssertTrue(report.results.dropFirst().allSatisfy { $0.status == "cancelled" })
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

    private func writeJPEG(url: URL, width: Int, height: Int, make: String? = nil, model: String? = nil, date: String? = nil, gps: (latitude: Double, longitude: Double)? = nil) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let image = makeCGImage(width: width, height: height)
        let clean = NSMutableData()
        let destination = CGImageDestinationCreateWithData(clean as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, ["LossyCompressionQuality": 0.9] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        var jpeg = Data(clean)
        if make != nil || model != nil || date != nil || gps != nil {
            // ImageIO's JPEG encoder drops TIFF/EXIF dictionaries passed via
            // CGImageDestination on this SDK, so fixtures splice a minimal
            // EXIF APP1 segment in by hand (same technique as production XMP).
            let segment = makeEXIFAPP1Segment(make: make, model: model, date: date, width: width, height: height, gps: gps)
            jpeg = splicedEXIF(segment: segment, into: jpeg)
        }
        try jpeg.write(to: url)
    }

    /// Camera-like little-endian EXIF APP1 (IFD0 + EXIF IFD), rich enough
    /// that ImageIO surfaces TIFF/EXIF dictionaries for it.
    private func makeEXIFAPP1Segment(make: String?, model: String?, date: String?, width: Int, height: Int, gps: (latitude: Double, longitude: Double)? = nil) -> Data {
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
        func dmsPayload(_ decimal: Double) -> [UInt8] {
            let absolute = abs(decimal)
            let degrees = Int(absolute)
            let minutesFloat = (absolute - Double(degrees)) * 60
            let minutes = Int(minutesFloat)
            let seconds = Int(((minutesFloat - Double(minutes)) * 60 * 10000).rounded())
            return rationalPayload(UInt32(degrees), 1)
                + rationalPayload(UInt32(minutes), 1)
                + rationalPayload(UInt32(seconds), 10000)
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
        if gps != nil { ifd0.append(PlannedEntry(tag: 34853, type: 4, payload: [])) } // GPSIFD pointer, filled below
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

        var gpsEntries: [PlannedEntry] = []
        if let gps {
            gpsEntries = [
                PlannedEntry(tag: 0, type: 1, payload: [2, 2, 0, 0]),
                PlannedEntry(tag: 1, type: 2, payload: asciiPayload(gps.latitude >= 0 ? "N" : "S")),
                PlannedEntry(tag: 2, type: 5, payload: dmsPayload(gps.latitude)),
                PlannedEntry(tag: 3, type: 2, payload: asciiPayload(gps.longitude >= 0 ? "E" : "W")),
                PlannedEntry(tag: 4, type: 5, payload: dmsPayload(gps.longitude)),
            ]
        }

        let exifOffset = ifd0Offset + 2 + ifd0.count * 12 + 4
        let gpsOffset = exifOffset + 2 + exif.count * 12 + 4
        if let pointerIndex = ifd0.firstIndex(where: { $0.tag == 34665 }) {
            ifd0[pointerIndex].payload = longPayload(UInt32(exifOffset))
        }
        if gps != nil, let gpsPointerIndex = ifd0.firstIndex(where: { $0.tag == 34853 }) {
            ifd0[gpsPointerIndex].payload = longPayload(UInt32(gpsOffset))
        }

        let unitSize: [UInt16: Int] = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 7: 1, 10: 8]
        func valueCount(_ entry: PlannedEntry) -> UInt32 {
            UInt32(entry.payload.count) / UInt32(unitSize[entry.type] ?? 1)
        }

        var cursor = exifOffset + 2 + exif.count * 12 + 4 + (gpsEntries.isEmpty ? 0 : 2 + gpsEntries.count * 12 + 4)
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
        var gpsOffsets: [UInt16: UInt32] = [:]
        for entry in gpsEntries where entry.payload.count > 4 {
            gpsOffsets[entry.tag] = UInt32(cursor)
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
        if !gpsEntries.isEmpty { writeIFD(gpsEntries, offsets: gpsOffsets) }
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
        place(gpsEntries, offsets: gpsOffsets)

        var segment: [UInt8] = [0xFF, 0xE1]
        let length = UInt16(2 + 6 + tiff.count)
        segment.append(UInt8((length >> 8) & 0xFF))
        segment.append(UInt8(length & 0xFF))
        segment.append(contentsOf: Array("Exif".utf8) + [0, 0])
        segment.append(contentsOf: tiff)
        return Data(segment)
    }

    private func splicedEXIF(segment: Data, into jpeg: Data) -> Data {
        spliced(segment: segment, into: jpeg)
    }

    private func spliced(segment: Data, into jpeg: Data) -> Data {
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

    /// Minimal Photoshop-IRB APP13 segment wrapping IPTC-IIM records, as
    /// produced by agencies/news wires. Deterministic for byte searches.
    private func iptcAPP13Segment() -> Data {
        func record(_ dataset: UInt8, _ value: String) -> [UInt8] {
            var bytes: [UInt8] = [0x1C, 2, dataset, 0, UInt8(value.utf8.count)]
            bytes.append(contentsOf: value.utf8)
            return bytes
        }
        var iptc: [UInt8] = []
        iptc.append(contentsOf: record(5, "Test Object"))
        iptc.append(contentsOf: record(25, "Tunis"))
        iptc.append(contentsOf: record(25, "portrait"))
        iptc.append(contentsOf: record(55, "20260102"))
        iptc.append(contentsOf: record(80, "A. Photographer"))
        iptc.append(contentsOf: record(105, "Headline One"))
        iptc.append(contentsOf: record(110, "Agency Credit"))
        iptc.append(contentsOf: record(115, "Source Desk"))
        iptc.append(contentsOf: record(120, "Caption from IPTC stays."))
        iptc.append(contentsOf: record(116, "(c) Tester"))

        var irb: [UInt8] = [0x38, 0x42, 0x49, 0x4D, 0x04, 0x04, 0x00, 0x00] // "8BIM", resource 0x0404, empty Pascal name padded to even
        for shift in stride(from: 24, to: -8, by: -8) {
            irb.append(UInt8((iptc.count >> shift) & 0xFF))
        }
        irb.append(contentsOf: iptc)
        if iptc.count % 2 != 0 { irb.append(0) }

        var segment: [UInt8] = [0xFF, 0xED]
        let payload = Array("Photoshop 3.0\u{0}".utf8) + irb
        let length = UInt16(payload.count + 2)
        segment.append(UInt8((length >> 8) & 0xFF))
        segment.append(UInt8(length & 0xFF))
        segment.append(contentsOf: payload)
        return Data(segment)
    }

    private func scanBytes(of data: Data) -> Data {
        let bytes = [UInt8](data)
        for index in 0..<(bytes.count - 1) where bytes[index] == 0xFF && bytes[index + 1] == 0xDA {
            return Data(bytes[index...])
        }
        return Data()
    }

    // MARK: - Benchmarks (v1.1 §7)

    func testBenchmarkIngestThumbnailsReopenExport() async throws {
        let benchRoot = tempRoot.appendingPathComponent("bench", isDirectory: true)
        let folder = benchRoot.appendingPathComponent("photos", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let count = 240
        for index in 0..<count {
            try writeJPEG(url: folder.appendingPathComponent(String(format: "DSC%04d.jpg", index)), width: 320, height: 240)
        }

        let dbURL = benchRoot.appendingPathComponent("bench.sqlite3")
        let store = try CatalogStore(url: dbURL)
        let ingestStart = Date()
        let summary = try await IngestService.scan(folderURL: folder, volumeRootOverride: benchRoot, store: store)
        let ingestSeconds = Date().timeIntervalSince(ingestStart)
        XCTAssertEqual(summary.filesIndexed, count)

        let assets = try await store.assets()
        XCTAssertEqual(assets.count, count)
        let cache = PreviewCache(directory: benchRoot.appendingPathComponent("bench-cache", isDirectory: true), maxBytes: 64 * 1024 * 1024)
        let thumbStart = Date()
        var thumbs = 0
        for asset in assets {
            let url = benchRoot.appendingPathComponent(asset.relativePath)
            if cache.image(for: asset, sourceURL: url, maxPixelSize: 320) != nil { thumbs += 1 }
        }
        let thumbSeconds = Date().timeIntervalSince(thumbStart)
        XCTAssertEqual(thumbs, count)

        await store.close()
        let reopenStart = Date()
        let reopened = try CatalogStore(url: dbURL)
        let reopenedAssets = try await reopened.assets()
        let reopenSeconds = Date().timeIntervalSince(reopenStart)
        XCTAssertEqual(reopenedAssets.count, count)
        await reopened.close()

        let items = assets.prefix(24).map { asset in
            ExportJobItem(asset: asset, sourceURL: benchRoot.appendingPathComponent(asset.relativePath), available: true, metadata: PhotoMetadata(), adjustments: Adjustments(), existingXMPPacket: nil)
        }
        let preset = ExportPreset(id: "bench", name: "Bench", maxBytes: 1_000_000, maxDimension: 320)
        let exportStart = Date()
        let report = ExportService.export(items: Array(items), destination: benchRoot.appendingPathComponent("out", isDirectory: true), preset: preset)
        let exportSeconds = Date().timeIntervalSince(exportStart)
        XCTAssertEqual(report.exportedCount, 24)

        let lines = [
            "PHOTO benchmarks (CI, macos-15 arm64)",
            "files: \(count) synthetic 320x240 JPEGs indexed in place",
            String(format: "ingest scan + SHA-256: %.2fs (%.0f files/s)", ingestSeconds, Double(count) / max(ingestSeconds, 0.001)),
            String(format: "thumbnail burst 320px via PreviewCache: %.2fs", thumbSeconds),
            String(format: "catalog close + reopen + list \(count): %.2fs", reopenSeconds),
            String(format: "export 24 verified JPEGs (max 1 MB): %.2fs", exportSeconds),
        ]
        let text = lines.joined(separator: "\n")
        print(text)
        if let runnerTemp = ProcessInfo.processInfo.environment["RUNNER_TEMP"] {
            try? text.write(toFile: (runnerTemp as NSString).appendingPathComponent("photo-benchmarks.txt"), atomically: true, encoding: .utf8)
        }
        try? text.write(toFile: (NSTemporaryDirectory() as NSString).appendingPathComponent("photo-benchmarks.txt"), atomically: true, encoding: .utf8)
        // Generous regression budgets for shared CI runners. Tighten once
        // a local Apple Silicon baseline exists (docs/14-v11-benchmarks.md).
        XCTAssertLessThan(ingestSeconds, 60, "ingest budget exceeded")
        XCTAssertLessThan(thumbSeconds, 60, "thumbnail budget exceeded")
        XCTAssertLessThan(reopenSeconds, 30, "reopen budget exceeded")
        XCTAssertLessThan(exportSeconds, 60, "export budget exceeded")
    }

    // MARK: - Screenshot tour support

    func testScreenshotSectionNameMapping() {
        XCTAssertEqual(WorkflowSection.fromCommandLineName("browse"), .browse)
        XCTAssertEqual(WorkflowSection.fromCommandLineName("REFINE"), .refine)
        XCTAssertEqual(WorkflowSection.fromCommandLineName("export"), .export)
        XCTAssertEqual(WorkflowSection.fromCommandLineName("settings"), .settings)
        XCTAssertNil(WorkflowSection.fromCommandLineName("nope"))
        XCTAssertNil(WorkflowSection.fromCommandLineName(nil))
    }

    // MARK: - Import review & copy (V12)

    func testImportCopySelectedOnlyVerifiesAndIndexes() async throws {
        let store = try CatalogStore(url: tempRoot.appendingPathComponent("catalog-import.sqlite3"))
        let src = tempRoot.appendingPathComponent("card", isDirectory: true)
        let dst = tempRoot.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try writeJPEG(url: src.appendingPathComponent("DSC0001.jpg"), width: 32, height: 24)
        try writeJPEG(url: src.appendingPathComponent("DSC0002.jpg"), width: 32, height: 24)
        try writeJPEG(url: src.appendingPathComponent("DSC0003.RAF"), width: 32, height: 24)
        let candidates = IngestService.scanCandidates(sourceURL: src)
        XCTAssertEqual(candidates.count, 3)
        let selected = Set(candidates.filter { $0.filename != "DSC0002.jpg" }.map(\.id))
        let report = try await IngestService.importCopy(candidates: candidates, selectedIDs: selected, destinationRoot: dst, organize: .none, mode: .copyToLibrary, store: store, progress: { _, _ in }, isCancelled: { false })
        XCTAssertEqual(report.copied, 2)
        XCTAssertEqual(report.failed, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dst.appendingPathComponent("DSC0001.jpg").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dst.appendingPathComponent("DSC0002.jpg").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: src.appendingPathComponent("DSC0002.jpg").path))
        let assets = try await store.assets()
        XCTAssertEqual(assets.count, 2)

        let again = try await IngestService.importCopy(candidates: candidates, selectedIDs: selected, destinationRoot: dst, organize: .none, mode: .copyToLibrary, store: store, progress: { _, _ in }, isCancelled: { false })
        XCTAssertEqual(again.copied, 0)
        XCTAssertEqual(again.skippedExistingVerified, 2)
    }

    func testImportCopyCancellationCopiesNothing() async throws {
        let store = try CatalogStore(url: tempRoot.appendingPathComponent("catalog-import-cancel.sqlite3"))
        let src = tempRoot.appendingPathComponent("card-cancel", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try writeJPEG(url: src.appendingPathComponent("DSC0001.jpg"), width: 32, height: 24)
        let candidates = IngestService.scanCandidates(sourceURL: src)
        let dst = tempRoot.appendingPathComponent("library-cancel", isDirectory: true)
        let report = try await IngestService.importCopy(candidates: candidates, selectedIDs: Set(candidates.map(\.id)), destinationRoot: dst, organize: .none, mode: .copyToLibrary, store: store, progress: { _, _ in }, isCancelled: { true })
        XCTAssertTrue(report.cancelled)
        XCTAssertEqual(report.copied, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dst.appendingPathComponent("DSC0001.jpg").path))
    }

    func testOrganizeRelativePathByDateAndSubfolder() {
        let mtime = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(IngestService.organizeRelativePath(filename: "DSC1.RAF", captureDate: "2026-01-02T03:04:05Z", modificationDate: mtime, organize: .byDate), "2026/01/2026-01-02/DSC1.RAF")
        XCTAssertEqual(IngestService.organizeRelativePath(filename: "DSC1.RAF", captureDate: nil, modificationDate: Date(timeIntervalSince1970: 1_767_322_800), organize: .byDate), "2026/01/2026-01-02/DSC1.RAF")
        XCTAssertEqual(IngestService.organizeRelativePath(filename: "DSC1.RAF", captureDate: nil, modificationDate: mtime, organize: .subfolder("Trip / 2026")), "Trip - 2026/DSC1.RAF")
        XCTAssertEqual(IngestService.organizeRelativePath(filename: "DSC1.RAF", captureDate: nil, modificationDate: mtime, organize: .none), "DSC1.RAF")
    }

    func testCatalogDatabaseURLResolution() throws {
        let package = tempRoot.appendingPathComponent("Fieldwork.photo", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        XCTAssertEqual(CatalogStore.databaseURL(forCatalogLocation: package).lastPathComponent, "catalog.sqlite3")
        let file = tempRoot.appendingPathComponent("catalog.sqlite3")
        XCTAssertEqual(CatalogStore.databaseURL(forCatalogLocation: file).path, file.path)
    }

    // MARK: - Keyboard workflow (P0)

    func testKeyboardTranslatorBrowseNavigationAndLoupe() {
        var ctx = ShortcutContext(section: .browse, hasSelectedAsset: true)
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 123), context: ctx), ShortcutAction.previousPhoto(extendSelection: false))
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 124, modifiers: ShortcutModifiers(shift: true)), context: ctx), ShortcutAction.nextPhoto(extendSelection: true))
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 126), context: ctx), ShortcutAction.previousRow(extendSelection: false))
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 125), context: ctx), ShortcutAction.nextRow(extendSelection: false))
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 49), context: ctx), ShortcutAction.toggleLoupe)
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 36), context: ctx), ShortcutAction.openRefine)
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 14, characters: "e", modifiers: ShortcutModifiers(command: true)), context: ctx), ShortcutAction.openRefine)
        ctx.isLoupePresented = true
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 53), context: ctx), ShortcutAction.escape)
    }

    func testKeyboardTranslatorRatingsAndToggles() {
        let ctx = ShortcutContext(section: .cull, hasSelectedAsset: true)
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 18, characters: "!", modifiers: ShortcutModifiers(shift: true)), context: ctx), ShortcutAction.setRating(1))
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 21, characters: "$", modifiers: ShortcutModifiers(shift: true)), context: ctx), ShortcutAction.setRating(4))
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 23, characters: "%", modifiers: ShortcutModifiers(shift: true)), context: ctx), ShortcutAction.setRating(5))
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 29, characters: ")", modifiers: ShortcutModifiers(shift: true)), context: ctx), ShortcutAction.setRating(nil))
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 7, characters: "x"), context: ctx), ShortcutAction.toggleBatchSelection)
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 35, characters: "p"), context: ctx), ShortcutAction.togglePick)
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 15, characters: "r"), context: ctx), ShortcutAction.toggleReject)
        // Plain digits without Shift are not ratings.
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 18, characters: "1"), context: ctx), ShortcutAction.none)
    }

    func testKeyboardTranslatorSuppressesTextEditingAndControls() {
        var ctx = ShortcutContext(section: .browse, isTextEditing: true, hasSelectedAsset: true)
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 124), context: ctx), ShortcutAction.none)
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 49, characters: " "), context: ctx), ShortcutAction.none)
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 18, characters: "!", modifiers: ShortcutModifiers(shift: true)), context: ctx), ShortcutAction.none)
        ctx = ShortcutContext(section: .refine, isTextEditing: true, hasSelectedAsset: true, preservesControlArrows: true)
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 124), context: ctx), ShortcutAction.none)
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 1, characters: "s", modifiers: ShortcutModifiers(command: true)), context: ctx), ShortcutAction.saveRefineAdjustments)
        ctx = ShortcutContext(section: .refine, hasSelectedAsset: true, preservesControlArrows: true)
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 124), context: ctx), ShortcutAction.none)
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 24, characters: "=", modifiers: ShortcutModifiers(command: true)), context: ctx), ShortcutAction.zoomIn)
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 15, characters: "R", modifiers: ShortcutModifiers(shift: true, command: true)), context: ctx), ShortcutAction.resetRefineAdjustments)
        let review = ShortcutContext(section: .browse, hasSelectedAsset: true, isImportReview: true)
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 124), context: review), ShortcutAction.none)
        let exporter = ShortcutContext(section: .export, hasSelectedAsset: true)
        XCTAssertEqual(KeyboardShortcutTranslator.action(for: ShortcutKeyEvent(keyCode: 124), context: exporter), ShortcutAction.none)
    }

    func testPhotoSelectionNavigatorRules() {
        XCTAssertEqual(PhotoSelectionNavigator.targetIndex(currentIndex: nil, offset: 1, count: 9), 0)
        XCTAssertEqual(PhotoSelectionNavigator.targetIndex(currentIndex: nil, offset: -1, count: 9), 8)
        XCTAssertEqual(PhotoSelectionNavigator.targetIndex(currentIndex: 0, offset: -3, count: 9), 0)
        XCTAssertEqual(PhotoSelectionNavigator.targetIndex(currentIndex: 8, offset: 5, count: 9), 8)
        XCTAssertNil(PhotoSelectionNavigator.targetIndex(currentIndex: 0, offset: 1, count: 0))
        XCTAssertEqual(PhotoSelectionNavigator.columnCount(containerWidth: 800, minimumItemWidth: 150, spacing: 12, horizontalPadding: 24), 4)
        XCTAssertEqual(PhotoSelectionNavigator.columnCount(containerWidth: 380, minimumItemWidth: 190, spacing: 12, horizontalPadding: 24), 1)
        let ids = ["a", "b", "c", "d", "e"]
        let collapsed = PhotoSelectionNavigator.navigationSelection(visibleIDs: ids, currentID: "b", targetID: "d", extendSelection: false, existingSelection: ["a", "b"], anchorID: "b")
        XCTAssertEqual(collapsed.selection, ["d"])
        XCTAssertEqual(collapsed.anchorID, "d")
        let extended = PhotoSelectionNavigator.navigationSelection(visibleIDs: ids, currentID: "b", targetID: "d", extendSelection: true, existingSelection: ["b"], anchorID: "b")
        XCTAssertEqual(extended.selection, ["b", "c", "d"])
        XCTAssertEqual(extended.anchorID, "b")
        let backwards = PhotoSelectionNavigator.navigationSelection(visibleIDs: ids, currentID: "d", targetID: "b", extendSelection: true, existingSelection: ["d"], anchorID: "d")
        XCTAssertEqual(backwards.selection, ["b", "c", "d"])
        XCTAssertEqual(PhotoSelectionNavigator.toggledSelection(["a"], targetID: "b"), ["a", "b"])
        XCTAssertEqual(PhotoSelectionNavigator.toggledSelection(["a"], targetID: "a"), Set<String>())
    }

    func testKeyboardShortcutDocumentationCoversRequiredActions() {
        let keys = KeyboardShortcutDocumentation.rows.map(\.keys)
        let joined = keys.joined(separator: " | ")
        for expected in ["Space", "Shift+1", "Shift+0", "⌘S", "⌘⇧R", "Return"] {
            XCTAssertTrue(joined.contains(expected), "missing documented shortcut: \(expected)")
        }
        XCTAssertEqual(Set(keys).count, keys.count, "documented shortcut keys must be unique")
    }

    func testQueueFlagUpdatesSetAndClearExplictly() async throws {
        let store = try CatalogStore(url: tempRoot.appendingPathComponent("catalog-flag.sqlite3"))
        let volumeID = try await store.registerVolume(VolumeCandidate(volumeUUID: "flag-vol", name: "FlagVol", rootPath: tempRoot.path))
        let folderID = try await store.folderID(volumeID: volumeID, relativePath: "flags")
        let assetID = "flag-asset"
        _ = try await store.upsertAsset(AssetRecord(
            id: assetID, volumeID: volumeID, folderID: folderID,
            relativePath: "flags/FLAG.jpg", filename: "FLAG.jpg", fileExtension: "jpg",
            kind: .jpeg, fileSize: 100, mtimeNS: 1, fingerprintSHA256: "h-flag"
        ))
        let setCount = try await store.queueFlagUpdates(assetIDs: [assetID], flag: .reject)
        XCTAssertEqual(setCount, 1)
        let rejected = try await store.asset(id: assetID)
        XCTAssertEqual(rejected?.flag, ImageFlag.reject)
        let clearCount = try await store.queueFlagUpdates(assetIDs: [assetID], flag: nil)
        XCTAssertEqual(clearCount, 1)
        let cleared = try await store.asset(id: assetID)
        XCTAssertNil(cleared?.flag)
        let pending = try await store.pendingMetadataWrites()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.assetID, assetID)
        XCTAssertNil(pending.first?.metadata.flag)
    }

    // MARK: - Adjustments schema v2 / Refine pipeline (P1, P2)

    func testAdjustmentsSchemaV2DecodesV1JSONTolerantly() throws {
        // Payload as written by PHOTO 1.2.x (schemaVersion 1, brightness slider).
        let v1 = """
        {"schemaVersion":1,"engine":"apple-ciraw","exposure":0.5,"temperature":5200,"tint":10,\
        "brightness":0.15,"contrast":1.2,"saturation":0.8,"sharpness":0.3,\
        "luminanceNoiseReduction":0.2,"colorNoiseReduction":0.1}
        """
        let decoded = try JSONDecoder().decode(Adjustments.self, from: Data(v1.utf8))
        XCTAssertEqual(decoded.schemaVersion, 2, "v1 payloads migrate to schema v2 on decode")
        XCTAssertEqual(decoded.exposure, 0.5)
        XCTAssertEqual(decoded.temperature, 5200)
        XCTAssertEqual(decoded.tint, 10)
        XCTAssertEqual(decoded.brightness, 0.15, "legacy brightness is retained so v1 adjustments render unchanged")
        XCTAssertEqual(decoded.contrast, 1.2)
        XCTAssertEqual(decoded.saturation, 0.8)
        XCTAssertEqual(decoded.highlights, 0)
        XCTAssertEqual(decoded.shadows, 0)
        XCTAssertEqual(decoded.whites, 0)
        XCTAssertEqual(decoded.blacks, 0)
        XCTAssertEqual(decoded.straightenDegrees, 0)
        XCTAssertEqual(decoded.cropWidth, 1)
        XCTAssertEqual(decoded.cropHeight, 1)
        XCTAssertTrue(decoded.cropLockAspect)
        XCTAssertFalse(decoded.isDefault, "retained legacy brightness must keep the adjustment non-default")
        XCTAssertTrue(Adjustments().isDefault)
    }

    func testAdjustmentsV2RoundTripAndCropRectMath() throws {
        var adjustments = Adjustments()
        adjustments.exposure = -1.25
        adjustments.highlights = 0.5
        adjustments.shadows = -0.25
        adjustments.whites = 0.75
        adjustments.blacks = -0.5
        adjustments.straightenDegrees = -7.5
        adjustments.cropWidth = 0.6
        adjustments.cropLockAspect = true
        let encoded = try JSONEncoder().encode(adjustments)
        XCTAssertEqual(try JSONDecoder().decode(Adjustments.self, from: encoded), adjustments)

        // 3:2 frame, width 0.6 with the lock on → height 0.6 (equal
        // fractions preserve the pixel aspect), centred.
        let locked = adjustments.normalizedCropRect(frameAspect: 1.5)
        XCTAssertEqual(locked.width, 0.6, accuracy: 1e-9)
        XCTAssertEqual(locked.height, 0.6, accuracy: 1e-9)
        XCTAssertEqual(locked.x, 0.2, accuracy: 1e-9)
        XCTAssertEqual(locked.y, 0.2, accuracy: 1e-9)

        // Straightened canvas: fractions apply to the rotated bounding
        // box (aspect 1.32) while the lock still targets the camera
        // aspect (1.5): height fraction = 0.6 * 1.32 / 1.5 = 0.528.
        let rotated = adjustments.normalizedCropRect(canvasAspect: 1.32, targetAspect: 1.5)
        XCTAssertEqual(rotated.width, 0.6, accuracy: 1e-9)
        XCTAssertEqual(rotated.height, 0.528, accuracy: 1e-9)
        XCTAssertEqual(rotated.x, 0.2, accuracy: 1e-9)
        XCTAssertEqual(rotated.y, 0.236, accuracy: 1e-9)

        // Full frame + lock must stay full on any canvas: straightening
        // alone never crops (the v1.3 bug this fixes).
        var straightenOnly = Adjustments()
        straightenOnly.straightenDegrees = 10
        let full = straightenOnly.normalizedCropRect(canvasAspect: 1.32, targetAspect: 1.5)
        XCTAssertEqual(full.width, 1, accuracy: 1e-9)
        XCTAssertEqual(full.height, 1, accuracy: 1e-9)
        XCTAssertTrue(straightenOnly.isFullCrop)
        straightenOnly.resetGeometry()
        XCTAssertEqual(straightenOnly.straightenDegrees, 0)
        XCTAssertTrue(straightenOnly.isDefault)

        // Unlocked crop is independent; centres clamp inside the frame.
        var free = Adjustments()
        free.cropLockAspect = false
        free.cropWidth = 0.5
        free.cropHeight = 0.25
        free.cropCenterX = 0
        free.cropCenterY = 1
        let rect = free.normalizedCropRect(frameAspect: 1.5)
        XCTAssertEqual(rect.width, 0.5, accuracy: 1e-9)
        XCTAssertEqual(rect.height, 0.25, accuracy: 1e-9)
        XCTAssertEqual(rect.x, 0, accuracy: 1e-9)
        XCTAssertEqual(rect.y, 0.75, accuracy: 1e-9)
    }

    func testRefineLightControlsChangePixels() throws {
        let file = tempRoot.appendingPathComponent("light.jpg")
        try writeJPEG(url: file, width: 96, height: 64)
        let before = try FileFingerprint.sha256Hex(url: file)

        func rendered(_ mutate: (inout Adjustments) -> Void) throws -> Data {
            var adjustments = Adjustments()
            mutate(&adjustments)
            let image = try XCTUnwrap(RefineService.render(url: file, adjustments: adjustments, maxDimension: 96))
            return try XCTUnwrap(ExportService.jpegData(image: image, quality: 0.92))
        }

        let base = try rendered { _ in }
        XCTAssertNotEqual(try rendered { $0.highlights = 1 }, base)
        XCTAssertNotEqual(try rendered { $0.highlights = -1 }, base)
        XCTAssertNotEqual(try rendered { $0.shadows = 1 }, base)
        XCTAssertNotEqual(try rendered { $0.shadows = -1 }, base)
        XCTAssertNotEqual(try rendered { $0.whites = 1 }, base)
        XCTAssertNotEqual(try rendered { $0.whites = -1 }, base)
        XCTAssertNotEqual(try rendered { $0.blacks = 1 }, base)
        XCTAssertNotEqual(try rendered { $0.blacks = -1 }, base)
        XCTAssertEqual(try FileFingerprint.sha256Hex(url: file), before, "Refine must never modify the original")
    }

    func testRefineGeometryCropAndStraighten() throws {
        let file = tempRoot.appendingPathComponent("geometry.jpg")
        try writeJPEG(url: file, width: 96, height: 64)

        var cropped = Adjustments()
        cropped.cropLockAspect = false
        cropped.cropWidth = 0.5
        cropped.cropHeight = 0.5
        let cropImage = try XCTUnwrap(RefineService.render(url: file, adjustments: cropped))
        XCTAssertEqual(cropImage.width, 48)
        XCTAssertEqual(cropImage.height, 32)

        var straightened = Adjustments()
        straightened.straightenDegrees = 10
        let straightImage = try XCTUnwrap(RefineService.render(url: file, adjustments: straightened))
        XCTAssertGreaterThan(straightImage.width, 96, "rotating a landscape frame must grow the extent")
        XCTAssertGreaterThan(straightImage.height, 64, "straightening alone must not crop the frame height")

        // Preview renders run at preview size end-to-end.
        let preview = try XCTUnwrap(RefineService.render(url: file, adjustments: straightened, maxDimension: 48))
        XCTAssertLessThanOrEqual(max(preview.width, preview.height), 48)

        // Straighten + explicit locked crop: output keeps the camera
        // 3:2 aspect even though fractions apply to the rotated canvas.
        // (Run at 480px: at 96px, fractional-extent rounding alone
        // shifts the aspect by ~0.045.)
        let lockedFile = tempRoot.appendingPathComponent("geometry-locked.jpg")
        try writeJPEG(url: lockedFile, width: 480, height: 320)
        var straightCropped = Adjustments()
        straightCropped.straightenDegrees = 10
        straightCropped.cropWidth = 0.6
        straightCropped.cropLockAspect = true
        let lockedImage = try XCTUnwrap(RefineService.render(url: lockedFile, adjustments: straightCropped))
        let lockedAspect = Double(lockedImage.width) / Double(lockedImage.height)
        XCTAssertEqual(lockedAspect, 1.5, accuracy: 0.01)
        XCTAssertNotEqual(
            ExportService.jpegData(image: straightImage, quality: 0.92),
            ExportService.jpegData(image: try XCTUnwrap(RefineService.render(url: file, adjustments: Adjustments())), quality: 0.92)
        )
    }

    func testLoupeZoomModeScales() {
        // 4416x2944 embedded preview in a 1208x800 viewport.
        let fit = LoupeZoomMode.fit.baseScale(imageWidth: 4416, imageHeight: 2944, containerWidth: 1208, containerHeight: 800)
        XCTAssertEqual(fit, 800.0 / 2944.0, accuracy: 1e-9, "Fit is height-constrained in this wider-than-image viewport")
        XCTAssertEqual(LoupeZoomMode.actual.baseScale(imageWidth: 4416, imageHeight: 2944, containerWidth: 1208, containerHeight: 800), 1, accuracy: 1e-9, "Actual is 1:1 pixels")
        let fill = LoupeZoomMode.fill.baseScale(imageWidth: 4416, imageHeight: 2944, containerWidth: 1208, containerHeight: 800)
        XCTAssertEqual(fill, 1208.0 / 4416.0, accuracy: 1e-9, "Fill is width-constrained here")
        let fitSize = LoupeZoomMode.fit.displaySize(imageWidth: 4416, imageHeight: 2944, containerWidth: 1208, containerHeight: 800, manualScale: 1)
        XCTAssertEqual(fitSize.width, 1200, accuracy: 1e-6)
        XCTAssertEqual(fitSize.height, 800, accuracy: 1e-6)
        let actualSize = LoupeZoomMode.actual.displaySize(imageWidth: 4416, imageHeight: 2944, containerWidth: 1208, containerHeight: 800, manualScale: 2)
        XCTAssertEqual(actualSize.width, 8832, accuracy: 1e-6, "manual multiplier rides on the mode base")
    }

    func testFullSizeJPEG100PresetAndExactSearch() throws {
        let preset = try XCTUnwrap(ExportPreset.seedPresets.first { $0.id == "full-size-jpeg-100" })
        XCTAssertTrue(preset.isFullSizeJPEG100)
        XCTAssertNil(preset.maxBytes)
        XCTAssertNil(preset.maxDimension)
        XCTAssertEqual(preset.qualityFloor, 1.0, accuracy: 1e-9)
        XCTAssertFalse(try XCTUnwrap(ExportPreset.seedPresets.first { $0.id == "archive-jpeg" }).isFullSizeJPEG100)

        var calls: [(Double, Double)] = []
        let outcome = ExportService.findJPEG(maxBytes: nil, qualityFloor: 1.0, encode: { quality, scale in
            calls.append((quality, scale))
            return Data(count: 1234)
        })
        XCTAssertEqual(calls.count, 1, "JPEG 100% encodes exactly once")
        XCTAssertEqual(calls.first?.0 ?? 0, 1.0, accuracy: 1e-9)
        XCTAssertEqual(calls.first?.1 ?? 0, 1.0, accuracy: 1e-9)
        XCTAssertEqual(outcome?.quality ?? 0, 1.0, accuracy: 1e-9)
        XCTAssertEqual(outcome?.compliant, true)

        let capped = ExportService.findJPEG(maxBytes: 100, qualityFloor: 1.0, encode: { _, _ in Data(count: 1234) })
        XCTAssertEqual(capped?.compliant, false, "an exact-100 encode over a byte cap is honestly non-compliant")
        XCTAssertEqual(capped?.quality ?? 0, 1.0, accuracy: 1e-9)
    }

    // MARK: - Real RAF fixtures (P4 gate, docs/fixtures/xh2s-raf.md)

    /// The owner's real-camera RAF corpus. Photographs are never
    /// committed and CI never has them, so these tests skip there; on a
    /// machine with the fixtures in place they are the D-RAW-1 harness.
    private func realRAFFixtures() throws -> [URL] {
        var directories: [URL] = []
        if let env = ProcessInfo.processInfo.environment["PHOTO_FIXTURES_DIR"], !env.isEmpty {
            directories.append(URL(fileURLWithPath: env, isDirectory: true))
        }
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        directories.append(testsDirectory.deletingLastPathComponent().appendingPathComponent("PHOTO-fixtures"))
        for directory in directories {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { continue }
            let urls = names
                .filter { $0.lowercased().hasSuffix(".raf") }
                .sorted()
                .map { directory.appendingPathComponent($0) }
            if !urls.isEmpty { return urls }
        }
        throw XCTSkip("Real RAF fixtures not present — see docs/fixtures/xh2s-raf.md")
    }

    func testRealXHSRAFEmbeddedPreviewsAndMetadata() throws {
        for url in try realRAFFixtures() {
            let before = try FileFingerprint.sha256Hex(url: url)
            let metadata = BrowsePipeline.readImageMetadata(url: url)
            XCTAssertEqual(metadata.make?.uppercased(), "FUJIFILM", url.path)
            XCTAssertEqual(metadata.model, "X-H2S", url.path)
            XCTAssertEqual(metadata.orientation, 1, url.path)
            XCTAssertGreaterThan(metadata.width ?? 0, 0, url.path)
            XCTAssertGreaterThan(metadata.height ?? 0, 0, url.path)

            DecodeCounter.shared.reset()
            let thumb = try XCTUnwrap(BrowsePipeline.embeddedPreview(url: url, maxPixelSize: 320), url.path)
            let preview = try XCTUnwrap(BrowsePipeline.embeddedPreview(url: url, maxPixelSize: 1600), url.path)
            XCTAssertLessThanOrEqual(max(thumb.width, thumb.height), 320, url.path)
            XCTAssertLessThanOrEqual(max(preview.width, preview.height), 1600, url.path)
            XCTAssertEqual(DecodeCounter.shared.value, 0, "browsing a RAW must never full-decode: \(url.path)")
            XCTAssertEqual(try FileFingerprint.sha256Hex(url: url), before, "reads must not modify the original")
        }
    }

    func testRealXHSRAFRefineDecodeAndSidecar() throws {
        let fixtures = try realRAFFixtures()
        let source = try XCTUnwrap(fixtures.first)
        // Work on a copy: the gate must never write to the corpus files.
        let copy = tempRoot.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: copy)
        let before = try FileFingerprint.sha256Hex(url: copy)

        DecodeCounter.shared.reset()
        let base = try XCTUnwrap(RefineService.render(url: copy, adjustments: Adjustments(), maxDimension: 1600))
        XCTAssertGreaterThanOrEqual(DecodeCounter.shared.value, 1, "Refine is the one place a full decode may happen")
        XCTAssertLessThanOrEqual(max(base.width, base.height), 1600)

        var brighter = Adjustments()
        brighter.exposure = 1
        brighter.highlights = 0.5
        let exposed = try XCTUnwrap(RefineService.render(url: copy, adjustments: brighter, maxDimension: 1600))
        XCTAssertNotEqual(
            ExportService.jpegData(image: base, quality: 0.9),
            ExportService.jpegData(image: exposed, quality: 0.9)
        )
        XCTAssertEqual(try FileFingerprint.sha256Hex(url: copy), before, "Refine rendering must not touch the original")

        let metadata = PhotoMetadata(caption: "Gate probe — X-H2S fixture", rating: 4, colourLabel: .red)
        _ = try MetadataService.writeSidecar(
            metadata: metadata,
            for: copy,
            backupDirectory: tempRoot.appendingPathComponent("backups", isDirectory: true)
        )
        let loaded = MetadataService.loadMetadata(for: copy)
        XCTAssertEqual(loaded.caption, "Gate probe — X-H2S fixture")
        XCTAssertEqual(loaded.rating, 4)
        XCTAssertEqual(loaded.colourLabel, .red)
        XCTAssertEqual(try FileFingerprint.sha256Hex(url: copy), before, "RAW metadata lives in the sidecar; the original bytes are untouched")
    }

    // MARK: - IPTC metadata (P3, docs/20)

    private func iptcRichMetadata() -> PhotoMetadata {
        PhotoMetadata(
            caption: "IPTC probe caption",
            headline: "Probe headline",
            creator: "Probe Creator",
            copyright: "© Probe",
            keywords: ["probe", "iptc"],
            hierarchicalKeywords: ["Probe|IPTC"],
            rating: 3,
            colourLabel: .green,
            descriptionWriter: "Writer One",
            instructions: "Embargo until Friday",
            creditLine: "Probe Wire",
            source: "Probe Source",
            dateCreated: "2026-12-17T09:37:41+01:00",
            jobID: "JOB-42",
            transmissionReference: "TR-7",
            creatorJobTitle: "Staff Photographer",
            creatorEmail: "creator@example.com",
            creatorPhone: "+216 00 000 000",
            creatorWebsite: "https://example.com",
            creatorAddress: "1 Probe Street",
            creatorCity: "Tunis",
            creatorStateProvince: "Tunis Governorate",
            creatorCountry: "Tunisia",
            creatorPostalCode: "1001",
            copyrightOwners: ["Probe Creator"],
            usageTerms: "Editorial use only",
            webStatement: "https://example.com/rights",
            city: "La Goulette",
            stateProvince: "Tunis Governorate",
            country: "Tunisia",
            countryCode: "TN",
            sublocation: "Old Port",
            worldRegion: "North Africa",
            intellectualGenre: "News",
            sceneCodes: ["0101000"],
            subjectCodes: ["17001000"],
            personsShown: ["Ada Probe", "Grace Probe"],
            organisationsShown: ["Probe Org"],
            modelReleaseStatus: "Model Release on File",
            propertyReleaseStatus: "No Property Release"
        )
    }

    private func assertIPTCFieldsEqual(_ loaded: PhotoMetadata, _ expected: PhotoMetadata, file: StaticString = #filePath, line: UInt = #line) {
        func eq<T: Equatable>(_ actual: T, _ wanted: T, _ label: String) {
            XCTAssertEqual(actual, wanted, label, file: file, line: line)
        }
        eq(loaded.descriptionWriter, expected.descriptionWriter, "descriptionWriter")
        eq(loaded.instructions, expected.instructions, "instructions")
        eq(loaded.creditLine, expected.creditLine, "creditLine")
        eq(loaded.source, expected.source, "source")
        eq(loaded.dateCreated, expected.dateCreated, "dateCreated")
        eq(loaded.jobID, expected.jobID, "jobID")
        eq(loaded.transmissionReference, expected.transmissionReference, "transmissionReference")
        eq(loaded.creatorJobTitle, expected.creatorJobTitle, "creatorJobTitle")
        eq(loaded.creatorEmail, expected.creatorEmail, "creatorEmail")
        eq(loaded.creatorPhone, expected.creatorPhone, "creatorPhone")
        eq(loaded.creatorWebsite, expected.creatorWebsite, "creatorWebsite")
        eq(loaded.creatorAddress, expected.creatorAddress, "creatorAddress")
        eq(loaded.creatorCity, expected.creatorCity, "creatorCity")
        eq(loaded.creatorStateProvince, expected.creatorStateProvince, "creatorStateProvince")
        eq(loaded.creatorCountry, expected.creatorCountry, "creatorCountry")
        eq(loaded.creatorPostalCode, expected.creatorPostalCode, "creatorPostalCode")
        eq(loaded.copyrightOwners, expected.copyrightOwners, "copyrightOwners")
        eq(loaded.usageTerms, expected.usageTerms, "usageTerms")
        eq(loaded.webStatement, expected.webStatement, "webStatement")
        eq(loaded.city, expected.city, "city")
        eq(loaded.stateProvince, expected.stateProvince, "stateProvince")
        eq(loaded.country, expected.country, "country")
        eq(loaded.countryCode, expected.countryCode, "countryCode")
        eq(loaded.sublocation, expected.sublocation, "sublocation")
        eq(loaded.worldRegion, expected.worldRegion, "worldRegion")
        eq(loaded.intellectualGenre, expected.intellectualGenre, "intellectualGenre")
        eq(loaded.sceneCodes, expected.sceneCodes, "sceneCodes")
        eq(loaded.subjectCodes, expected.subjectCodes, "subjectCodes")
        eq(loaded.personsShown, expected.personsShown, "personsShown")
        eq(loaded.organisationsShown, expected.organisationsShown, "organisationsShown")
        eq(loaded.modelReleaseStatus, expected.modelReleaseStatus, "modelReleaseStatus")
        eq(loaded.propertyReleaseStatus, expected.propertyReleaseStatus, "propertyReleaseStatus")
    }

    func testIPTCMetadataSidecarRoundTripPreservesAllFieldsAndUnknowns() throws {
        let raf = tempRoot.appendingPathComponent("iptc-probe.RAF")
        try Data("not a real RAF".utf8).write(to: raf)
        // Pre-seed unknown fields from another tool; DOM surgery must carry them through.
        let seed = """
        <?xpacket begin="\u{feff}" id="W5M0MpCehiHzreSzNTczkc9"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:exif="http://ns.adobe.com/exif/1.0/" exif:PixelXDimension="4416" xmlns:custom="http://example.com/custom/" custom:KeepMe="yes"/></rdf:RDF></x:xmpmeta>
        <?xpacket end="w"?>
        """
        try Data(seed.utf8).write(to: MetadataService.sidecarURL(for: raf))

        let expected = iptcRichMetadata()
        _ = try MetadataService.writeSidecar(
            metadata: expected,
            for: raf,
            backupDirectory: tempRoot.appendingPathComponent("backups", isDirectory: true)
        )
        let packet = String(decoding: try Data(contentsOf: MetadataService.sidecarURL(for: raf)), as: UTF8.self)
        XCTAssertTrue(packet.contains("KeepMe"), "unknown fields must survive the write")
        XCTAssertTrue(packet.contains("PixelXDimension"), "unknown namespaces must survive the write")

        let loaded = MetadataService.loadMetadata(for: raf)
        assertIPTCFieldsEqual(loaded, expected)
        XCTAssertEqual(loaded.caption, expected.caption)
        XCTAssertEqual(loaded.headline, expected.headline)
        XCTAssertEqual(loaded.creator, expected.creator)
        XCTAssertEqual(loaded.copyright, expected.copyright)
        XCTAssertEqual(loaded.rating, 3)
        XCTAssertEqual(loaded.colourLabel, .green)
        XCTAssertTrue(loaded.keywords.contains("probe"))
    }

    func testIPTCMetadataEmbedsInJPEGOriginal() throws {
        let file = tempRoot.appendingPathComponent("iptc-embed.jpg")
        try writeJPEG(url: file, width: 96, height: 64)
        let expected = iptcRichMetadata()
        _ = try MetadataService.embed(
            metadata: expected,
            intoJPEGAt: file,
            backupDirectory: tempRoot.appendingPathComponent("backups", isDirectory: true)
        )
        let loaded = try MetadataService.readEmbeddedMetadata(jpegURL: file)
        assertIPTCFieldsEqual(loaded, expected)
        XCTAssertEqual(loaded.caption, expected.caption)
    }

    func testIPTCBatchPatchAppliesOnlyNonEmptyFieldsAndPersists() async throws {
        let store = try CatalogStore(url: tempRoot.appendingPathComponent("catalog-iptc.sqlite3"))
        let volumeID = try await store.registerVolume(VolumeCandidate(volumeUUID: "iptc-vol", name: "IptcVol", rootPath: tempRoot.path))
        let folderID = try await store.folderID(volumeID: volumeID, relativePath: "iptc")
        let assetID = "iptc-asset"
        _ = try await store.upsertAsset(AssetRecord(
            id: assetID, volumeID: volumeID, folderID: folderID,
            relativePath: "iptc/IPTC.jpg", filename: "IPTC.jpg", fileExtension: "jpg",
            kind: .jpeg, fileSize: 100, mtimeNS: 1, fingerprintSHA256: "h-iptc"
        ))
        try await store.replaceMetadata(assetID: assetID, metadata: PhotoMetadata(caption: "Keep me"), sourceHash: nil)

        var patch = PhotoMetadata()
        patch.city = "La Goulette"
        patch.personsShown = ["Ada Probe"]
        patch.modelReleaseStatus = "Unknown"
        let queued = try await store.queueBatchMetadata(assetIDs: [assetID], patch: patch)
        XCTAssertEqual(queued, 1)

        let merged = try await store.metadata(assetID: assetID)
        XCTAssertEqual(merged?.caption, "Keep me", "empty patch fields must not clobber existing values")
        XCTAssertEqual(merged?.city, "La Goulette")
        XCTAssertEqual(merged?.personsShown, ["Ada Probe"])
        XCTAssertEqual(merged?.modelReleaseStatus, "Unknown")

        let pending = try await store.pendingMetadataWrites()
        XCTAssertEqual(pending.first?.metadata.city, "La Goulette")
        XCTAssertEqual(pending.first?.metadata.personsShown, ["Ada Probe"])
    }
}
