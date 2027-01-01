import Foundation

/// A display-only description of one planned architectural module.
///
/// M1 intentionally contains no feature implementations beyond compile and
/// linkage smoke checks. These definitions keep the approved module map
/// visible in the running skeleton without implying completed subsystems.
public struct ModuleDefinition: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let responsibility: String

    public init(id: String, name: String, responsibility: String) {
        self.id = id
        self.name = name
        self.responsibility = responsibility
    }
}

public enum ModuleStatus {
    public static let all: [ModuleDefinition] = [
        ModuleDefinition(
            id: "app-shell",
            name: "AppShell",
            responsibility: "SwiftUI windows and settings shell"
        ),
        ModuleDefinition(
            id: "contact-sheet",
            name: "ContactSheetUI",
            responsibility: "AppKit contact sheet and keyboard culling"
        ),
        ModuleDefinition(
            id: "catalog",
            name: "Catalog",
            responsibility: "SQLite catalog, migrations, and backups"
        ),
        ModuleDefinition(
            id: "ingest",
            name: "Ingest",
            responsibility: "Folder scans and verified copy-ingest"
        ),
        ModuleDefinition(
            id: "browse-pipeline",
            name: "BrowsePipeline",
            responsibility: "Embedded previews and fast metadata reads"
        ),
        ModuleDefinition(
            id: "refine-pipeline",
            name: "RefinePipeline",
            responsibility: "Non-destructive RAW rendering engines"
        ),
        ModuleDefinition(
            id: "metadata-service",
            name: "MetadataService",
            responsibility: "Sidecars and round-trip-safe metadata writes"
        ),
        ModuleDefinition(
            id: "relink-service",
            name: "RelinkService",
            responsibility: "External-volume identity and scored relinking"
        ),
        ModuleDefinition(
            id: "export-service",
            name: "ExportService",
            responsibility: "Verified delivery and maximum-JPEG-size search"
        ),
        ModuleDefinition(
            id: "camera-support",
            name: "CameraSupport",
            responsibility: "User-configured bodies and resource packs"
        ),
        ModuleDefinition(
            id: "rust-bridge",
            name: "RustBridge",
            responsibility: "Benchmark-gated batch operations only"
        ),
    ]
}
