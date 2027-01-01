import AppKit
import Foundation
import SwiftUI

/// Main-actor UI state bridging SwiftUI to the catalog actor and services.
/// Originals are only ever touched through MetadataService (atomic,
/// backed-up writes) and IngestService (verified copies); the catalog is
/// the source of truth for flags/picks that XMP cannot represent.
@MainActor
final class AppState: ObservableObject {
    @Published private(set) var assets: [AssetRecord] = []
    @Published private(set) var volumes: [VolumeRecord] = []
    @Published var selectedAssetID: String?
    @Published private(set) var isBusy = false
    @Published var statusMessage: String = "Ready"
    @Published var metadataDraft = PhotoMetadata()
    @Published var adjustmentsDraft = Adjustments()
    @Published private(set) var refineImageData: Data?
    @Published private(set) var relinkCandidates: [RelinkCandidateRecord] = []
    @Published private(set) var exportReport: ExportReport?
    @Published private(set) var exportPresets: [ExportPreset] = []
    @Published private(set) var cameraBodies: [CameraBodyRecord] = []
    @Published private(set) var resourcePacks: [ResourcePackRecord] = []
    @Published private(set) var catalogPath: String = ""
    @Published var integrityResult: String?
    @Published var cacheDirectoryPath: String = ""
    @Published var cacheLimitMB: Double = 2048
    @Published private(set) var cacheSizeBytes: Int64 = 0
    @Published var selectionIDs: Set<String> = []
    @Published private(set) var isExporting = false
    @Published private(set) var exportCompleted = 0
    @Published private(set) var exportTotal = 0
    @Published var exportFilenameTemplate: String = "" {
        didSet { UserDefaults.standard.set(exportFilenameTemplate, forKey: "exportFilenameTemplate") }
    }
    private let exportBox = ExportProgressBox()

    // Settings form fields.
    @Published var newBodyMake = ""
    @Published var newBodyModel = ""
    @Published var newBodyNickname = ""
    @Published var packKind = "icc"
    @Published var packSubject = ""
    @Published var packLicence = ""

    let store: CatalogStore
    let applicationSupport: URL
    private(set) var previewCache: PreviewCache
    private var thumbnailCache: [String: NSImage] = [:]

    init(catalogURL: URL? = nil) {
        let base = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? FileManager.default.temporaryDirectory
        applicationSupport = base.appendingPathComponent("PHOTO", isDirectory: true)
        try? FileManager.default.createDirectory(at: applicationSupport, withIntermediateDirectories: true)

        let url = catalogURL ?? applicationSupport.appendingPathComponent("catalog.sqlite3")
        catalogPath = url.path
        if let opened = try? CatalogStore(url: url) {
            store = opened
        } else if let fallback = try? CatalogStore(
            url: FileManager.default.temporaryDirectory.appendingPathComponent("PHOTO-fallback.sqlite3")
        ) {
            store = fallback
            catalogPath = FileManager.default.temporaryDirectory
                .appendingPathComponent("PHOTO-fallback.sqlite3").path
            statusMessage = "The Application Support catalog could not be opened; using a temporary catalog instead."
        } else {
            fatalError("PHOTO could not open a catalog database")
        }
        let defaults = UserDefaults.standard
        let resolvedCacheDirectory = defaults.string(forKey: "previewCacheDirectory")
            ?? applicationSupport.appendingPathComponent("preview-cache", isDirectory: true).path
        cacheDirectoryPath = resolvedCacheDirectory
        let storedLimit = defaults.double(forKey: "previewCacheLimitMB")
        let resolvedCacheLimit = storedLimit > 0 ? storedLimit : 2048
        cacheLimitMB = resolvedCacheLimit
        exportFilenameTemplate = defaults.string(forKey: "exportFilenameTemplate") ?? ""
        previewCache = Self.makePreviewCache(
            directory: URL(fileURLWithPath: resolvedCacheDirectory),
            limitMB: resolvedCacheLimit,
            store: store
        )
        refreshCacheSize()
        Task { await reload(); await refreshMountedVolumes(); await seedDemoCatalogIfRequested() }
    }

    /// Dev/CI only (screenshot tour): with PHOTO_DEMO_SEED=1 and
    /// PHOTO_DEMO_PHOTOS=<folder>, scan that folder into an empty catalog
    /// so captures show a populated library. Never active in normal use.
    private func seedDemoCatalogIfRequested() async {
        let env = ProcessInfo.processInfo.environment
        guard env["PHOTO_DEMO_SEED"] == "1", assets.isEmpty,
              let path = env["PHOTO_DEMO_PHOTOS"], !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        let store = self.store
        _ = try? await Task.detached {
            try await IngestService.scan(
                folderURL: folder,
                volumeRootOverride: folder.deletingLastPathComponent(),
                store: store
            )
        }.value
        await reload()
        if let first = assets.first { select(first) }
    }

    // MARK: - Derived

    var volumesByID: [String: VolumeRecord] {
        Dictionary(uniqueKeysWithValues: volumes.map { ($0.id, $0) })
    }

    var selectedAsset: AssetRecord? {
        guard let selectedAssetID else { return nil }
        return assets.first { $0.id == selectedAssetID }
    }

    func assetURL(_ asset: AssetRecord) -> URL? {
        guard let root = volumesByID[asset.volumeID]?.rootPath else { return nil }
        return URL(fileURLWithPath: root).appendingPathComponent(asset.relativePath)
    }

    func isAvailable(_ asset: AssetRecord) -> Bool {
        guard let url = assetURL(asset) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    func volumeName(for asset: AssetRecord) -> String {
        volumesByID[asset.volumeID]?.userLabel ?? volumesByID[asset.volumeID]?.name ?? "Unknown volume"
    }

    // MARK: - Thumbnails (embedded preview only; never a full decode)

    func thumbnail(for asset: AssetRecord) -> NSImage? {
        if let cached = thumbnailCache[asset.id] { return cached }
        guard let url = assetURL(asset),
              let cgImage = previewCache.image(for: asset, sourceURL: url, maxPixelSize: 320)
        else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        thumbnailCache[asset.id] = image
        return image
    }

    // MARK: - Loading

    func reload() async {
        do {
            volumes = try await store.volumes()
            assets = try await store.assets()
            selectionIDs = selectionIDs.intersection(assets.map(\.id))
            exportPresets = try await store.exportPresets()
            cameraBodies = try await store.cameraBodies()
            resourcePacks = try await store.resourcePacks()
            relinkCandidates = try await store.relinkCandidates()
            if let selectedAssetID, !assets.contains(where: { $0.id == selectedAssetID }) {
                self.selectedAssetID = nil
            }
        } catch {
            statusMessage = "Catalog reload failed: \(error.localizedDescription)"
        }
        refreshCacheSize()
    }

    /// Matches registered volumes against currently mounted ones:
    /// reconnected SSDs are recognised (moves/renames applied), unmounted
    /// volumes are flagged offline. Called at launch and on demand.
    func refreshMountedVolumes() async {
        let candidates = VolumeIdentity.mountedCandidates()
        do {
            let report = try await store.refreshVolumesFromMounted(candidates)
            volumes = try await store.volumes()
            let urls = Dictionary(uniqueKeysWithValues: assets.compactMap { asset in assetURL(asset).map { (asset.id, $0) } })
            let backups = applicationSupport.appendingPathComponent("backups", isDirectory: true)
            let flush = try? await store.flushPendingMetadataWrites(resolveURL: { urls[$0] }, backupDirectory: backups)
            await reload()
            if report.moved > 0 || report.renamed > 0 || report.offline > 0 {
                statusMessage = "Volumes refreshed: \(report.recognized) recognised, \(report.moved) moved, \(report.renamed) renamed, \(report.offline) now offline."
            }
            if let flush, flush.written > 0 {
                statusMessage += " Wrote \(flush.written) queued metadata change(s) to reconnected originals."
            }
        } catch {
            statusMessage = "Volume refresh failed: \(error.localizedDescription)"
        }
    }

    var batchAssets: [AssetRecord] { assets.filter { selectionIDs.contains($0.id) } }

    func toggleBatchSelection(_ asset: AssetRecord) {
        if selectionIDs.contains(asset.id) {
            selectionIDs.remove(asset.id)
        } else {
            selectionIDs.insert(asset.id)
        }
    }

    func clearBatchSelection() { selectionIDs.removeAll() }

    /// Applies a culling/metadata patch to the whole batch selection.
    /// The catalog is updated immediately; writes to originals happen
    /// now for online volumes and stay queued for offline ones.
    func applyBatchMetadata(_ patch: PhotoMetadata) {
        let targets = batchAssets
        guard !targets.isEmpty else {
            statusMessage = "Select photos into the batch first (right-click a thumbnail, Add to Batch)."
            return
        }
        isBusy = true
        Task {
            do {
                let queued = try await store.queueBatchMetadata(assetIDs: targets.map(\.id), patch: patch)
                let urls = Dictionary(uniqueKeysWithValues: targets.compactMap { asset in assetURL(asset).map { (asset.id, $0) } })
                let backups = applicationSupport.appendingPathComponent("backups", isDirectory: true)
                let flush = try await store.flushPendingMetadataWrites(resolveURL: { urls[$0] }, backupDirectory: backups)
                await reload()
                var message = "Batch updated: \(queued) in catalog, \(flush.written) written to originals."
                if flush.remaining > 0 {
                    message += " \(flush.remaining) queued for offline volumes; written on reconnect."
                }
                statusMessage = message
            } catch {
                statusMessage = "Batch update failed: \(error.localizedDescription)"
            }
            isBusy = false
        }
    }

    func select(_ asset: AssetRecord) {
        selectedAssetID = asset.id
        selectionIDs = [asset.id]
        refineImageData = nil
        Task {
            do {
                if let stored = try await store.metadata(assetID: asset.id) {
                    metadataDraft = stored
                } else if let url = assetURL(asset) {
                    metadataDraft = MetadataService.loadMetadata(for: url)
                } else {
                    metadataDraft = PhotoMetadata()
                }
            } catch {
                metadataDraft = PhotoMetadata()
            }
            do {
                adjustmentsDraft = try await store.adjustments(assetID: asset.id) ?? Adjustments()
            } catch {
                adjustmentsDraft = Adjustments()
            }
        }
    }

    // MARK: - Ingest

    func scanFolderInPlace() {
        guard let folder = pickFolder(prompt: "Scan Folder") else { return }
        runScan(folderURL: folder, copyDestinationRoot: nil)
    }

    func copyIngestFromCard() {
        guard let source = pickFolder(prompt: "Copy From") else { return }
        guard let destination = pickFolder(prompt: "Copy To", createDirectories: true) else { return }
        runScan(folderURL: source, copyDestinationRoot: destination)
    }

    private func runScan(folderURL: URL, copyDestinationRoot: URL?) {
        isBusy = true
        statusMessage = "Working on \(folderURL.path)…"
        let store = self.store
        Task {
            do {
                let summary = try await Task.detached {
                    try await IngestService.scan(
                        folderURL: folderURL,
                        copyDestinationRoot: copyDestinationRoot,
                        store: store
                    )
                }.value
                await reload()
                var message = copyDestinationRoot == nil
                    ? "Scanned \(summary.filesSeen) file(s); indexed \(summary.filesIndexed)."
                    : "Copied \(summary.filesCopied) file(s); verified \(summary.filesVerified) by SHA-256; indexed \(summary.filesIndexed)."
                if let firstError = summary.errors.first {
                    message += " First problem: \(firstError)"
                }
                statusMessage = message
            } catch {
                statusMessage = "Ingest failed: \(error.localizedDescription)"
            }
            isBusy = false
        }
    }

    // MARK: - Metadata

    func saveMetadataToOriginal() {
        guard let asset = selectedAsset, let url = assetURL(asset) else {
            statusMessage = "Select a photo first."
            return
        }
        guard isAvailable(asset) else {
            statusMessage = "The original for \(asset.filename) is offline; metadata can only be queued in the catalog. Reconnect its volume, then save."
            return
        }
        let metadata = metadataDraft
        let assetID = asset.id
        let backupDirectory = applicationSupport.appendingPathComponent("backups", isDirectory: true)
        isBusy = true
        Task {
            do {
                let hash = try MetadataService.applyToOriginal(
                    metadata: metadata,
                    fileURL: url,
                    backupDirectory: backupDirectory
                )
                try await store.updateAssetUserFields(
                    id: assetID,
                    rating: metadata.rating,
                    flag: metadata.flag,
                    colourLabel: metadata.colourLabel,
                    externalLabelRaw: metadata.externalLabelRaw
                )
                try await store.replaceMetadata(assetID: assetID, metadata: metadata, sourceHash: hash)
                await reload()
                statusMessage = "Metadata written to \(url.lastPathComponent) and verified (SHA-256 \(String(hash.prefix(12)))…)."
            } catch {
                statusMessage = "Metadata save failed: \(error.localizedDescription)"
            }
            isBusy = false
        }
    }

    // MARK: - Refine

    func renderRefine() {
        guard let asset = selectedAsset, let url = assetURL(asset), isAvailable(asset) else {
            statusMessage = "The selected original is offline, so it cannot be rendered."
            return
        }
        let adjustments = adjustmentsDraft
        isBusy = true
        Task {
            let data = await Task.detached { () -> Data? in
                guard let cgImage = RefineService.render(url: url, adjustments: adjustments, maxDimension: 1600) else {
                    return nil
                }
                return ExportService.jpegData(image: cgImage, quality: 0.92)
            }.value
            refineImageData = data
            statusMessage = data == nil
                ? "Refine render failed for \(asset.filename) (unsupported RAW decoder?)."
                : "Refine preview rendered from \(asset.filename)."
            isBusy = false
        }
    }

    func saveAdjustments() {
        guard let asset = selectedAsset else {
            statusMessage = "Select a photo first."
            return
        }
        let adjustments = adjustmentsDraft
        let assetID = asset.id
        Task {
            do {
                try await store.saveAdjustments(assetID: assetID, adjustments: adjustments)
                statusMessage = "Adjustments saved to the catalog for \(asset.filename)."
            } catch {
                statusMessage = "Saving adjustments failed: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Relink

    func findRelinkCandidates() {
        guard let folder = pickFolder(prompt: "Replacement Folder") else { return }
        let missing = assets.filter { !isAvailable($0) }
        guard !missing.isEmpty else {
            statusMessage = "Every catalogued original is reachable; nothing needs relinking."
            return
        }
        let byID = volumesByID
        let store = self.store
        isBusy = true
        Task {
            do {
                let root = VolumeIdentity.root(for: folder)
                let found = try await Task.detached {
                    try await RelinkService.generateCandidates(
                        assets: missing,
                        volumesByID: byID,
                        replacementFolder: folder,
                        volumeRoot: root,
                        store: store
                    )
                }.value
                await reload()
                statusMessage = "Found \(found.count) relink candidate(s) for \(missing.count) offline photo(s). Review each score before applying."
            } catch {
                statusMessage = "Relink search failed: \(error.localizedDescription)"
            }
            isBusy = false
        }
    }

    func applyRelink(_ candidate: RelinkCandidateRecord) {
        guard let asset = assets.first(where: { $0.id == candidate.assetID }) else { return }
        Task {
            do {
                _ = try await RelinkService.apply(candidate: candidate, to: asset, store: store)
                thumbnailCache.removeValue(forKey: asset.id)
                await reload()
                statusMessage = "Relinked \(asset.filename) to \(candidate.candidatePath) (evidence score \(candidate.score))."
            } catch {
                statusMessage = "Relink failed: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Export

    func cancelExport() {
        exportBox.cancel()
        statusMessage = "Cancelling export after the current image…"
    }

    func exportSelected(preset: ExportPreset, destination: URL) {
        let targets = batchAssets.isEmpty ? (selectedAsset.map { [$0] } ?? []) : batchAssets
        guard !targets.isEmpty else {
            statusMessage = "Select a photo to export."
            return
        }
        isBusy = true
        isExporting = true
        exportTotal = targets.count
        exportCompleted = 0
        exportBox.reset()
        let templateRaw = exportFilenameTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        let template = templateRaw.isEmpty ? nil : templateRaw
        Task { @MainActor in
            var items: [ExportJobItem] = []
            for asset in targets {
                let metadata: PhotoMetadata
                if asset.id == selectedAssetID {
                    metadata = metadataDraft
                } else if let stored = try? await store.metadata(assetID: asset.id) {
                    var merged = stored
                    merged.rating = asset.rating
                    merged.flag = asset.flag
                    merged.colourLabel = asset.colourLabel
                    merged.externalLabelRaw = asset.externalLabelRaw
                    metadata = merged
                } else {
                    metadata = PhotoMetadata(rating: asset.rating, flag: asset.flag, colourLabel: asset.colourLabel, externalLabelRaw: asset.externalLabelRaw)
                }
                items.append(ExportJobItem(
                    asset: asset,
                    sourceURL: assetURL(asset) ?? URL(fileURLWithPath: "/nonexistent"),
                    available: isAvailable(asset),
                    metadata: metadata,
                    adjustments: asset.id == selectedAssetID ? adjustmentsDraft : Adjustments(),
                    existingXMPPacket: nil
                ))
            }
            let box = exportBox
            let work = Task.detached {
                let report = ExportService.export(
                    items: items,
                    destination: destination,
                    preset: preset,
                    filenameTemplate: template,
                    progress: { done, _ in box.update(completed: done) },
                    isCancelled: { box.isCancelled }
                )
                box.finish()
                return report
            }
            async let reportAsync = work.value
            while !box.isFinished {
                exportCompleted = box.completed
                try? await Task.sleep(for: .milliseconds(120))
            }
            let report = await reportAsync
            exportReport = report
            let cancelledCount = report.results.filter { $0.status == "cancelled" }.count
            exportCompleted = items.count
            statusMessage = "Export finished: \(report.exportedCount) exported, \(report.failedCount) failed, \(report.blockedCount) blocked, \(cancelledCount) cancelled."
            isExporting = false
            isBusy = false
        }
    }

    // MARK: - Settings

    func checkIntegrity() {
        Task {
            integrityResult = (try? await store.integrityCheck()) ?? "unavailable"
        }
    }

    func backupCatalog() {
        Task {
            do {
                let url = try await store.backupCatalog()
                statusMessage = "Catalog backup written to \(url.path)"
            } catch {
                statusMessage = "Catalog backup failed: \(error.localizedDescription)"
            }
        }
    }

    func addCameraBody() {
        let make = newBodyMake.trimmingCharacters(in: .whitespaces)
        let model = newBodyModel.trimmingCharacters(in: .whitespaces)
        guard !make.isEmpty, !model.isEmpty else {
            statusMessage = "Camera make and model are required."
            return
        }
        let nickname = newBodyNickname.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                try await store.addCameraBody(CameraBodyRecord(
                    make: make,
                    model: model,
                    nickname: nickname.isEmpty ? nil : nickname
                ))
                newBodyMake = ""; newBodyModel = ""; newBodyNickname = ""
                await reload()
                statusMessage = "Camera body added; future scans will link matching photos to it."
            } catch {
                statusMessage = "Adding camera body failed: \(error.localizedDescription)"
            }
        }
    }

    func deleteCameraBody(_ body: CameraBodyRecord) {
        Task {
            do {
                try await store.deleteCameraBody(id: body.id)
                await reload()
                statusMessage = "Camera body removed (photos keep their EXIF make/model text)."
            } catch {
                statusMessage = "Removing camera body failed: \(error.localizedDescription)"
            }
        }
    }

    func importResourcePack() {
        guard let file = pickFile(prompt: "Import") else { return }
        let subject = packSubject.trimmingCharacters(in: .whitespaces)
        let licence = packLicence.trimmingCharacters(in: .whitespaces)
        guard !subject.isEmpty, !licence.isEmpty else {
            statusMessage = "A resource subject and a licence/source reference are required before import."
            return
        }
        let destination = applicationSupport.appendingPathComponent("ResourcePacks", isDirectory: true)
        let kind = packKind
        Task {
            do {
                let pack = try CameraSupportService.importPack(
                    sourceURL: file,
                    kind: kind,
                    subject: subject,
                    licenceRef: licence,
                    destinationDirectory: destination
                )
                try await store.addResourcePack(pack)
                await reload()
                statusMessage = "Resource pack installed and hashed (\(String((pack.sha256 ?? "").prefix(12)))…)."
            } catch {
                statusMessage = "Resource pack import failed: \(error.localizedDescription)"
            }
        }
    }

    func deleteResourcePack(_ pack: ResourcePackRecord) {
        Task {
            CameraSupportService.removePackFile(pack)
            do {
                try await store.deleteResourcePack(id: pack.id)
                await reload()
                statusMessage = "Resource pack removed."
            } catch {
                statusMessage = "Removing resource pack failed: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Preview cache administration

    private static func makePreviewCache(directory: URL, limitMB: Double, store: CatalogStore) -> PreviewCache {
        PreviewCache(
            directory: directory,
            maxBytes: limitMB > 0 ? Int64(limitMB * 1_024 * 1_024) : 0,
            onRecord: { entry in
                Task {
                    try? await store.recordCacheFile(
                        assetID: entry.assetID,
                        kind: entry.kind,
                        relativePath: entry.relativePath,
                        byteSize: entry.byteSize,
                        width: entry.width,
                        height: entry.height,
                        sourceFingerprint: entry.sourceFingerprint
                    )
                }
            },
            onEvict: { relativePath in
                Task { try? await store.removeCacheFile(relativePath: relativePath) }
            }
        )
    }

    func refreshCacheSize() {
        cacheSizeBytes = previewCache.currentSizeBytes()
    }

    func setCacheDirectory(_ url: URL) {
        guard url.path != cacheDirectoryPath else { return }
        cacheDirectoryPath = url.path
        UserDefaults.standard.set(url.path, forKey: "previewCacheDirectory")
        previewCache = Self.makePreviewCache(directory: url, limitMB: cacheLimitMB, store: store)
        thumbnailCache.removeAll()
        refreshCacheSize()
        statusMessage = "Preview cache directory changed. Files in the previous location were left untouched."
    }

    func setCacheLimitMB(_ value: Double) {
        let clamped = max(0, value)
        guard clamped != cacheLimitMB else { return }
        cacheLimitMB = clamped
        UserDefaults.standard.set(clamped, forKey: "previewCacheLimitMB")
        previewCache.maxBytes = clamped > 0 ? Int64(clamped * 1_024 * 1_024) : 0
        statusMessage = clamped == 0
            ? "Preview cache limit removed (unlimited)."
            : "Preview cache limit updated; oldest previews evict first."
    }

    func clearPreviewCache() {
        previewCache.clearAll()
        Task { try? await store.clearCacheFiles() }
        thumbnailCache.removeAll()
        refreshCacheSize()
        statusMessage = "Preview cache cleared."
    }

    // MARK: - Panels

    func pickFolder(prompt: String, createDirectories: Bool = false) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = createDirectories
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        panel.message = "Choose a folder"
        return panel.runModal() == .OK ? panel.url : nil
    }

    func pickFile(prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        panel.message = "Choose a resource file (ICC, DCP, JSON, XMP or TXT)"
        return panel.runModal() == .OK ? panel.url : nil
    }
}
