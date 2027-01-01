import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var state: AppState
    @State private var section: WorkflowSection? = WorkflowSection.fromCommandLineName(
        ProcessInfo.processInfo.environment["PHOTO_INITIAL_SECTION"]
    ) ?? .browse
    @State private var searchText = ""
    @FocusState private var contentFocused: Bool

    private var filteredAssets: [AssetRecord] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return state.assets }
        return state.assets.filter {
            $0.filename.lowercased().contains(query)
                || ($0.cameraModel?.lowercased().contains(query) ?? false)
                || ($0.cameraMake?.lowercased().contains(query) ?? false)
        }
    }

    var body: some View {
        NavigationSplitView {
            List(WorkflowSection.allCases, selection: $section) { item in
                Label(item.rawValue, systemImage: item.systemImage)
                    .tag(item)
            }
            .navigationTitle("PHOTO")
            .frame(minWidth: 190)
        } detail: {
            VStack(spacing: 0) {
                sectionContent
                Divider()
                statusBar
            }
            .searchable(text: $searchText, prompt: "Filename, make or model")
            .focusable()
            .focused($contentFocused)
            .onKeyPress(phases: [.down, .up]) { press in
                state.handleKeyPress(press, phase: press.phase) ? .handled : .ignored
            }
            .onAppear {
                contentFocused = true
                state.setCurrentSection(section ?? .browse)
                state.setVisibleAssets(filteredAssets)
            }
            .onChange(of: section) { _, newValue in
                contentFocused = true
                state.setCurrentSection(newValue ?? .browse)
            }
            .onChange(of: filteredAssets.map(\.id)) { _, _ in
                state.setVisibleAssets(filteredAssets)
            }
            .sheet(isPresented: $state.isKeyboardShortcutsPresented) {
                KeyboardShortcutsView()
            }
            .onChange(of: state.pendingSection) { _, newValue in
                if let newValue {
                    section = newValue
                    state.pendingSection = nil
                }
            }
            .frame(minWidth: 760, minHeight: 540)
        }
    }

    @ViewBuilder
    private var sectionContent: some View {
        switch section ?? .browse {
        case .ingest:
            IngestSectionView(state: state)
        case .browse:
            BrowseSectionView(state: state, assets: filteredAssets, cullMode: false, contentFocused: $contentFocused)
        case .cull:
            BrowseSectionView(state: state, assets: filteredAssets, cullMode: true, contentFocused: $contentFocused)
        case .refine:
            RefineSectionView(state: state)
        case .metadata:
            MetadataSectionView(state: state)
        case .export:
            ExportSectionView(state: state)
        case .settings:
            SettingsSectionView(state: state)
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            if state.isBusy {
                ProgressView().controlSize(.small)
            }
            Text(state.statusMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Text("\(state.assets.count) photo(s)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

// MARK: - Shared helpers

private func starString(_ rating: Int?) -> String {
    let filled = min(5, max(0, rating ?? 0))
    return String(repeating: "★", count: filled) + String(repeating: "☆", count: 5 - filled)
}

private func byteString(_ bytes: Int64?) -> String {
    guard let bytes else { return "—" }
    return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

private func sourceDetail(_ source: ImportSourceVolume) -> String {
    var parts: [String] = []
    if let count = source.photoCount { parts.append("\(count) photo(s) found") }
    if let total = source.candidate.totalBytes { parts.append("\(byteString(total)) total") }
    if let free = source.candidate.freeBytes { parts.append("\(byteString(free)) free") }
    return parts.isEmpty ? "—" : parts.joined(separator: " · ")
}

private func optionalTextBinding(
    get: @escaping () -> String?,
    set: @escaping (String?) -> Void
) -> Binding<String> {
    Binding(
        get: { get() ?? "" },
        set: { set($0.isEmpty ? nil : $0) }
    )
}

// MARK: - Browse / Cull

private struct BrowseSectionView: View {
    @ObservedObject var state: AppState
    let assets: [AssetRecord]
    let cullMode: Bool
    @FocusState.Binding var contentFocused: Bool

    var body: some View {
        if state.isImportReview {
            ImportReviewView(state: state)
        } else {
        ZStack {
        HSplitView {
          ScrollViewReader { scrollProxy in
            ScrollView {
                if assets.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text("No photos in the catalog yet.")
                            .foregroundStyle(.secondary)
                        Text("Use 01 Import: choose a card and a destination, review the photos in Browse, then copy the selected ones into your library.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 280)
                } else {
                    if !state.selectionIDs.isEmpty {
                        HStack(spacing: 10) {
                            Text("\(state.selectionIDs.count) in batch").font(.caption.bold())
                            Button("Clear Batch") { state.clearBatchSelection() }
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                    }
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: cullMode ? 190 : 150), spacing: 12)],
                        spacing: 14
                    ) {
                        ForEach(assets) { asset in
                            AssetCell(
                                asset: asset,
                                isSelected: state.selectedAssetID == asset.id,
                                isInBatch: state.selectionIDs.contains(asset.id),
                                image: state.thumbnail(for: asset),
                                available: state.isAvailable(asset)
                            )
                            .id(asset.id)
                            .onTapGesture {
                                contentFocused = true
                                let flags = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
                                state.selectAsset(
                                    asset,
                                    toggle: flags.contains(.command),
                                    extend: flags.contains(.shift)
                                )
                            }
                            .contextMenu {
                                Button(state.selectionIDs.contains(asset.id) ? "Remove from Batch" : "Add to Batch") {
                                    state.toggleBatchSelection(asset)
                                }
                            }
                        }
                    }
                    .padding(12)
                }
            }
            .frame(minWidth: 380)
            .onChange(of: state.selectedAssetID) { _, newID in
                if let newID {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        scrollProxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { updateGridColumns(containerWidth: proxy.size.width) }
                        .onChange(of: proxy.size.width) { _, width in
                            updateGridColumns(containerWidth: width)
                        }
                }
            )
          }

            InspectorView(state: state, cullMode: cullMode)
                .frame(minWidth: 270, idealWidth: 300, maxWidth: 360)
        }
        if state.isLoupePresented, let asset = state.selectedAsset {
            LoupeView(state: state, asset: asset, cullMode: cullMode)
        }
        }
    }
    }

    private func updateGridColumns(containerWidth: CGFloat) {
        state.setBrowseGridColumnCount(
            PhotoSelectionNavigator.columnCount(
                containerWidth: Double(containerWidth),
                minimumItemWidth: cullMode ? 190 : 150,
                spacing: 12,
                horizontalPadding: 24
            )
        )
    }
}

private struct LoupeView: View {
    @ObservedObject var state: AppState
    let asset: AssetRecord
    let cullMode: Bool
    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(asset.filename).font(.headline)
                Text(starString(asset.rating)).foregroundStyle(.secondary)
                if asset.flag == .reject {
                    Text("Rejected").font(.caption.bold()).foregroundStyle(.red)
                } else if asset.flag == .pick {
                    Text("Pick").font(.caption.bold()).foregroundStyle(.green)
                }
                Spacer()
                if let image {
                    Text("\(pixelWidth(of: image))×\(pixelHeight(of: image)) preview")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker("Zoom mode", selection: Binding(
                    get: { state.loupeZoomMode },
                    set: { state.setLoupeZoomMode($0) }
                )) {
                    ForEach(LoupeZoomMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 180)
                Button("−") { state.zoomLoupe(by: 0.8) }
                Button("+") { state.zoomLoupe(by: 1.25) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            GeometryReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    if let image {
                        let pixelWidth = Double(pixelWidth(of: image))
                        let pixelHeight = Double(pixelHeight(of: image))
                        let size = state.loupeZoomMode.displaySize(
                            imageWidth: pixelWidth,
                            imageHeight: pixelHeight,
                            containerWidth: Double(proxy.size.width),
                            containerHeight: Double(proxy.size.height),
                            manualScale: state.loupeZoomScale
                        )
                        let baseScale = state.loupeZoomMode.baseScale(
                            imageWidth: pixelWidth,
                            imageHeight: pixelHeight,
                            containerWidth: Double(proxy.size.width),
                            containerHeight: Double(proxy.size.height)
                        )
                        ZStack {
                            Color.clear.frame(
                                width: max(size.width, proxy.size.width),
                                height: max(size.height, proxy.size.height)
                            )
                            Image(nsImage: image)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: size.width, height: size.height)
                                .onTapGesture(count: 2) { state.toggleLoupeActualSize() }
                                .help("Double-click: Fit ⇄ 100%")
                        }
                        .frame(
                            width: max(size.width, proxy.size.width),
                            height: max(size.height, proxy.size.height)
                        )
                        .overlay(alignment: .bottomTrailing) {
                            Text("\(Int((baseScale * state.loupeZoomScale * 100).rounded()))%")
                                .font(.caption.monospaced())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                                .foregroundStyle(.white)
                                .padding(10)
                        }
                    } else {
                        VStack(spacing: 10) {
                            ProgressView()
                            Text(state.isAvailable(asset) ? "Loading large preview…" : "Original offline — no cached large preview.")
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    }
                }
            }
            Divider()
            HStack(spacing: 12) {
                Text("←/→ move · double-click 100% ⇄ Fit · ⌘0 Fit · Shift+1–5 rate · X batch · P pick · R reject · Space contact sheet")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done (Space)") { state.closeLoupe() }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: asset.id) {
            image = nil
            image = state.loupeImage(for: asset, cullMode: cullMode)
        }
    }

    private func pixelWidth(of image: NSImage) -> Int {
        Int(image.representations.first?.pixelsWide ?? Int(image.size.width))
    }

    private func pixelHeight(of image: NSImage) -> Int {
        Int(image.representations.first?.pixelsHigh ?? Int(image.size.height))
    }
}

private struct KeyboardShortcutsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Keyboard Shortcuts").font(.title3.bold())
                Spacer()
                Button("Done") { dismiss() }
            }
            Text("Shortcuts are inactive while typing in a text field. Ratings and flags apply immediately — to the batch when the focused photo is in it.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(KeyboardShortcutDocumentation.rows) { row in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(row.action)
                                .frame(width: 210, alignment: .leading)
                            Text(row.keys)
                                .font(.callout.monospaced())
                                .frame(width: 190, alignment: .leading)
                            Text(row.notes)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 680, height: 540)
    }
}

private struct AssetCell: View {
    let asset: AssetRecord
    let isSelected: Bool
    let isInBatch: Bool
    let image: NSImage?
    let available: Bool

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(nsColor: .controlBackgroundColor))
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: available ? "photo" : "exclamationmark.triangle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                if asset.flag == .reject {
                    VStack {
                        Spacer()
                        Text("Rejected")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.red.opacity(0.85), in: Capsule())
                            .foregroundStyle(.white)
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if isInBatch {
                    VStack {
                        HStack {
                            Spacer()
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.white, Color.green)
                                .padding(6)
                        }
                        Spacer()
                    }
                }
            }
            .frame(height: 120)
            .clipped()
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
            )
            Text(asset.filename)
                .font(.caption)
                .lineLimit(1)
            HStack(spacing: 6) {
                Text(starString(asset.rating))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if !available {
                    Text("Offline")
                        .font(.caption2.bold())
                        .foregroundStyle(.orange)
                }
            }
        }
    }
}

private struct InspectorView: View {
    @ObservedObject var state: AppState
    let cullMode: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let asset = state.selectedAsset {
                    if let image = state.largePreview(for: asset, maxPixelSize: cullMode ? 2560 : 1600) {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 320)
                            .cornerRadius(6)
                    }
                    HStack(spacing: 8) {
                        Button("Enlarge (Space)") { state.toggleLoupe() }
                        Button("Refine (Return)") { state.pendingSection = .refine }
                        Spacer()
                    }
                    Group {
                        Text(asset.filename).font(.headline)
                        LabeledContent("Folder", value: asset.relativePath)
                        LabeledContent("Volume", value: state.volumeName(for: asset))
                        LabeledContent("Captured", value: asset.captureTime ?? "—")
                        LabeledContent("Camera", value: [asset.cameraMake, asset.cameraModel]
                            .compactMap { $0 }.joined(separator: " ").nonEmptyOrDash)
                        LabeledContent("Size", value: byteString(asset.fileSize))
                        LabeledContent("Status", value: state.isAvailable(asset) ? "Online" : "Offline — relink needed")
                    }
                    .font(.callout)

                    Divider()
                    MetadataFieldsView(state: state)
                    if cullMode {
                        Text("Cull: picks live in the catalog (XMP stores stars/reject only). Use Save Metadata to write stars, labels, captions and keywords into the original.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Select a photo to inspect it.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
        }
    }
}

private extension String {
    var nonEmptyOrDash: String { isEmpty ? "—" : self }
}

/// Editable PhotoMetadata fields shared by the inspector and Metadata section.
///
/// Organised Lightroom-style: Rating/Flag/Label first, then Description,
/// Creator, Location, Rights, and classification (collapsible IPTC
/// sections, P3 / docs/20).
/// A field whose draft value differs from the loaded baseline shows an
/// orange dot. Batch application uses patch semantics: only non-empty
/// draft fields are applied, and the per-photo text fields (caption,
/// headline, creator, copyright) are never batch-applied.
private struct MetadataFieldsView: View {
    @ObservedObject var state: AppState
    @State private var expandedSections: Set<String> = ["description", "culling"]

    private var draft: PhotoMetadata { state.metadataDraft }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button("Expand All") { expandedSections = Self.allSectionIDs }
                Button("Collapse All") { expandedSections = [] }
                Spacer()
                if isModified {
                    Text("● unsaved changes").font(.caption).foregroundStyle(.orange)
                }
            }
            .controlSize(.small)

            section("culling", title: "Rating, flag & label") {
                Picker("Rating", selection: Binding(
                    get: { draft.rating ?? 0 },
                    set: { state.metadataDraft.rating = $0 == 0 ? nil : $0 }
                )) {
                    Text("Unrated").tag(0)
                    ForEach(1...5, id: \.self) { Text(starString($0)).tag($0) }
                }

                Picker("Flag", selection: Binding<ImageFlag?>(
                    get: { draft.flag },
                    set: { state.metadataDraft.flag = $0 }
                )) {
                    Text("None").tag(Optional<ImageFlag>.none)
                    Text("Pick (catalog only)").tag(Optional(ImageFlag.pick))
                    Text("Reject").tag(Optional(ImageFlag.reject))
                }

                Picker("Colour label", selection: Binding<ColourLabel?>(
                    get: { draft.colourLabel },
                    set: { state.metadataDraft.colourLabel = $0; state.metadataDraft.externalLabelRaw = nil }
                )) {
                    Text("None").tag(Optional<ColourLabel>.none)
                    ForEach(ColourLabel.allCases, id: \.self) { label in
                        Text(label.defaultDisplayName).tag(Optional(label))
                    }
                }

                if draft.colourLabel == nil, let raw = draft.externalLabelRaw {
                    captionField("External label (preserved verbatim)", keyPath: \.externalLabelRaw)
                        .help("Unknown label '\(raw)' from another tool; saved back unchanged unless you pick a label above.")
                }
            }

            section("description", title: "Description") {
                captionField("Caption", keyPath: \.caption)
                listField("Keywords (comma separated)", keyPath: \.keywords)
                listField("Hierarchical keywords (a|b, a|c)", keyPath: \.hierarchicalKeywords)
                captionField("Headline", keyPath: \.headline)
                captionField("Date created (ISO 8601)", keyPath: \.dateCreated)
                captionField("Description writer", keyPath: \.descriptionWriter)
                captionField("Instructions", keyPath: \.instructions)
            }

            section("creator", title: "Creator") {
                captionField("Creator", keyPath: \.creator)
                captionField("Job title", keyPath: \.creatorJobTitle)
                captionField("Credit line", keyPath: \.creditLine)
                captionField("Source", keyPath: \.source)
                captionField("Contact email", keyPath: \.creatorEmail)
                captionField("Contact phone", keyPath: \.creatorPhone)
                captionField("Contact website", keyPath: \.creatorWebsite)
                captionField("Contact address", keyPath: \.creatorAddress)
                captionField("Contact city", keyPath: \.creatorCity)
                captionField("Contact state/province", keyPath: \.creatorStateProvince)
                captionField("Contact country", keyPath: \.creatorCountry)
                captionField("Contact postal code", keyPath: \.creatorPostalCode)
            }

            section("location", title: "Location") {
                captionField("City", keyPath: \.city)
                captionField("State / province", keyPath: \.stateProvince)
                captionField("Country", keyPath: \.country)
                captionField("Country code (ISO)", keyPath: \.countryCode)
                captionField("Sublocation", keyPath: \.sublocation)
                captionField("World region", keyPath: \.worldRegion)
                HStack(spacing: 8) {
                    TextField("GPS latitude", text: Binding(
                        get: { draft.gpsLatitude.map { String($0) } ?? "" },
                        set: { state.metadataDraft.gpsLatitude = Double($0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    TextField("GPS longitude", text: Binding(
                        get: { draft.gpsLongitude.map { String($0) } ?? "" },
                        set: { state.metadataDraft.gpsLongitude = Double($0) }
                    ))
                    .textFieldStyle(.roundedBorder)
                }
            }

            section("rights", title: "Rights & usage") {
                captionField("Copyright", keyPath: \.copyright)
                listField("Copyright owners (comma separated)", keyPath: \.copyrightOwners)
                captionField("Usage terms", keyPath: \.usageTerms)
                captionField("Web statement", keyPath: \.webStatement)
                releasePicker("Model release status", keyPath: \.modelReleaseStatus, choices: Self.modelReleaseChoices)
                releasePicker("Property release status", keyPath: \.propertyReleaseStatus, choices: Self.propertyReleaseChoices)
                captionField("Job ID", keyPath: \.jobID)
                captionField("Transmission reference", keyPath: \.transmissionReference)
            }

            section("genre", title: "People, organisations & codes") {
                captionField("Intellectual genre", keyPath: \.intellectualGenre)
                listField("Scene codes (comma separated)", keyPath: \.sceneCodes)
                listField("Subject codes (comma separated)", keyPath: \.subjectCodes)
                listField("People in image (comma separated)", keyPath: \.personsShown)
                listField("Organisations in image (comma separated)", keyPath: \.organisationsShown)
            }

            Divider()
            Text("Batch (\(state.selectionIDs.count) selected)").font(.headline)
            Text("Applies to every photo in the batch. Offline volumes are queued in the catalog and written on reconnect — nothing is lost. Empty draft fields are skipped, and per-photo text (caption, headline, creator, copyright) is not batch-applied.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("★5 All") { state.applyBatchMetadata(PhotoMetadata(rating: 5)) }
                Button("Pick All") { state.applyBatchMetadata(PhotoMetadata(flag: .pick)) }
                Button("Reject All") { state.applyBatchMetadata(PhotoMetadata(flag: .reject)) }
                Button("Unrate All") { state.applyBatchMetadata(PhotoMetadata(rating: 0)) }
            }
            Button("Apply Draft Fields to Batch") {
                state.applyBatchMetadata(PhotoMetadata(
                    keywords: draft.keywords,
                    hierarchicalKeywords: draft.hierarchicalKeywords,
                    rating: draft.rating,
                    flag: draft.flag,
                    colourLabel: draft.colourLabel,
                    descriptionWriter: draft.descriptionWriter,
                    instructions: draft.instructions,
                    creditLine: draft.creditLine,
                    source: draft.source,
                    dateCreated: draft.dateCreated,
                    jobID: draft.jobID,
                    transmissionReference: draft.transmissionReference,
                    creatorJobTitle: draft.creatorJobTitle,
                    creatorEmail: draft.creatorEmail,
                    creatorPhone: draft.creatorPhone,
                    creatorWebsite: draft.creatorWebsite,
                    creatorAddress: draft.creatorAddress,
                    creatorCity: draft.creatorCity,
                    creatorStateProvince: draft.creatorStateProvince,
                    creatorCountry: draft.creatorCountry,
                    creatorPostalCode: draft.creatorPostalCode,
                    copyrightOwners: draft.copyrightOwners,
                    usageTerms: draft.usageTerms,
                    webStatement: draft.webStatement,
                    city: draft.city,
                    stateProvince: draft.stateProvince,
                    country: draft.country,
                    countryCode: draft.countryCode,
                    sublocation: draft.sublocation,
                    worldRegion: draft.worldRegion,
                    intellectualGenre: draft.intellectualGenre,
                    sceneCodes: draft.sceneCodes,
                    subjectCodes: draft.subjectCodes,
                    personsShown: draft.personsShown,
                    organisationsShown: draft.organisationsShown,
                    modelReleaseStatus: draft.modelReleaseStatus,
                    propertyReleaseStatus: draft.propertyReleaseStatus
                ))
            }
            .disabled(state.selectionIDs.isEmpty)

            Button("Save Metadata to Original") {
                state.saveMetadataToOriginal()
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.selectedAsset == nil)
        }
    }

    private var isModified: Bool {
        state.metadataDraft != state.metadataBaseline
    }

    private static let allSectionIDs: Set<String> = ["description", "creator", "rights", "location", "genre", "culling"]
    private static let modelReleaseChoices = ["Not Applicable", "Unknown", "No Model Release", "Limited or Restricted Release", "Model Release on File"]
    private static let propertyReleaseChoices = ["Not Applicable", "Unknown", "No Property Release", "Limited or Restricted Release", "Property Release on File"]

    private func section<Content: View>(_ id: String, title: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        DisclosureGroup(isExpanded: sectionBinding(id)) {
            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .padding(.top, 4)
        } label: {
            Text(title).font(.headline)
        }
    }

    private func sectionBinding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { expandedSections.contains(id) },
            set: { isExpanded in
                if isExpanded {
                    expandedSections.insert(id)
                } else {
                    expandedSections.remove(id)
                }
            }
        )
    }

    private func modifiedDot(_ isModified: Bool) -> some View {
        Circle()
            .fill(Color.orange)
            .frame(width: 7, height: 7)
            .opacity(isModified ? 1 : 0)
            .help("Modified — not yet saved to the original")
    }

    private func captionField(_ title: String, keyPath: WritableKeyPath<PhotoMetadata, String?>) -> some View {
        HStack(spacing: 6) {
            modifiedDot(state.metadataDraft[keyPath: keyPath] != state.metadataBaseline[keyPath: keyPath])
            TextField(title, text: optionalTextBinding(
                get: { state.metadataDraft[keyPath: keyPath] },
                set: { state.metadataDraft[keyPath: keyPath] = $0 }
            ))
            .textFieldStyle(.roundedBorder)
        }
    }

    private func listField(_ title: String, keyPath: WritableKeyPath<PhotoMetadata, [String]>) -> some View {
        HStack(spacing: 6) {
            modifiedDot(state.metadataDraft[keyPath: keyPath] != state.metadataBaseline[keyPath: keyPath])
            TextField(title, text: Binding(
                get: { state.metadataDraft[keyPath: keyPath].joined(separator: ", ") },
                set: { state.metadataDraft[keyPath: keyPath] = splitList($0) }
            ))
            .textFieldStyle(.roundedBorder)
        }
    }

    private func releasePicker(_ title: String, keyPath: WritableKeyPath<PhotoMetadata, String?>, choices: [String]) -> some View {
        HStack(spacing: 6) {
            modifiedDot(state.metadataDraft[keyPath: keyPath] != state.metadataBaseline[keyPath: keyPath])
            Picker(title, selection: Binding(
                get: { state.metadataDraft[keyPath: keyPath] },
                set: { state.metadataDraft[keyPath: keyPath] = $0 }
            )) {
                Text("Not specified").tag(Optional<String>.none)
                ForEach(choices, id: \.self) { Text($0).tag(Optional($0)) }
            }
        }
    }

    private func splitList(_ text: String) -> [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}


// MARK: - Ingest

private struct IngestSectionView: View {
    @ObservedObject var state: AppState
    @State private var showMaintenance = false

    private var selectedSource: ImportSourceVolume? {
        state.importSources.first { $0.id == state.selectedImportSourceRoot }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Import").font(.title2.bold())
                    Spacer()
                    Text("Catalog: \(state.catalogName)")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Manage Catalog…") { state.pendingSection = .settings }
                }
                Text("Three steps, like Lightroom: ① pick where photos come from, ② where copies go, ③ review thumbnails and import. Originals on the card are never moved or deleted.")
                    .foregroundStyle(.secondary)

                HStack(alignment: .top, spacing: 16) {
                    panel(title: "1 · Source — card or folder") {
                        if state.importSources.isEmpty {
                            Text("No volumes detected. Insert a card or SSD, then refresh — or choose any folder.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(state.importSources) { source in
                                Button { state.selectedImportSourceRoot = source.id } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: source.isCardLike ? "sdcard" : (source.candidate.filesystemType == "internal" ? "internaldrive" : "externaldrive"))
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(source.candidate.name).fontWeight(.medium)
                                                if source.isCardLike {
                                                    Text("CARD").font(.caption2.bold())
                                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                                        .background(Color.accentColor.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
                                                }
                                            }
                                            Text(source.candidate.rootPath).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                            Text(sourceDetail(source)).font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if state.selectedImportSourceRoot == source.id {
                                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                                        }
                                    }
                                    .padding(8)
                                    .background(state.selectedImportSourceRoot == source.id ? Color.accentColor.opacity(0.12) : Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        HStack(spacing: 10) {
                            Button("Custom Folder…") { state.chooseImportSourceFolder() }
                            Button("Refresh Volumes") { state.refreshImportSources() }
                            Button("Volume Status") { Task { await state.refreshMountedVolumes() } }
                        }
                        .controlSize(.small)
                    }
                    .frame(minWidth: 250, maxWidth: .infinity)

                    panel(title: "2 · Destination") {
                        Picker("Mode", selection: $state.importMode) {
                            ForEach(ImportMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        if state.importMode == .copyToLibrary {
                            HStack(spacing: 10) {
                                TextField("Destination folder (SSD or any folder)", text: $state.importDestinationPath)
                                    .textFieldStyle(.roundedBorder)
                                Button("Choose…") { state.chooseImportDestination() }
                                    .controlSize(.small)
                                if !state.importDestinationHistory.isEmpty {
                                    Menu("Recent") {
                                        ForEach(state.importDestinationHistory, id: \.self) { path in
                                            Button(path) { state.importDestinationPath = path }
                                        }
                                    }
                                    .controlSize(.small)
                                }
                            }
                            Text("Organize imported copies into:")
                                .font(.caption).foregroundStyle(.secondary)
                            Picker("Organize into", selection: $state.importOrganizeKind) {
                                ForEach(ImportOrganizeKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            if state.importOrganizeKind == .subfolder {
                                TextField("Subfolder name", text: $state.importSubfolderName)
                                    .textFieldStyle(.roundedBorder)
                            }
                            Text("The last destination is remembered for next time.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Add in Place indexes the selected files where they already are. No destination folder is needed, and nothing is copied.")
                                .foregroundStyle(.secondary)
                        }
                        Toggle("Open Cull after import", isOn: $state.goToCullAfterImport)
                    }
                    .frame(minWidth: 290, maxWidth: .infinity)

                    panel(title: "3 · Review & import") {
                        LabeledContent("Source", value: selectedSource?.candidate.name ?? "Not chosen")
                        if let selectedSource {
                            Text(selectedSource.candidate.rootPath)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        LabeledContent("Destination", value: state.importMode == .copyToLibrary
                            ? (state.importDestinationPath.isEmpty ? "Not chosen" : URL(fileURLWithPath: state.importDestinationPath).lastPathComponent)
                            : "In place")
                        Text("Review shows embedded previews only — RAW files are not full-decoded while you select. Check the photos, then copy.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Review Photos…") { state.beginImportReview() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .disabled(state.isBusy || state.selectedImportSourceRoot == nil || (state.importMode == .copyToLibrary && state.importDestinationPath.isEmpty))
                    }
                    .frame(minWidth: 230, maxWidth: .infinity)
                }

                DisclosureGroup(isExpanded: $showMaintenance) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Volumes").font(.headline)
                        if state.volumes.isEmpty {
                            Text("No volumes registered yet. Scanning a folder registers its volume automatically.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(state.volumes) { volume in
                                HStack(spacing: 10) {
                                    Image(systemName: "externaldrive")
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(volume.userLabel ?? volume.name).fontWeight(.medium)
                                        Text(volume.rootPath ?? "—")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text("\(byteString(volume.totalBytes)) total · \(byteString(volume.freeBytes)) free")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    let online = volume.rootPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
                                    Text(online ? "Mounted" : "Offline")
                                        .font(.caption.bold())
                                        .foregroundStyle(online ? Color.green : Color.orange)
                                }
                                .padding(8)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }

                        Divider()
                        Text("Relink offline photos").font(.headline)
                        Text("If a volume was renamed, moved or replaced, PHOTO scores candidate files by evidence (identity, path, size, timestamps, fingerprints). Nothing relinks automatically below the safety thresholds — you confirm each one.")
                            .foregroundStyle(.secondary)
                        Button("Find Relink Candidates…") { state.findRelinkCandidates() }
                            .buttonStyle(.bordered)

                        ForEach(state.relinkCandidates) { candidate in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(state.assets.first { $0.id == candidate.assetID }?.filename ?? "Unknown photo")
                                        .fontWeight(.medium)
                                    Text(candidate.candidatePath)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(candidate.score)")
                                    .font(.headline.monospaced())
                                Text(scoreLabel(candidate.score))
                                    .font(.caption.bold())
                                    .foregroundStyle(scoreColor(candidate.score))
                                Button("Apply") { state.applyRelink(candidate) }
                                    .disabled(candidate.score < 60)
                            }
                            .padding(8)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    Text("Library volumes & relink (maintenance)").font(.headline)
                }
            }
            .padding(16)
            .frame(maxWidth: 1100, alignment: .leading)
        }
        .onAppear { state.refreshImportSources() }
    }

    private func panel<Content: View>(title: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
    }

    private func scoreLabel(_ score: Int) -> String {
        if score >= 90 { return "Auto-linkable" }
        if score >= 60 { return "Needs confirmation" }
        return "Insufficient evidence"
    }

    private func scoreColor(_ score: Int) -> Color {
        if score >= 90 { return .green }
        if score >= 60 { return .orange }
        return .secondary
    }
}

// MARK: - Refine

private struct RefineSectionView: View {
    @ObservedObject var state: AppState

    var body: some View {
        HSplitView {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Spacer()
                    Button("−") { state.zoomRefine(by: 0.8) }
                    Text("\(Int(state.refineZoomScale * 100))%").font(.caption.monospaced())
                    Button("+") { state.zoomRefine(by: 1.25) }
                    Button("Fit") { state.resetRefineZoom() }
                }
                if let cgImage = state.refineCGImage {
                    GeometryReader { proxy in
                        let imageSize = fittedRefineSize(cgImage: cgImage, in: proxy.size)
                        ZStack {
                            Image(nsImage: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)))
                                .resizable()
                                .interpolation(.high)
                                .frame(width: imageSize.width, height: imageSize.height)
                            if state.isCropToolActive {
                                CropOverlayView(state: state)
                                    .frame(width: imageSize.width, height: imageSize.height)
                            }
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .overlay(alignment: .topTrailing) {
                            if state.isRefineRendering {
                                ProgressView()
                                    .controlSize(.small)
                                    .padding(6)
                            }
                        }
                    }
                    .frame(minHeight: 340)
                } else if let asset = state.selectedAsset, let thumb = state.largePreview(for: asset, maxPixelSize: 1600) {
                    Image(nsImage: thumb)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(state.refineZoomScale)
                        .cornerRadius(8)
                    Text(state.isRefineRendering
                        ? "Rendering the full decode…"
                        : "Embedded preview shown while the full decode prepares. That decode happens only here, never while browsing.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text(state.selectedAsset == nil ? "Select a photo in Browse first." : "The selected original is offline.")
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(minWidth: 400)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Adjustments").font(.headline)
                    Text("Changes render live on the decoded image. Save (⌘S) persists them to the catalog; export applies the identical pipeline. Originals are never modified.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    sectionTitle("White Balance")
                    slider("Temperature", value: \.temperature, range: 2000...12000, step: 50, format: "%.0f K")
                    slider("Tint", value: \.tint, range: -100...100, step: 1, format: "%.0f")

                    sectionTitle("Light")
                    slider("Exposure", value: \.exposure, range: -3...3, step: 0.05, format: "%.2f EV")
                    slider("Contrast", value: \.contrast, range: 0.25...2, step: 0.01, format: "%.2f")
                    slider("Highlights", value: \.highlights, range: -1...1, step: 0.01, format: "%.2f")
                    slider("Shadows", value: \.shadows, range: -1...1, step: 0.01, format: "%.2f")
                    slider("Whites", value: \.whites, range: -1...1, step: 0.01, format: "%.2f")
                    slider("Blacks", value: \.blacks, range: -1...1, step: 0.01, format: "%.2f")

                    sectionTitle("Colour")
                    slider("Saturation", value: \.saturation, range: 0...2, step: 0.01, format: "%.2f")

                    sectionTitle("Detail")
                    slider("Sharpness", value: \.sharpness, range: 0...1, step: 0.01, format: "%.2f")
                    slider("Luminance noise reduction", value: \.luminanceNoiseReduction, range: 0...1, step: 0.01, format: "%.2f")
                    slider("Colour noise reduction", value: \.colorNoiseReduction, range: 0...1, step: 0.01, format: "%.2f")

                    sectionTitle("Geometry")
                    HStack(spacing: 10) {
                        Button(state.isCropToolActive ? "Done Cropping" : "Crop / Straighten") {
                            state.setCropToolActive(!state.isCropToolActive)
                        }
                        .buttonStyle(.borderedProminent)
                        if state.adjustmentsDraft.hasGeometry {
                            Button("Reset Geometry") {
                                state.adjustmentsDraft.resetGeometry()
                                state.scheduleRefineRender()
                            }
                        }
                        Spacer()
                    }
                    if state.isCropToolActive {
                        Text("Drag the rectangle to move it, drag a corner or edge to resize, and drag the angle handle (or the slider) to straighten. The dimmed area falls outside the crop.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    slider("Straighten", value: \.straightenDegrees, range: -45...45, step: 0.1, format: "%.1f°")
                    boundSlider("Crop width", value: cropWidthBinding, range: 0.05...1, step: 0.01, format: "%.0f%%")
                    boundSlider("Crop height", value: cropHeightBinding, range: 0.05...1, step: 0.01, format: "%.0f%%")
                        .disabled(state.adjustmentsDraft.cropLockAspect)
                    HStack(spacing: 6) {
                        Text("Aspect:").font(.caption).foregroundStyle(.secondary)
                        Button("Original") { applyAspectPreset(targetAspect: nil) }
                        Button("1:1") { applyAspectPreset(targetAspect: 1) }
                        Button("4:5") { applyAspectPreset(targetAspect: 4.0 / 5.0) }
                        Button("3:2") { applyAspectPreset(targetAspect: 3.0 / 2.0) }
                        Button("16:9") { applyAspectPreset(targetAspect: 16.0 / 9.0) }
                    }
                    .controlSize(.small)
                    Toggle("Lock crop to camera aspect", isOn: cropLockBinding)
                        .help("Keeps the crop at the original frame aspect ratio. Unlock to crop width and height independently.")

                    HStack(spacing: 10) {
                        Button("Save Adjustments") { state.saveAdjustments() }
                            .buttonStyle(.borderedProminent)
                            .disabled(state.selectedAsset == nil)
                        Button("Reset") {
                            state.adjustmentsDraft = Adjustments()
                            state.scheduleRefineRender()
                        }
                        .disabled(state.selectedAsset == nil)
                    }
                }
                .padding(16)
            }
            .frame(minWidth: 280, idealWidth: 320)
        }
        .onAppear { state.scheduleRefineRender() }
        .onChange(of: state.adjustmentsDraft) { _, _ in state.scheduleRefineRender() }
    }

    private func slider(
        _ title: String,
        value keyPath: WritableKeyPath<Adjustments, Double>,
        range: ClosedRange<Double>,
        step: Double,
        format: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.callout)
                Spacer()
                Text(String(format: format, state.adjustmentsDraft[keyPath: keyPath]))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { state.adjustmentsDraft[keyPath: keyPath] },
                    set: { state.adjustmentsDraft[keyPath: keyPath] = $0 }
                ),
                in: range,
                step: step
            )
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .padding(.top, 6)
    }

    private func boundSlider(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        format: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.callout)
                Spacer()
                Text(String(format: format, value.wrappedValue * 100))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }

    /// Crop width editing. With the aspect lock on, height follows
    /// from the width and the current frame aspect; rendering enforces
    /// the same lock against the true frame, so the stored values and
    /// the effective values cannot diverge silently.
    /// Stored crop width/height are fractions of the straightened
    /// canvas. With the lock on, the other dimension follows from the
    /// effective rect (canvas aspect → camera aspect), so the stored
    /// values always match what renders.
    private var cropWidthBinding: Binding<Double> {
        Binding(
            get: { state.adjustmentsDraft.cropWidth },
            set: { newValue in
                state.adjustmentsDraft.cropWidth = newValue
                if state.adjustmentsDraft.cropLockAspect {
                    state.adjustmentsDraft.cropHeight = effectiveCropRect().height
                }
            }
        )
    }

    private var cropHeightBinding: Binding<Double> {
        Binding(
            get: { state.adjustmentsDraft.cropHeight },
            set: { newValue in
                state.adjustmentsDraft.cropHeight = newValue
                if state.adjustmentsDraft.cropLockAspect {
                    state.adjustmentsDraft.cropWidth = effectiveCropRect().width
                }
            }
        )
    }

    private var cropLockBinding: Binding<Bool> {
        Binding(
            get: { state.adjustmentsDraft.cropLockAspect },
            set: { newValue in
                state.adjustmentsDraft.cropLockAspect = newValue
                if newValue {
                    let rect = effectiveCropRect()
                    state.adjustmentsDraft.cropWidth = rect.width
                    state.adjustmentsDraft.cropHeight = rect.height
                }
            }
        )
    }

    private func effectiveCropRect() -> (x: Double, y: Double, width: Double, height: Double) {
        state.adjustmentsDraft.normalizedCropRect(
            canvasAspect: state.refineCanvasAspect,
            targetAspect: state.refineSourceAspect
        )
    }

    /// Fitted preview size (with the toolbar zoom applied), shared by
    /// the image and the crop overlay so they always align.
    private func fittedRefineSize(cgImage: CGImage, in container: CGSize) -> CGSize {
        guard cgImage.width > 0, cgImage.height > 0, container.width > 0, container.height > 0 else {
            return container
        }
        let fitScale = min(container.width / CGFloat(cgImage.width), container.height / CGFloat(cgImage.height))
        let scale = fitScale * CGFloat(state.refineZoomScale)
        return CGSize(width: CGFloat(cgImage.width) * scale, height: CGFloat(cgImage.height) * scale)
    }

    /// Aspect presets: the largest centred rectangle of the target
    /// pixel aspect inside the straightened canvas. `nil` = Original
    /// (camera aspect, lock restored). Manual rects are unlocked so
    /// the preset survives later width/height edits.
    private func applyAspectPreset(targetAspect: Double?) {
        var adjustments = state.adjustmentsDraft
        if let targetAspect {
            let canvasAspect = state.refineCanvasAspect
            if targetAspect > canvasAspect {
                adjustments.cropWidth = 1
                adjustments.cropHeight = canvasAspect / targetAspect
            } else {
                adjustments.cropHeight = 1
                adjustments.cropWidth = targetAspect / canvasAspect
            }
            adjustments.cropLockAspect = false
        } else {
            adjustments.cropWidth = 1
            adjustments.cropHeight = 1
            adjustments.cropLockAspect = true
        }
        adjustments.cropCenterX = 0.5
        adjustments.cropCenterY = 0.5
        state.adjustmentsDraft = adjustments
    }
}

/// Interactive crop rectangle over the Refine preview, shown only
/// while the crop tool is active (the preview then renders
/// straightened-but-uncropped). Drag inside to move, drag a
/// corner/edge handle to resize, drag the angle handle to straighten.
/// All edits write the normalized adjustments record; the aspect lock
/// targets the camera frame aspect against the straightened canvas.
private struct CropOverlayView: View {
    @ObservedObject var state: AppState
    @State private var dragMode: Mode?
    @State private var dragStart: Snapshot?
    @State private var straightenStart: Double?

    private enum Mode {
        case move, topLeft, top, topRight, left, right, bottomLeft, bottom, bottomRight
    }

    private struct Snapshot {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
        var startX: Double
        var startY: Double
    }

    private struct HandlePosition: Identifiable {
        var id: String
        var point: CGPoint
    }

    private var effectiveRect: (x: Double, y: Double, width: Double, height: Double) {
        state.adjustmentsDraft.normalizedCropRect(
            canvasAspect: state.refineCanvasAspect,
            targetAspect: state.refineSourceAspect
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let rect = effectiveRect
            let crop = CGRect(
                x: rect.x * Double(size.width),
                y: rect.y * Double(size.height),
                width: rect.width * Double(size.width),
                height: rect.height * Double(size.height)
            )
            ZStack(alignment: .topLeading) {
                // Dimmed outside-the-crop area (four strips).
                Color.black.opacity(0.5)
                    .frame(width: size.width, height: max(0, crop.minY))
                Color.black.opacity(0.5)
                    .frame(width: size.width, height: max(0, size.height - crop.maxY))
                    .offset(y: crop.maxY)
                Color.black.opacity(0.5)
                    .frame(width: max(0, crop.minX), height: crop.height)
                    .offset(y: crop.minY)
                Color.black.opacity(0.5)
                    .frame(width: max(0, size.width - crop.maxX), height: crop.height)
                    .offset(x: crop.maxX, y: crop.minY)

                // Rule-of-thirds grid.
                ForEach([1.0 / 3, 2.0 / 3], id: \.self) { fraction in
                    Rectangle()
                        .fill(Color.white.opacity(0.45))
                        .frame(width: 1, height: crop.height)
                        .offset(x: crop.minX + crop.width * CGFloat(fraction), y: crop.minY)
                    Rectangle()
                        .fill(Color.white.opacity(0.45))
                        .frame(width: crop.width, height: 1)
                        .offset(x: crop.minX, y: crop.minY + crop.height * CGFloat(fraction))
                }

                Rectangle()
                    .stroke(Color.white, lineWidth: 1.5)
                    .frame(width: crop.width, height: crop.height)
                    .offset(x: crop.minX, y: crop.minY)

                ForEach(handlePositions(in: crop)) { handle in
                    Rectangle()
                        .fill(Color.white)
                        .overlay(Rectangle().stroke(Color.black.opacity(0.6), lineWidth: 1))
                        .frame(width: 11, height: 11)
                        .offset(x: handle.point.x - 5.5, y: handle.point.y - 5.5)
                }

                // Straighten handle: horizontal drag rotates.
                Image(systemName: "angle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Color.black.opacity(0.6), in: Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1))
                    .position(x: crop.midX, y: min(crop.maxY + 22, size.height - 15))
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if straightenStart == nil {
                                    straightenStart = state.adjustmentsDraft.straightenDegrees
                                }
                                let start = straightenStart ?? 0
                                let degrees = start + Double(value.translation.width) * 0.05
                                state.adjustmentsDraft.straightenDegrees = min(45, max(-45, degrees))
                            }
                            .onEnded { _ in straightenStart = nil }
                    )
                    .help("Drag to straighten")
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(cropDragGesture(in: size, crop: crop))
        }
    }

    private func handlePositions(in crop: CGRect) -> [HandlePosition] {
        [
            HandlePosition(id: "tl", point: CGPoint(x: crop.minX, y: crop.minY)),
            HandlePosition(id: "t", point: CGPoint(x: crop.midX, y: crop.minY)),
            HandlePosition(id: "tr", point: CGPoint(x: crop.maxX, y: crop.minY)),
            HandlePosition(id: "l", point: CGPoint(x: crop.minX, y: crop.midY)),
            HandlePosition(id: "r", point: CGPoint(x: crop.maxX, y: crop.midY)),
            HandlePosition(id: "bl", point: CGPoint(x: crop.minX, y: crop.maxY)),
            HandlePosition(id: "b", point: CGPoint(x: crop.midX, y: crop.maxY)),
            HandlePosition(id: "br", point: CGPoint(x: crop.maxX, y: crop.maxY)),
        ]
    }

    private func mode(for point: CGPoint, crop: CGRect) -> Mode {
        let tolerance: CGFloat = 18
        func near(_ x: CGFloat, _ y: CGFloat) -> Bool {
            abs(point.x - x) <= tolerance && abs(point.y - y) <= tolerance
        }
        if near(crop.minX, crop.minY) { return .topLeft }
        if near(crop.maxX, crop.minY) { return .topRight }
        if near(crop.minX, crop.maxY) { return .bottomLeft }
        if near(crop.maxX, crop.maxY) { return .bottomRight }
        if abs(point.y - crop.minY) <= tolerance, point.x >= crop.minX - tolerance, point.x <= crop.maxX + tolerance { return .top }
        if abs(point.y - crop.maxY) <= tolerance, point.x >= crop.minX - tolerance, point.x <= crop.maxX + tolerance { return .bottom }
        if abs(point.x - crop.minX) <= tolerance, point.y >= crop.minY - tolerance, point.y <= crop.maxY + tolerance { return .left }
        if abs(point.x - crop.maxX) <= tolerance, point.y >= crop.minY - tolerance, point.y <= crop.maxY + tolerance { return .right }
        return .move
    }

    private func cropDragGesture(in size: CGSize, crop: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let location = CGPoint(
                    x: min(max(value.location.x, 0), size.width),
                    y: min(max(value.location.y, 0), size.height)
                )
                if dragMode == nil {
                    dragMode = mode(for: value.startLocation, crop: crop)
                    let rect = effectiveRect
                    dragStart = Snapshot(
                        x: rect.x, y: rect.y, width: rect.width, height: rect.height,
                        startX: Double(value.startLocation.x / size.width),
                        startY: Double(value.startLocation.y / size.height)
                    )
                }
                guard let mode = dragMode, let start = dragStart else { return }
                let nx = Double(location.x / size.width)
                let ny = Double(location.y / size.height)
                if mode == .move {
                    let centerX = min(max(start.x + start.width / 2 + (nx - start.startX), start.width / 2), 1 - start.width / 2)
                    let centerY = min(max(start.y + start.height / 2 + (ny - start.startY), start.height / 2), 1 - start.height / 2)
                    state.adjustmentsDraft.cropCenterX = centerX
                    state.adjustmentsDraft.cropCenterY = centerY
                    return
                }
                applyResize(mode: mode, start: start, nx: nx, ny: ny)
            }
            .onEnded { _ in
                dragMode = nil
                dragStart = nil
            }
    }

    private func applyResize(mode: Mode, start: Snapshot, nx: Double, ny: Double) {
        var left = start.x
        var top = start.y
        var right = start.x + start.width
        var bottom = start.y + start.height

        let movesLeft = mode == .topLeft || mode == .left || mode == .bottomLeft
        let movesRight = mode == .topRight || mode == .right || mode == .bottomRight
        let movesTop = mode == .topLeft || mode == .top || mode == .topRight
        let movesBottom = mode == .bottomLeft || mode == .bottom || mode == .bottomRight

        if movesLeft { left = nx }
        if movesRight { right = nx }
        if movesTop { top = ny }
        if movesBottom { bottom = ny }

        var width = right - left
        var height = bottom - top

        if state.adjustmentsDraft.cropLockAspect {
            // Pixel aspect target/source ⇒ width/height fraction ratio.
            let ratio = state.refineSourceAspect / max(state.refineCanvasAspect, 0.01)
            if mode == .top || mode == .bottom {
                width = height * ratio
            } else if mode == .left || mode == .right {
                height = width / ratio
            } else if abs(width - start.width) >= abs(height - start.height) {
                height = width / ratio
            } else {
                width = height * ratio
            }
            if movesLeft { left = right - width }
            if movesRight { right = left + width }
            if movesTop { top = bottom - height }
            if movesBottom { bottom = top + height }
        }

        if width < 0.05 {
            width = 0.05
            if state.adjustmentsDraft.cropLockAspect {
                height = width / (state.refineSourceAspect / max(state.refineCanvasAspect, 0.01))
            }
            if movesLeft { left = right - width }
            if movesRight { right = left + width }
        }
        if height < 0.05 {
            height = 0.05
            if state.adjustmentsDraft.cropLockAspect {
                width = height * (state.refineSourceAspect / max(state.refineCanvasAspect, 0.01))
            }
            if movesTop { top = bottom - height }
            if movesBottom { bottom = top + height }
        }

        // Keep the rectangle inside the canvas by shifting.
        if left < 0 { right -= left; left = 0 }
        if top < 0 { bottom -= top; top = 0 }
        if right > 1 { left -= right - 1; right = 1 }
        if bottom > 1 { top -= bottom - 1; bottom = 1 }

        state.adjustmentsDraft.cropWidth = min(1, max(0.05, right - left))
        state.adjustmentsDraft.cropHeight = min(1, max(0.05, bottom - top))
        state.adjustmentsDraft.cropCenterX = (left + right) / 2
        state.adjustmentsDraft.cropCenterY = (top + bottom) / 2
    }
}

// MARK: - Metadata section

private struct MetadataSectionView: View {
    @ObservedObject var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Metadata").font(.headline)
                if let asset = state.selectedAsset {
                    Text("\(asset.filename) · \(state.volumeName(for: asset))")
                        .foregroundStyle(.secondary)
                    MetadataFieldsView(state: state)
                    Text("RAW originals keep metadata in an XMP sidecar; JPEG/TIFF originals carry it embedded. Unknown fields from other tools are preserved verbatim, and every write is atomic with a backup — an original is never silently overwritten.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Select a photo in Browse to edit its metadata.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .frame(maxWidth: 640, alignment: .leading)
        }
    }
}

// MARK: - Export

private struct ExportSectionView: View {
    @ObservedObject var state: AppState
    @State private var selectedPresetID: String?
    @State private var destinationURL: URL?

    private var selectedPreset: ExportPreset? {
        guard let selectedPresetID else { return state.exportPresets.first }
        return state.exportPresets.first { $0.id == selectedPresetID }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Export & Delivery").font(.headline)
                Text("Exports are verified JPEGs with embedded XMP. When a size cap is set, encoding searches quality from high to the preset floor and reports honestly if even the floor exceeds the cap.")
                    .foregroundStyle(.secondary)

                Picker("Preset", selection: Binding(
                    get: { selectedPreset?.id ?? "" },
                    set: { selectedPresetID = $0.isEmpty ? nil : $0 }
                )) {
                    ForEach(state.exportPresets) { preset in
                        Text(presetSummary(preset)).tag(preset.id)
                    }
                }
                .frame(maxWidth: 420)

                HStack(spacing: 10) {
                    Text(destinationURL?.path ?? "No destination chosen")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Button("Choose Folder…") {
                        if let picked = state.pickFolder(prompt: "Export Here", createDirectories: true) {
                            destinationURL = picked
                            UserDefaults.standard.set(picked.path, forKey: "exportDestinationPath")
                        }
                    }
                }

                TextField("Filename template (optional)", text: $state.exportFilenameTemplate)
                    .frame(maxWidth: 420)
                Text("Tokens: {name} original name, {seq} 0001…, {date} YYYY-MM-DD, {ext} jpg. Blank keeps original filenames.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if state.isExporting {
                    HStack(spacing: 10) {
                        ProgressView(value: Double(state.exportCompleted), total: Double(max(state.exportTotal, 1)))
                            .frame(maxWidth: 300)
                        Text("\(state.exportCompleted) of \(state.exportTotal)")
                        Button("Cancel Export", role: .destructive) { state.cancelExport() }
                    }
                }

                Button(state.batchAssets.isEmpty ? "Export Selected Photo" : "Export \(state.batchAssets.count) Photos") {
                    if let preset = selectedPreset, let destination = destinationURL {
                        state.exportSelected(preset: preset, destination: destination)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled((state.selectedAsset == nil && state.batchAssets.isEmpty) || selectedPreset == nil || destinationURL == nil || state.isExporting)

                if let report = state.exportReport {
                    Divider()
                    Text("Last export").font(.subheadline.bold())
                    ForEach(report.results) { result in
                        HStack(spacing: 8) {
                            Image(systemName: result.status == "exported" ? "checkmark.circle" : "exclamationmark.triangle")
                                .foregroundStyle(result.status == "exported" ? Color.green : Color.orange)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(result.filename).fontWeight(.medium)
                                Text("\(result.status) — \(result.message)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 680, alignment: .leading)
            .onAppear {
                if selectedPresetID == nil { selectedPresetID = state.exportPresets.first?.id }
                if destinationURL == nil, let saved = UserDefaults.standard.string(forKey: "exportDestinationPath") {
                    destinationURL = URL(fileURLWithPath: saved)
                }
            }
        }
    }

    private func presetSummary(_ preset: ExportPreset) -> String {
        if preset.isFullSizeJPEG100 {
            return "\(preset.name) · full size · JPEG 100%"
        }
        var parts = [preset.name]
        if let maxBytes = preset.maxBytes {
            parts.append("≤ \(byteString(maxBytes))")
        }
        parts.append("quality floor \(Int((preset.qualityFloor * 100).rounded()))%")
        if let maxDimension = preset.maxDimension {
            parts.append("max \(maxDimension)px")
        } else {
            parts.append("full size")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Settings

// MARK: - Import review (Browse during import)

private struct ImportReviewView: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Import — review \(state.importSourceLabel)").font(.headline)
                            Spacer()
                            Button("Exit Review") { state.exitImportReview() }
                        }
                        Picker("Photos", selection: $state.importFileTypeFilter) {
                            ForEach(ImportFileTypeFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented).frame(maxWidth: 420)
                        HStack(spacing: 8) {
                            Button("Select All Shown") { state.selectAllImportCandidates() }
                            Button("Select None") { state.deselectAllImportCandidates() }
                            Button("Deselect Already Imported") { state.deselectAlreadyImported() }
                            Spacer()
                            Text("\(state.importSelectedIDs.count) of \(state.importCandidates.count) selected · \(byteString(state.importSelectedBytes))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                    Divider()
                    ScrollView {
                        if state.importFilteredCandidates.isEmpty {
                            Text("No photos match this filter on \(state.importSourceLabel).")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 200)
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 14) {
                                ForEach(state.importFilteredCandidates) { candidate in
                                    ImportCandidateCell(state: state, candidate: candidate, isSelected: state.importSelectedIDs.contains(candidate.id))
                                }
                            }
                            .padding(12)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Destination").font(.headline)
                        Picker("Mode", selection: $state.importMode) {
                            ForEach(ImportMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        if state.importMode == .copyToLibrary {
                            HStack(spacing: 8) {
                                TextField("Destination folder", text: $state.importDestinationPath)
                                    .textFieldStyle(.roundedBorder)
                                Button("Choose…") { state.chooseImportDestination() }
                                    .controlSize(.small)
                            }
                            if !state.importDestinationHistory.isEmpty {
                                Menu("Recent destinations") {
                                    ForEach(state.importDestinationHistory, id: \.self) { path in
                                        Button(path) { state.importDestinationPath = path }
                                    }
                                }
                                .controlSize(.small)
                            }
                            Text("Organize into:").font(.caption).foregroundStyle(.secondary)
                            Picker("Organize into", selection: $state.importOrganizeKind) {
                                ForEach(ImportOrganizeKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            if state.importOrganizeKind == .subfolder {
                                TextField("Subfolder name", text: $state.importSubfolderName)
                                    .textFieldStyle(.roundedBorder)
                            }
                        } else {
                            Text("Add in Place — files stay where they are; only catalog references are added.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Toggle("Open Cull after import", isOn: $state.goToCullAfterImport)
                        Divider()
                        LabeledContent("Selected", value: "\(state.importSelectedIDs.count) photo(s)")
                        LabeledContent("Selected size", value: byteString(state.importSelectedBytes))
                        LabeledContent("Already imported", value: "\(state.importCandidates.filter { $0.alreadyImported }.count)")
                        Text("Copies are SHA-256 verified after writing. Originals are never modified, moved or deleted.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(14)
                }
                .frame(minWidth: 250, idealWidth: 290, maxWidth: 340, maxHeight: .infinity)
            }
            Divider()
            HStack(spacing: 12) {
                if state.importMode == .copyToLibrary {
                    Text("To: \(state.importDestinationPath) · \(organizeSummary)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text("Add in Place — files stay where they are; only catalog references are added.")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if state.isImporting {
                    ProgressView(value: Double(state.importCompleted), total: Double(max(state.importTotal, 1)))
                        .frame(width: 160)
                    Text("\(state.importCompleted)/\(state.importTotal)")
                    Button("Cancel", role: .destructive) { state.cancelImport() }
                }
                Button(state.importMode == .copyToLibrary ? "Copy \(state.importSelectedIDs.count) Photos" : "Add \(state.importSelectedIDs.count) Photos") {
                    state.performImportCopy()
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.importSelectedIDs.isEmpty || state.isImporting)
            }
            .padding(12)
        }
    }

    private var organizeSummary: String {
        switch state.importOrganizeKind {
        case .none: return "destination folder only"
        case .byDate: return "date folders"
        case .subfolder: return "subfolder '\(state.importSubfolderName)'"
        }
    }
}

private struct ImportCandidateCell: View {
    @ObservedObject var state: AppState
    let candidate: ImportCandidate
    let isSelected: Bool
    @State private var image: NSImage?

    var body: some View {
        Button { state.toggleImportSelection(candidate) } label: {
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor))
                    if let image {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: "photo").font(.title3).foregroundStyle(.secondary)
                    }
                    VStack {
                        HStack {
                            Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            Spacer()
                            Text(candidate.kind.isRaw ? "RAW" : candidate.fileExtension.uppercased())
                                .font(.caption2.bold())
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.black.opacity(0.55), in: Capsule())
                                .foregroundStyle(.white)
                        }
                        Spacer()
                        if candidate.alreadyImported {
                            HStack {
                                Label("Already Imported", systemImage: "checkmark.circle.fill")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Color.green.opacity(0.85), in: Capsule())
                                    .foregroundStyle(.white)
                                Spacer()
                            }
                        }
                    }
                    .padding(6)
                }
                .frame(height: 120)
                .clipped()
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 2))
                Text(candidate.filename).font(.caption).lineLimit(1)
                Text(byteString(candidate.fileSize)).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .task { if image == nil { image = state.importThumbnail(for: candidate) } }
    }
}

private struct SettingsSectionView: View {
    @ObservedObject var state: AppState

    private var rustChecksum: String {
        String(RustBridge.batchChecksum([Data("PHOTO".utf8)]), radix: 16, uppercase: true)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Catalog").font(.headline)
                LabeledContent("Database", value: state.catalogPath)
                    .font(.callout)
                LabeledContent("Catalog", value: state.catalogName)
                HStack(spacing: 10) {
                    Button("Create New Catalog…") { state.createCatalog() }
                    Button("Open Catalog…") { state.openCatalog() }
                    Button("Use Default Catalog") { state.useDefaultCatalog() }
                        .disabled(state.catalogPath == state.defaultCatalogPath)
                }
                if !state.recentCatalogPaths.isEmpty {
                    HStack(spacing: 8) {
                        Text("Recent catalogs:").font(.caption).foregroundStyle(.secondary)
                        ForEach(state.recentCatalogPaths, id: \.self) { path in
                            Button(URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent) {
                                state.openCatalog(at: path)
                            }
                            .buttonStyle(.link).font(.caption)
                        }
                    }
                }
                HStack(spacing: 10) {
                    Button("Verify Integrity") { state.checkIntegrity() }
                    Button("Back Up Catalog…") { state.backupCatalog() }
                    if let integrity = state.integrityResult {
                        Text("Integrity: \(integrity)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 10) {
                    Button("Keyboard Shortcuts…") { state.isKeyboardShortcutsPresented = true }
                    Text("Browse/Cull are keyboard-first: arrows move, Space enlarges, Shift+1–5 rates.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Divider()
                Text("Preview cache").font(.headline)
                Text("Persistent embedded-preview cache: previously browsed assignments reopen without regenerating previews, and previews stay available while a volume is disconnected. The cache never replaces originals.")
                    .foregroundStyle(.secondary)
                LabeledContent("Directory", value: state.cacheDirectoryPath)
                LabeledContent("Size on disk", value: byteString(state.cacheSizeBytes))
                HStack(spacing: 8) {
                    TextField("Limit (MB, 0 = unlimited)", value: $state.cacheLimitMB, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                    Button("Choose Directory…") {
                        if let url = state.pickFolder(prompt: "Cache Here", createDirectories: true) {
                            state.setCacheDirectory(url)
                        }
                    }
                    Button("Clear Cache", role: .destructive) { state.clearPreviewCache() }
                    Spacer()
                }
                .onChange(of: state.cacheLimitMB) { _, newValue in state.setCacheLimitMB(newValue) }

                Divider()
                Text("Camera bodies").font(.headline)
                Text("Photos whose EXIF make/model match a body here are linked to it automatically at scan time.")
                    .foregroundStyle(.secondary)
                ForEach(state.cameraBodies) { body in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(body.make) \(body.model)").fontWeight(.medium)
                            if let nickname = body.nickname {
                                Text(nickname).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Remove", role: .destructive) { state.deleteCameraBody(body) }
                    }
                }
                HStack(spacing: 8) {
                    TextField("Make", text: $state.newBodyMake).textFieldStyle(.roundedBorder)
                    TextField("Model", text: $state.newBodyModel).textFieldStyle(.roundedBorder)
                    TextField("Nickname (optional)", text: $state.newBodyNickname).textFieldStyle(.roundedBorder)
                    Button("Add Body") { state.addCameraBody() }
                        .buttonStyle(.borderedProminent)
                }

                Divider()
                Text("RAW resource packs").font(.headline)
                Text("Optional ICC/DCP/camera resources (≤ 50 MB). A subject and licence reference are required; every import is SHA-256 recorded in the catalog.")
                    .foregroundStyle(.secondary)
                ForEach(state.resourcePacks) { pack in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(pack.kind) · \(pack.subject)").fontWeight(.medium)
                            Text("\(pack.status) · \(pack.licenceRef)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove", role: .destructive) { state.deleteResourcePack(pack) }
                    }
                }
                HStack(spacing: 8) {
                    Picker("Kind", selection: $state.packKind) {
                        Text("ICC profile").tag("icc")
                        Text("DCP profile").tag("dcp")
                        Text("JSON data").tag("json")
                        Text("XMP data").tag("xmp")
                        Text("Text").tag("txt")
                    }
                    .frame(width: 150)
                    TextField("Subject (camera/lens)", text: $state.packSubject).textFieldStyle(.roundedBorder)
                    TextField("Licence / source reference", text: $state.packLicence).textFieldStyle(.roundedBorder)
                    Button("Import File…") { state.importResourcePack() }
                        .buttonStyle(.borderedProminent)
                }

                Divider()
                Text("Diagnostics").font(.headline)
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 24, verticalSpacing: 4) {
                    GridRow {
                        Text("Rust bridge ABI").foregroundStyle(.secondary)
                        Text("\(RustBridge.abiVersion)")
                    }
                    GridRow {
                        Text("Rust batch checksum (\"PHOTO\")").foregroundStyle(.secondary)
                        Text(rustChecksum).font(.system(.body, design: .monospaced))
                    }
                    GridRow {
                        Text("Full decodes this session").foregroundStyle(.secondary)
                        Text("\(DecodeCounter.shared.value)")
                    }
                }
                .font(.callout)
            }
            .padding(16)
            .frame(maxWidth: 760, alignment: .leading)
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(
            AppState(
                catalogURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("PHOTO-Preview.sqlite3")
            )
        )
}
