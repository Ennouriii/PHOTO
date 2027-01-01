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
    /// The metadata as last loaded from catalog/file — the Metadata UI
    /// compares the draft against this to mark modified fields.
    @Published private(set) var metadataBaseline = PhotoMetadata()
    @Published var adjustmentsDraft = Adjustments()
    /// Live Refine preview, rendered from the draft adjustments through
    /// `RefineService` (shared GPU context, no JPEG round-trip).
    @Published private(set) var refineCGImage: CGImage?
    @Published private(set) var isRefineRendering = false
    /// While true, the preview renders straightened-but-uncropped and
    /// the crop overlay rectangle is shown on it.
    @Published private(set) var isCropToolActive = false
    /// Aspect of the source frame being refined (crop lock target),
    /// refreshed once per asset by the render scheduler.
    @Published private(set) var refineSourceAspect: Double = 3.0 / 2.0
    private var refineSourceAspectAssetID: String?
    private var refineRenderTask: Task<Void, Never>?
    private var refineRenderGeneration = 0
    private var refineRenderInFlight = false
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
    /// The section the user is actually looking at (mirrored from
    /// ContentView) — the keyboard layer routes by it.
    @Published private(set) var currentSection: WorkflowSection = .browse
    /// IDs currently displayed (search-filtered), in display order.
    @Published private(set) var visibleAssetIDs: [String] = []
    /// Range-selection anchor photo. Focus (`selectedAssetID`) and the
    /// batch (`selectionIDs`) are deliberately separate concepts.
    @Published private(set) var selectionAnchorID: String?
    @Published private(set) var isLoupePresented = false
    /// Loupe base fit mode (Fit / actual 100% / Fill); Space always opens
    /// in Fit so the whole frame is visible first.
    @Published private(set) var loupeZoomMode: LoupeZoomMode = .fit
    /// Manual zoom multiplier on top of `loupeZoomMode`'s base scale
    /// (⌘+/⌘−). 1 = the mode's exact scale.
    @Published private(set) var loupeZoomScale: Double = 1
    @Published private(set) var refineZoomScale: Double = 1
    @Published var browseGridColumnCount: Int = 4
    @Published var isKeyboardShortcutsPresented = false
    @Published private(set) var isExporting = false
    @Published private(set) var exportCompleted = 0
    @Published private(set) var exportTotal = 0
    @Published var exportFilenameTemplate: String = "" {
        didSet { UserDefaults.standard.set(exportFilenameTemplate, forKey: "exportFilenameTemplate") }
    }
    private let exportBox = ExportProgressBox()
    @Published var pendingSection: WorkflowSection?
    @Published private(set) var importSources: [ImportSourceVolume] = []
    @Published var selectedImportSourceRoot: String?
    @Published var importMode: ImportMode = .copyToLibrary {
        didSet { UserDefaults.standard.set(importMode.rawValue, forKey: "importMode") }
    }
    @Published var importDestinationPath: String = "" {
        didSet { UserDefaults.standard.set(importDestinationPath, forKey: "importDestinationPath") }
    }
    @Published private(set) var importDestinationHistory: [String] = []
    @Published var importOrganizeKind: ImportOrganizeKind = .byDate {
        didSet { UserDefaults.standard.set(importOrganizeKind.rawValue, forKey: "importOrganizeKind") }
    }
    @Published var importSubfolderName: String = "" {
        didSet { UserDefaults.standard.set(importSubfolderName, forKey: "importSubfolderName") }
    }
    @Published var goToCullAfterImport = true
    @Published private(set) var isImportReview = false
    @Published private(set) var importCandidates: [ImportCandidate] = []
    @Published var importSelectedIDs: Set<String> = []
    @Published var importFileTypeFilter: ImportFileTypeFilter = .all
    @Published private(set) var importSourceLabel: String = ""
    @Published private(set) var isImporting = false
    @Published private(set) var importCompleted = 0
    @Published private(set) var importTotal = 0
    @Published private(set) var recentCatalogPaths: [String] = []
    private let importBox = ExportProgressBox()
    private var importThumbnailCache: [String: NSImage] = [:]
    private var lastImportSourceRootPath: String?

    // Settings form fields.
    @Published var newBodyMake = ""
    @Published var newBodyModel = ""
    @Published var newBodyNickname = ""
    @Published var packKind = "icc"
    @Published var packSubject = ""
    @Published var packLicence = ""

    var store: CatalogStore
    let applicationSupport: URL
    private(set) var previewCache: PreviewCache
    private var thumbnailCache: [String: NSImage] = [:]
    private var largePreviewCache: [String: NSImage] = [:]
    private var heldShortcutKeys: Set<String> = []

    init(catalogURL: URL? = nil) {
        let base = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? FileManager.default.temporaryDirectory
        applicationSupport = base.appendingPathComponent("PHOTO", isDirectory: true)
        try? FileManager.default.createDirectory(at: applicationSupport, withIntermediateDirectories: true)

        let storedCatalogPath = UserDefaults.standard.string(forKey: "currentCatalogPath")
        let url = catalogURL
            ?? storedCatalogPath.flatMap { FileManager.default.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil }
            ?? applicationSupport.appendingPathComponent("catalog.sqlite3")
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
        importDestinationPath = defaults.string(forKey: "importDestinationPath") ?? ""
        importDestinationHistory = Self.loadStringArray(defaults, key: "importDestinationHistory")
        recentCatalogPaths = Self.loadStringArray(defaults, key: "recentCatalogPaths")
        if let modeRaw = defaults.string(forKey: "importMode"), let mode = ImportMode(rawValue: modeRaw) { importMode = mode }
        if let kindRaw = defaults.string(forKey: "importOrganizeKind"), let kind = ImportOrganizeKind(rawValue: kindRaw) { importOrganizeKind = kind }
        importSubfolderName = defaults.string(forKey: "importSubfolderName") ?? ""
        lastImportSourceRootPath = defaults.string(forKey: "lastImportSourceRootPath")
        previewCache = Self.makePreviewCache(
            directory: URL(fileURLWithPath: resolvedCacheDirectory),
            limitMB: resolvedCacheLimit,
            store: store
        )
        refreshCacheSize()
        Task { await reload(); await refreshMountedVolumes(); refreshImportSources(); await seedDemoCatalogIfRequested() }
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

    /// High-resolution preview for the loupe/inspector. Goes through the
    /// same PreviewCache, so RAW files contribute their embedded preview
    /// (never a full decode) and everything is cached on disk.
    func largePreview(for asset: AssetRecord, maxPixelSize: Int) -> NSImage? {
        let key = "\(asset.id)|\(maxPixelSize)|\(asset.fileSize)|\(asset.mtimeNS)"
        if let cached = largePreviewCache[key] { return cached }
        guard let url = assetURL(asset),
              let cgImage = previewCache.image(for: asset, sourceURL: url, maxPixelSize: maxPixelSize)
        else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        largePreviewCache[key] = image
        return image
    }

    func loupeImage(for asset: AssetRecord, cullMode: Bool) -> NSImage? {
        // Full embedded-preview resolution (4416px on the X-H2S corpus):
        // the loupe's 100% mode is only honest at native preview pixels.
        // Still embedded-only for RAW — never a sensor decode here.
        largePreview(for: asset, maxPixelSize: 4416)
    }

    // MARK: - Keyboard workflow state (mirrored from ContentView)

    func setCurrentSection(_ section: WorkflowSection) {
        if currentSection != section { currentSection = section }
        if section != .browse && section != .cull { closeLoupe() }
    }

    func setVisibleAssets(_ visibleAssets: [AssetRecord]) {
        let ids = visibleAssets.map(\.id)
        if ids != visibleAssetIDs { visibleAssetIDs = ids }
        if let selectedAssetID, ids.contains(selectedAssetID) {
            if selectionAnchorID == nil || !ids.contains(selectionAnchorID ?? "") {
                selectionAnchorID = selectedAssetID
            }
        } else {
            selectionAnchorID = ids.first
        }
    }

    func setBrowseGridColumnCount(_ count: Int) {
        let clamped = max(1, count)
        if browseGridColumnCount != clamped { browseGridColumnCount = clamped }
    }

    func toggleLoupe() {
        guard currentSection == .browse || currentSection == .cull, selectedAsset != nil else { return }
        isLoupePresented.toggle()
        loupeZoomMode = .fit
        loupeZoomScale = 1
        statusMessage = isLoupePresented
            ? "Loupe: arrow keys move, Space returns to the contact sheet."
            : "Contact sheet."
    }

    func closeLoupe() {
        if isLoupePresented {
            isLoupePresented = false
            loupeZoomScale = 1
        }
    }

    func setLoupeZoomMode(_ mode: LoupeZoomMode) {
        loupeZoomMode = mode
        loupeZoomScale = 1
    }

    func zoomLoupe(by factor: Double) {
        loupeZoomScale = min(8, max(0.1, loupeZoomScale * factor))
    }

    /// ⌘0: back to Fit at multiplier 1.
    func resetLoupeZoom() {
        loupeZoomMode = .fit
        loupeZoomScale = 1
    }

    func toggleLoupeActualSize() {
        setLoupeZoomMode(loupeZoomMode == .actual ? .fit : .actual)
    }

    func zoomRefine(by factor: Double) {
        refineZoomScale = min(8, max(0.25, refineZoomScale * factor))
    }

    func resetRefineZoom() { refineZoomScale = 1 }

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
        selectionIDs = PhotoSelectionNavigator.toggledSelection(selectionIDs, targetID: asset.id)
        selectionAnchorID = asset.id
    }

    func clearBatchSelection() { selectionIDs.removeAll() }

    /// Applies a culling/metadata patch to the whole batch selection.
    /// The catalog is updated immediately; writes to originals happen
    /// now for online volumes and stay queued for offline ones.
    func applyBatchMetadata(_ patch: PhotoMetadata) {
        applyMetadataPatch(patch, to: batchAssets)
    }

    /// Applies a culling/metadata patch to explicit targets. The catalog
    /// is updated immediately; writes to originals happen now for online
    /// volumes and stay queued for offline ones.
    func applyMetadataPatch(_ patch: PhotoMetadata, to targets: [AssetRecord]) {
        guard !targets.isEmpty else {
            statusMessage = "Select at least one photo first (X or right-click → Add to Batch)."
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
                if let selectedID = selectedAssetID, targets.contains(where: { $0.id == selectedID }), let asset = selectedAsset {
                    await refreshMetadataDraft(for: asset)
                }
                var message = "\(queued) photo(s) updated in catalog, \(flush.written) written to originals."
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

    /// Rating/flag shortcuts apply to the batch when the focused photo is
    /// in it, otherwise to the focused photo alone (Lightroom convention).
    private var cullTargets: [AssetRecord] {
        guard let selectedAsset else { return [] }
        return selectionIDs.contains(selectedAsset.id) ? batchAssets : [selectedAsset]
    }

    func setRatingImmediately(_ rating: Int?) {
        guard selectedAsset != nil else {
            statusMessage = "Select a photo first."
            return
        }
        metadataDraft.rating = rating
        applyMetadataPatch(PhotoMetadata(rating: rating ?? 0), to: cullTargets)
    }

    func setFlagImmediately(_ flag: ImageFlag?) {
        let targets = cullTargets
        guard !targets.isEmpty else {
            statusMessage = "Select a photo first."
            return
        }
        if let selectedID = selectedAssetID, targets.contains(where: { $0.id == selectedID }) {
            metadataDraft.flag = flag
        }
        isBusy = true
        Task {
            do {
                let queued = try await store.queueFlagUpdates(assetIDs: targets.map(\.id), flag: flag)
                let urls = Dictionary(uniqueKeysWithValues: targets.compactMap { asset in assetURL(asset).map { (asset.id, $0) } })
                let backups = applicationSupport.appendingPathComponent("backups", isDirectory: true)
                let flush = try await store.flushPendingMetadataWrites(resolveURL: { urls[$0] }, backupDirectory: backups)
                await reload()
                if let selectedID = selectedAssetID, targets.contains(where: { $0.id == selectedID }), let asset = selectedAsset {
                    await refreshMetadataDraft(for: asset)
                }
                statusMessage = flag == nil
                    ? "Flag cleared on \(queued) photo(s); \(flush.written) written to originals."
                    : "\(flag == .pick ? "Pick" : "Reject") set on \(queued) photo(s); \(flush.written) written to originals."
            } catch {
                statusMessage = "Flag update failed: \(error.localizedDescription)"
            }
            isBusy = false
        }
    }

    func toggleFocusedFlag(_ flag: ImageFlag) {
        guard let selectedAsset else {
            statusMessage = "Select a photo first."
            return
        }
        setFlagImmediately(selectedAsset.flag == flag ? nil : flag)
    }

    func toggleFocusedBatchSelection() {
        guard let asset = selectedAsset else {
            statusMessage = "Select a photo first (arrow keys move between photos)."
            return
        }
        selectionIDs = PhotoSelectionNavigator.toggledSelection(selectionIDs, targetID: asset.id)
        selectionAnchorID = asset.id
        statusMessage = selectionIDs.contains(asset.id)
            ? "\(asset.filename) added to batch (\(selectionIDs.count))."
            : "\(asset.filename) removed from batch (\(selectionIDs.count))."
    }

    // MARK: - Focus, navigation and drafts

    private func refreshMetadataDraft(for asset: AssetRecord) async {
        var draft: PhotoMetadata?
        do {
            draft = try await store.metadata(assetID: asset.id)
        } catch {
            draft = nil
        }
        if draft == nil, let url = assetURL(asset) {
            draft = MetadataService.loadMetadata(for: url)
        }
        var resolved = draft ?? PhotoMetadata()
        // The asset row is the source of truth for user fields that the
        // metadata_cache table does not carry.
        resolved.rating = asset.rating
        resolved.flag = asset.flag
        resolved.colourLabel = asset.colourLabel
        resolved.externalLabelRaw = asset.externalLabelRaw
        metadataDraft = resolved
        metadataBaseline = resolved
    }

    private func showAsset(_ asset: AssetRecord) {
        selectedAssetID = asset.id
        refineCGImage = nil
        isCropToolActive = false
        refineSourceAspectAssetID = nil
        loupeZoomScale = 1
        refineZoomScale = 1
        Task {
            await refreshMetadataDraft(for: asset)
            do {
                adjustmentsDraft = try await store.adjustments(assetID: asset.id) ?? Adjustments()
            } catch {
                adjustmentsDraft = Adjustments()
            }
            if currentSection == .refine {
                scheduleRefineRender()
            }
        }
    }

    func select(_ asset: AssetRecord) {
        selectionIDs = [asset.id]
        selectionAnchorID = asset.id
        showAsset(asset)
    }

    /// Mouse selection with standard macOS modifiers: ⌘ toggles the
    /// clicked photo in the batch, ⇧ selects the range from the anchor.
    func selectAsset(_ asset: AssetRecord, toggle: Bool = false, extend: Bool = false) {
        if toggle {
            selectedAssetID = asset.id
            selectionIDs = PhotoSelectionNavigator.toggledSelection(selectionIDs, targetID: asset.id)
            selectionAnchorID = asset.id
            showAsset(asset)
            return
        }
        if extend {
            let ids = visibleAssetIDs.isEmpty ? assets.map(\.id) : visibleAssetIDs
            let nav = PhotoSelectionNavigator.navigationSelection(
                visibleIDs: ids,
                currentID: selectedAssetID,
                targetID: asset.id,
                extendSelection: true,
                existingSelection: selectionIDs,
                anchorID: selectionAnchorID
            )
            selectionIDs = nav.selection
            selectionAnchorID = nav.anchorID
            showAsset(asset)
            return
        }
        select(asset)
    }

    func movePhotoSelection(by offset: Int, extendSelection: Bool) {
        navigatePhoto(by: offset, extendSelection: extendSelection)
    }

    func movePhotoSelectionByRows(_ rows: Int, extendSelection: Bool) {
        navigatePhoto(by: rows * max(1, browseGridColumnCount), extendSelection: extendSelection)
    }

    private func navigatePhoto(by offset: Int, extendSelection: Bool) {
        let byID = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0) })
        var ids = visibleAssetIDs.filter { byID[$0] != nil }
        if ids.isEmpty { ids = assets.map(\.id) }
        guard !ids.isEmpty else { return }
        let currentIndex = selectedAssetID.flatMap { ids.firstIndex(of: $0) }
        guard let targetIndex = PhotoSelectionNavigator.targetIndex(currentIndex: currentIndex, offset: offset, count: ids.count),
              let target = byID[ids[targetIndex]] else { return }
        let nav = PhotoSelectionNavigator.navigationSelection(
            visibleIDs: ids,
            currentID: selectedAssetID,
            targetID: target.id,
            extendSelection: extendSelection,
            existingSelection: selectionIDs,
            anchorID: selectionAnchorID
        )
        selectionIDs = nav.selection
        selectionAnchorID = nav.anchorID
        showAsset(target)
    }

    // MARK: - Keyboard shortcuts (central monitor)

    private func keyboardResponderFlags() -> (isTextEditing: Bool, preservesControlArrows: Bool, isButton: Bool) {
        guard let responder = NSApp.keyWindow?.firstResponder else { return (false, false, false) }
        let isTextEditing = responder is NSTextView || (responder as? NSTextField)?.isEditable == true
        let preservesControlArrows = responder is NSSlider || responder is NSStepper
        return (isTextEditing, preservesControlArrows, responder is NSButton)
    }

    /// SwiftUI's KeyPress exposes a KeyEquivalent, not an NSEvent key
    /// code. Map it back to the ANSI codes the pure translator uses.
    private func shortcutInput(from press: KeyPress) -> ShortcutKeyEvent {
        let modifiers = ShortcutModifiers(
            shift: press.modifiers.contains(.shift),
            command: press.modifiers.contains(.command),
            control: press.modifiers.contains(.control),
            option: press.modifiers.contains(.option)
        )
        func event(_ code: UInt16, _ characters: String) -> ShortcutKeyEvent {
            ShortcutKeyEvent(keyCode: code, characters: characters, modifiers: modifiers)
        }
        if press.key == .leftArrow { return event(123, press.characters) }
        if press.key == .rightArrow { return event(124, press.characters) }
        if press.key == .upArrow { return event(126, press.characters) }
        if press.key == .downArrow { return event(125, press.characters) }
        if press.key == .space { return event(49, " ") }
        if press.key == .return { return event(36, press.characters) }
        if press.key == .escape { return event(53, press.characters) }

        // Command combos can deliver control characters; drop them and
        // fall back to the key's description for plain characters.
        var text = String(press.characters.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 })
        if text.isEmpty { text = String(describing: press.key) }
        if let first = text.first {
            switch first {
            case "1", "!": return event(18, text)
            case "2", "@": return event(19, text)
            case "3", "#": return event(20, text)
            case "4", "$": return event(21, text)
            case "5", "%": return event(23, text)
            case "0", ")": return event(29, text)
            default: break
            }
        }
        if let first = text.lowercased().first {
            switch first {
            case "s": return event(1, text)
            case "e": return event(14, text)
            case "r": return event(15, text)
            case "x": return event(7, text)
            case "p": return event(35, text)
            default: break
            }
        }
        return event(0, text)
    }

    func handleKeyPress(_ press: KeyPress, phase: KeyPress.Phases) -> Bool {
        let flags = keyboardResponderFlags()
        // A focused AppKit button keeps its native Space/Return activation.
        if flags.isButton, press.key == .space || press.key == .return {
            return false
        }
        let context = ShortcutContext(
            section: currentSection,
            isTextEditing: flags.isTextEditing,
            hasSelectedAsset: selectedAsset != nil,
            isLoupePresented: isLoupePresented,
            isImportReview: isImportReview,
            preservesControlArrows: flags.preservesControlArrows
        )
        let input = shortcutInput(from: press)
        let identity = "\(input.keyCode)|\(input.characters)|\(input.modifiers.shift)|\(input.modifiers.command)"
        if phase.contains(.up) {
            heldShortcutKeys.remove(identity)
            return false
        }
        let action = KeyboardShortcutTranslator.action(for: input, context: context)
        guard action != .none else { return false }

        // KeyPress has no repeat flag; track key-down/key-up phases and
        // suppress auto-repeat for discrete toggles (arrows and ratings
        // are idempotent/repeat-safe and pass through).
        let alreadyHeld = heldShortcutKeys.contains(identity)
        heldShortcutKeys.insert(identity)
        if alreadyHeld {
            switch action {
            case .toggleLoupe, .toggleBatchSelection, .openRefine, .togglePick, .toggleReject, .escape,
                 .saveRefineAdjustments, .resetRefineAdjustments, .toggleZoom:
                return true // consume auto-repeat, keep toggle state stable
            default:
                break
            }
        }

        switch action {
        case .none:
            return false
        case .previousPhoto(let extend):
            movePhotoSelection(by: -1, extendSelection: extend)
        case .nextPhoto(let extend):
            movePhotoSelection(by: 1, extendSelection: extend)
        case .previousRow(let extend):
            movePhotoSelectionByRows(-1, extendSelection: extend)
        case .nextRow(let extend):
            movePhotoSelectionByRows(1, extendSelection: extend)
        case .toggleLoupe:
            toggleLoupe()
        case .toggleZoom:
            refineZoomScale = refineZoomScale > 1 ? 1 : 2
        case .toggleBatchSelection:
            toggleFocusedBatchSelection()
        case .setRating(let rating):
            setRatingImmediately(rating)
        case .togglePick:
            toggleFocusedFlag(.pick)
        case .toggleReject:
            toggleFocusedFlag(.reject)
        case .openRefine:
            guard selectedAsset != nil else { return false }
            closeLoupe()
            pendingSection = .refine
        case .escape:
            if isLoupePresented {
                closeLoupe()
            } else {
                pendingSection = .browse
            }
        case .saveRefineAdjustments:
            saveAdjustments()
        case .resetRefineAdjustments:
            adjustmentsDraft = Adjustments()
            scheduleRefineRender()
            statusMessage = "Refine draft reset. Save (⌘S) to persist; the original is never modified."
        case .zoomIn:
            if isLoupePresented { zoomLoupe(by: 1.25) } else { zoomRefine(by: 1.25) }
        case .zoomOut:
            if isLoupePresented { zoomLoupe(by: 0.8) } else { zoomRefine(by: 0.8) }
        case .resetZoom:
            if isLoupePresented { resetLoupeZoom() } else { resetRefineZoom() }
        }
        return true
    }

    // MARK: - Import (card -> review in Browse -> verified copy)

    private static func loadStringArray(_ defaults: UserDefaults, key: String) -> [String] {
        guard let raw = defaults.string(forKey: key), let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return decoded
    }

    private static func saveStringArray(_ values: [String], key: String) {
        if let data = try? JSONEncoder().encode(values), let raw = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(raw, forKey: key)
        }
    }

    var catalogName: String {
        let url = URL(fileURLWithPath: catalogPath)
        let parent = url.deletingLastPathComponent()
        return parent.pathExtension == "photo" ? parent.lastPathComponent : url.lastPathComponent
    }

    var defaultCatalogPath: String {
        applicationSupport.appendingPathComponent("catalog.sqlite3").path
    }

    var importOrganize: ImportOrganize {
        switch importOrganizeKind {
        case .none: return .none
        case .byDate: return .byDate
        case .subfolder: return .subfolder(importSubfolderName)
        }
    }

    var importFilteredCandidates: [ImportCandidate] {
        switch importFileTypeFilter {
        case .all: return importCandidates
        case .rawOnly: return importCandidates.filter { $0.kind.isRaw }
        case .jpegOnly: return importCandidates.filter { !$0.kind.isRaw }
        }
    }

    var importSelectedCandidates: [ImportCandidate] {
        importCandidates.filter { importSelectedIDs.contains($0.id) }
    }

    var importSelectedBytes: Int64 {
        importSelectedCandidates.reduce(Int64(0)) { $0 + $1.fileSize }
    }

    func refreshImportSources() {
        Task {
            let volumes = VolumeIdentity.mountedCandidates()
            let detected = await Task.detached {
                volumes.map { candidate -> ImportSourceVolume in
                    let root = URL(fileURLWithPath: candidate.rootPath)
                    let dcim = FileManager.default.fileExists(atPath: root.appendingPathComponent("DCIM", isDirectory: true).path)
                    let cardLike = candidate.isRemovable || dcim
                    let count = cardLike ? IngestService.enumerateImages(in: root).count : nil
                    return ImportSourceVolume(candidate: candidate, isRemovable: candidate.isRemovable, isCardLike: cardLike, photoCount: count)
                }
            }.value
            importSources = detected.sorted { a, b in
                if a.isCardLike != b.isCardLike { return a.isCardLike && !b.isCardLike }
                return a.candidate.name < b.candidate.name
            }
            if let last = lastImportSourceRootPath, importSources.contains(where: { $0.id == last }) {
                selectedImportSourceRoot = last
            } else if selectedImportSourceRoot == nil || !importSources.contains(where: { $0.id == selectedImportSourceRoot }) {
                selectedImportSourceRoot = importSources.first(where: { $0.isCardLike })?.id ?? importSources.first?.id
            }
        }
    }

    func chooseImportSourceFolder() {
        guard let folder = pickFolder(prompt: "Import From Folder") else { return }
        let candidate = VolumeIdentity.candidate(forRoot: folder)
        let source = ImportSourceVolume(
            candidate: candidate, isRemovable: false, isCardLike: false,
            photoCount: IngestService.enumerateImages(in: folder).count
        )
        if let existing = importSources.firstIndex(where: { $0.id == source.id }) {
            importSources[existing] = source
        } else {
            importSources.insert(source, at: 0)
        }
        selectedImportSourceRoot = source.id
        statusMessage = "Import source folder: \(folder.path)"
    }

    func chooseImportDestination() {
        guard let folder = pickFolder(prompt: "Import Destination", createDirectories: true) else { return }
        importDestinationPath = folder.path
        rememberImportDestination(folder.path)
    }

    func rememberImportDestination(_ path: String) {
        var history = importDestinationHistory.filter { $0 != path }
        history.insert(path, at: 0)
        importDestinationHistory = Array(history.prefix(5))
        Self.saveStringArray(importDestinationHistory, key: "importDestinationHistory")
    }

    func beginImportReview() {
        guard let rootPath = selectedImportSourceRoot else {
            statusMessage = "Choose a card or folder to import from first."
            return
        }
        if importMode == .copyToLibrary && importDestinationPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            statusMessage = "Choose a destination folder for the copied photos (or switch to Add in Place)."
            return
        }
        let sourceURL = URL(fileURLWithPath: rootPath, isDirectory: true)
        isBusy = true
        statusMessage = "Scanning \(sourceURL.lastPathComponent) for photos…"
        Task {
            let scanned = await Task.detached { IngestService.scanCandidates(sourceURL: sourceURL) }.value
            let catalogVolumeID = volumes.first { $0.rootPath == sourceURL.path }?.id
            let byPath = Set(assets.map { "\($0.volumeID)|\($0.relativePath)" })
            let byNameSize = Set(assets.map { "\($0.filename)|\($0.fileSize)" })
            let candidates = scanned.map { candidate -> ImportCandidate in
                var copy = candidate
                let relative = VolumeIdentity.relativePath(from: sourceURL, to: candidate.url)
                let pathKey = catalogVolumeID.map { "\($0)|\(relative)" }
                copy.alreadyImported = (pathKey.map { byPath.contains($0) } ?? false)
                    || byNameSize.contains("\(candidate.filename)|\(candidate.fileSize)")
                return copy
            }
            importCandidates = candidates
            importSelectedIDs = Set(candidates.map(\.id))
            importThumbnailCache.removeAll()
            importSourceLabel = sourceURL.lastPathComponent.isEmpty ? sourceURL.path : sourceURL.lastPathComponent
            isImportReview = true
            lastImportSourceRootPath = rootPath
            UserDefaults.standard.set(rootPath, forKey: "lastImportSourceRootPath")
            if importMode == .copyToLibrary { rememberImportDestination(importDestinationPath) }
            pendingSection = .browse
            isBusy = false
            statusMessage = candidates.isEmpty
                ? "No supported photos found on \(importSourceLabel)."
                : "Import review: \(candidates.count) photo(s) found on \(importSourceLabel). Select, then copy."
        }
    }

    func importThumbnail(for candidate: ImportCandidate) -> NSImage? {
        if let cached = importThumbnailCache[candidate.id] { return cached }
        guard let cgImage = BrowsePipeline.thumbnail(url: candidate.url, maxPixelSize: 320) else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        importThumbnailCache[candidate.id] = image
        return image
    }

    func toggleImportSelection(_ candidate: ImportCandidate) {
        if importSelectedIDs.contains(candidate.id) {
            importSelectedIDs.remove(candidate.id)
        } else {
            importSelectedIDs.insert(candidate.id)
        }
    }

    func selectAllImportCandidates() { importSelectedIDs = Set(importFilteredCandidates.map(\.id)) }
    func deselectAllImportCandidates() { importSelectedIDs.removeAll() }

    func deselectAlreadyImported() {
        for candidate in importCandidates where candidate.alreadyImported {
            importSelectedIDs.remove(candidate.id)
        }
    }

    func exitImportReview() {
        isImportReview = false
        importCandidates = []
        importSelectedIDs = []
        importThumbnailCache.removeAll()
    }

    func cancelImport() {
        importBox.cancel()
        statusMessage = "Cancelling import after the current file…"
    }

    func performImportCopy() {
        let selected = importSelectedCandidates
        guard !selected.isEmpty else {
            statusMessage = "Select at least one photo to import."
            return
        }
        if importMode == .copyToLibrary && importDestinationPath.isEmpty {
            statusMessage = "Choose a destination folder first."
            return
        }
        isBusy = true
        isImporting = true
        importTotal = selected.count
        importCompleted = 0
        importBox.reset()
        let destination = importMode == .copyToLibrary ? URL(fileURLWithPath: importDestinationPath, isDirectory: true) : nil
        let organize = importOrganize
        let mode = importMode
        let ids = importSelectedIDs
        let all = importCandidates
        let store = self.store
        Task { @MainActor in
            let box = importBox
            let work = Task.detached {
                let report = try? await IngestService.importCopy(
                    candidates: all,
                    selectedIDs: ids,
                    destinationRoot: destination,
                    organize: organize,
                    mode: mode,
                    store: store,
                    progress: { done, _ in box.update(completed: done) },
                    isCancelled: { box.isCancelled }
                )
                box.finish()
                return report
            }
            async let reportAsync = work.value
            while !box.isFinished {
                importCompleted = box.completed
                try? await Task.sleep(for: .milliseconds(120))
            }
            let report = await reportAsync
            isImporting = false
            isBusy = false
            exitImportReview()
            await reload()
            guard let report else {
                statusMessage = "Import failed before completing. Check the destination is writable."
                return
            }
            if let firstID = report.newAssetIDs.first, let asset = assets.first(where: { $0.id == firstID }) {
                select(asset)
                selectionIDs = Set(report.newAssetIDs)
            }
            var message = mode == .copyToLibrary
                ? "Import finished: \(report.copied) copied+verified, \(report.skippedExistingVerified) already at destination (verified), \(report.skippedDifferentAtDestination) skipped (different file there), \(report.failed) failed."
                : "Added in place: \(report.indexedInPlace) indexed, \(report.failed) failed."
            if report.cancelled { message += " Cancelled by user; processed files remain imported." }
            if let firstError = report.errors.first { message += " First problem: \(firstError)" }
            statusMessage = message
            if goToCullAfterImport && !report.newAssetIDs.isEmpty {
                pendingSection = .cull
            }
        }
    }

    // MARK: - Catalog manager

    func createCatalog() {
        guard let parent = pickFolder(prompt: "Create Catalog In", createDirectories: true) else { return }
        guard let name = promptText(title: "New Catalog", message: "Name for the catalog package folder:", initial: "My Catalog") else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let package = parent.appendingPathComponent("\(clean.isEmpty ? "Catalog" : clean).photo", isDirectory: true)
        let dbURL = package.appendingPathComponent("catalog.sqlite3")
        if FileManager.default.fileExists(atPath: dbURL.path) {
            guard confirmAction(title: "Catalog Exists", message: "\(package.lastPathComponent) already contains a catalog. Open it instead of creating a new one?") else { return }
        }
        try? FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        switchCatalog(to: dbURL)
    }

    func openCatalog() {
        guard let picked = pickCatalogLocation() else { return }
        openCatalog(at: picked.path)
    }

    func openCatalog(at path: String) {
        let dbURL = CatalogStore.databaseURL(forCatalogLocation: URL(fileURLWithPath: path))
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dbURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            statusMessage = "No catalog database found at \(path). Choose a .photo catalog package or a catalog.sqlite3 file."
            return
        }
        switchCatalog(to: dbURL)
    }

    func useDefaultCatalog() {
        switchCatalog(to: URL(fileURLWithPath: defaultCatalogPath))
    }

    private func switchCatalog(to dbURL: URL) {
        guard !isBusy else { return }
        isBusy = true
        exitImportReview()
        Task { @MainActor in
            let oldPath = catalogPath
            await store.close()
            guard let opened = try? CatalogStore(url: dbURL) else {
                if let reopened = try? CatalogStore(url: URL(fileURLWithPath: oldPath)) {
                    store = reopened
                    previewCache = Self.makePreviewCache(directory: URL(fileURLWithPath: cacheDirectoryPath), limitMB: cacheLimitMB, store: reopened)
                    await reload()
                }
                statusMessage = "Could not open the catalog at \(dbURL.path). Kept the current catalog."
                isBusy = false
                return
            }
            store = opened
            catalogPath = dbURL.path
            previewCache = Self.makePreviewCache(directory: URL(fileURLWithPath: cacheDirectoryPath), limitMB: cacheLimitMB, store: opened)
            UserDefaults.standard.set(dbURL.path, forKey: "currentCatalogPath")
            rememberCatalog(dbURL)
            selectedAssetID = nil
            selectionIDs = []
            thumbnailCache.removeAll()
            largePreviewCache.removeAll()
            importThumbnailCache.removeAll()
            metadataDraft = PhotoMetadata()
            metadataBaseline = PhotoMetadata()
            adjustmentsDraft = Adjustments()
            refineCGImage = nil
            await reload()
            await refreshMountedVolumes()
            refreshImportSources()
            statusMessage = "Catalog opened: \(catalogName) — \(assets.count) photo(s)."
            isBusy = false
        }
    }

    private func rememberCatalog(_ dbURL: URL) {
        let path = dbURL.path
        var recents = recentCatalogPaths.filter { $0 != path }
        recents.insert(path, at: 0)
        recentCatalogPaths = Array(recents.prefix(5))
        Self.saveStringArray(recentCatalogPaths, key: "recentCatalogPaths")
    }

    private func pickCatalogLocation() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a PHOTO catalog package (.photo) or a catalog.sqlite3 file"
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func promptText(title: String, message: String, initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(string: initial)
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    private func confirmAction(title: String, message: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Open Existing")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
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

    /// Aspect (width/height) of the source frame being refined — the
    /// crop aspect lock's target. Refreshed once per asset by the
    /// render scheduler.
    var refineFrameAspect: Double { refineSourceAspect }

    /// Aspect of the straightened canvas (the rotated frame's bounding
    /// box), derived from the source aspect and the current angle.
    /// Crop fractions apply to this canvas after straightening.
    var refineCanvasAspect: Double {
        let aspect = max(refineSourceAspect, 0.01)
        let radians = abs(adjustmentsDraft.straightenDegrees) * .pi / 180
        let cosine = abs(cos(radians))
        let sine = abs(sin(radians))
        let width = aspect * cosine + sine
        let height = aspect * sine + cosine
        return height > 0 ? width / height : aspect
    }

    /// Sendable carrier for a rendered CGImage crossing from the
    /// detached render task back to the main actor.
    private struct RefineImageBox: @unchecked Sendable {
        let image: CGImage?
    }

    /// Forces an immediate preview render (e.g. when entering Refine).
    func renderRefine() {
        scheduleRefineRender(immediate: true)
    }

    func setCropToolActive(_ active: Bool) {
        guard isCropToolActive != active else { return }
        isCropToolActive = active
        scheduleRefineRender()
    }

    /// Live preview scheduler. Contract:
    ///  - 40 ms debounce while dragging (was 150 ms), then a fast
    ///    1024px pass; once the user pauses ~250 ms, a settled 1600px
    ///    pass replaces it — progressive, Lightroom-style.
    ///  - Renders are serialized (`refineRenderInFlight` slot): a tick
    ///    that arrives mid-render waits, then renders only the newest
    ///    adjustments. Concurrent RAW decodes from fast dragging —
    ///    the old behaviour — are impossible now.
    ///  - While the crop tool is active the preview renders without
    ///    the crop (straightened full frame) for the overlay.
    /// The render itself runs off the main actor through
    /// `RefineService`, which decodes RAW at preview scale and caches
    /// the decode, so Light/Colour ticks are near-instant.
    func scheduleRefineRender(immediate: Bool = false) {
        guard let asset = selectedAsset, let url = assetURL(asset), isAvailable(asset) else { return }
        if refineSourceAspectAssetID != asset.id {
            refineSourceAspect = RefineService.sourceFrameAspect(url: url)
            refineSourceAspectAssetID = asset.id
        }
        let adjustments = adjustmentsDraft
        let assetID = asset.id
        let includeCrop = !isCropToolActive
        refineRenderGeneration += 1
        let generation = refineRenderGeneration
        refineRenderTask?.cancel()
        isRefineRendering = true
        refineRenderTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(40))
            }
            guard let self, !Task.isCancelled,
                  self.refineRenderGeneration == generation,
                  self.selectedAssetID == assetID
            else { return }

            // Fast interactive pass (or the only pass, when immediate).
            let fastDimension = immediate ? 1600 : 1024
            guard await self.acquireRefineRenderSlot(generation: generation) else { return }
            let fastBox = await Task.detached(priority: .userInitiated) { () -> RefineImageBox in
                RefineImageBox(image: RefineService.render(url: url, adjustments: adjustments, maxDimension: fastDimension, includeCrop: includeCrop))
            }.value
            self.releaseRefineRenderSlot()
            self.publishRefineImage(fastBox.image, generation: generation, assetID: assetID, filename: asset.filename)
            if immediate { return }

            // Settled pass once the drag pauses.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled,
                  self.refineRenderGeneration == generation,
                  self.selectedAssetID == assetID
            else { return }
            self.isRefineRendering = true
            guard await self.acquireRefineRenderSlot(generation: generation) else { return }
            let settledBox = await Task.detached(priority: .userInitiated) { () -> RefineImageBox in
                RefineImageBox(image: RefineService.render(url: url, adjustments: adjustments, maxDimension: 1600, includeCrop: includeCrop))
            }.value
            self.releaseRefineRenderSlot()
            self.publishRefineImage(settledBox.image, generation: generation, assetID: assetID, filename: asset.filename)
        }
    }

    /// One-at-a-time gate for detached preview renders. Waiters poll
    /// cheaply; stale generations give up instead of rendering.
    private func acquireRefineRenderSlot(generation: Int) async -> Bool {
        while refineRenderInFlight {
            guard !Task.isCancelled, refineRenderGeneration == generation else { return false }
            try? await Task.sleep(for: .milliseconds(15))
        }
        guard !Task.isCancelled, refineRenderGeneration == generation else { return false }
        refineRenderInFlight = true
        return true
    }

    private func releaseRefineRenderSlot() {
        refineRenderInFlight = false
    }

    private func publishRefineImage(_ image: CGImage?, generation: Int, assetID: String, filename: String) {
        guard refineRenderGeneration == generation, selectedAssetID == assetID else { return }
        refineCGImage = image
        isRefineRendering = false
        if image == nil {
            statusMessage = "Refine render failed for \(filename) (unsupported RAW decoder?)."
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
        largePreviewCache.removeAll()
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
        largePreviewCache.removeAll()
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
