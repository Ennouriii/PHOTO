import Foundation

/// Pure keyboard-shortcut translation for the Browse/Cull/Refine workflow.
///
/// The translator deliberately knows nothing about AppKit or SwiftUI: it
/// receives a normalized key event plus a context describing where the
/// event occurred, and returns the semantic action the app should perform.
/// That keeps shortcut routing unit-testable without a running UI and in
/// one auditable place, so shortcuts cannot silently conflict.
public struct ShortcutModifiers: Equatable, Sendable {
    public var shift: Bool
    public var command: Bool
    public var control: Bool
    public var option: Bool

    public init(shift: Bool = false, command: Bool = false, control: Bool = false, option: Bool = false) {
        self.shift = shift
        self.command = command
        self.control = control
        self.option = option
    }

    public var hasCommandOrControlOrOption: Bool { command || control || option }
}

public struct ShortcutKeyEvent: Equatable, Sendable {
    public var keyCode: UInt16
    public var characters: String
    public var modifiers: ShortcutModifiers

    public init(keyCode: UInt16, characters: String = "", modifiers: ShortcutModifiers = ShortcutModifiers()) {
        self.keyCode = keyCode
        self.characters = characters
        self.modifiers = modifiers
    }
}

public struct ShortcutContext: Equatable, Sendable {
    public var section: WorkflowSection
    public var isTextEditing: Bool
    public var hasSelectedAsset: Bool
    public var isLoupePresented: Bool
    public var isImportReview: Bool
    /// True when an AppKit adjustment control (slider/stepper) owns the
    /// keyboard, so plain arrows must keep adjusting that control.
    public var preservesControlArrows: Bool

    public init(
        section: WorkflowSection,
        isTextEditing: Bool = false,
        hasSelectedAsset: Bool = false,
        isLoupePresented: Bool = false,
        isImportReview: Bool = false,
        preservesControlArrows: Bool = false
    ) {
        self.section = section
        self.isTextEditing = isTextEditing
        self.hasSelectedAsset = hasSelectedAsset
        self.isLoupePresented = isLoupePresented
        self.isImportReview = isImportReview
        self.preservesControlArrows = preservesControlArrows
    }
}

public enum ShortcutAction: Equatable, Sendable {
    case none
    case previousPhoto(extendSelection: Bool)
    case nextPhoto(extendSelection: Bool)
    case previousRow(extendSelection: Bool)
    case nextRow(extendSelection: Bool)
    case toggleLoupe
    case toggleZoom
    case toggleBatchSelection
    case setRating(Int?)
    case togglePick
    case toggleReject
    case openRefine
    case escape
    case saveRefineAdjustments
    case resetRefineAdjustments
    case zoomIn
    case zoomOut
    case resetZoom
}

public enum KeyboardShortcutTranslator {
    // ANSI virtual key codes (NSEvent.keyCode).
    private static let keyEscape: UInt16 = 53
    private static let keySpace: UInt16 = 49
    private static let keyReturn: UInt16 = 36
    private static let keyPadEnter: UInt16 = 76
    private static let keyLeft: UInt16 = 123
    private static let keyRight: UInt16 = 124
    private static let keyDown: UInt16 = 125
    private static let keyUp: UInt16 = 126
    private static let keyE: UInt16 = 14
    private static let keyR: UInt16 = 15
    private static let keyS: UInt16 = 1
    private static let keyPlus: UInt16 = 24
    private static let keyMinus: UInt16 = 27
    private static let keyZero: UInt16 = 29

    private static let shiftedDigitRatings: [UInt16: Int?] = [
        18: 1, // Shift+1
        19: 2, // Shift+2
        20: 3, // Shift+3
        21: 4, // Shift+4
        23: 5, // Shift+5
        29: nil, // Shift+0 clears the rating
    ]

    private static let shiftedDigitCharacters: [String: Int?] = [
        "!": 1, "@": 2, "#": 3, "$": 4, "%": 5, ")": nil,
    ]

    public static func action(for event: ShortcutKeyEvent, context: ShortcutContext) -> ShortcutAction {
        let browseLike = context.section == .browse || context.section == .cull
        let photoSection = browseLike || context.section == .refine

        if event.keyCode == keyEscape {
            if context.isTextEditing { return .none }
            return (context.isLoupePresented || context.section == .refine) ? ShortcutAction.escape : ShortcutAction.none
        }

        if context.isTextEditing {
            // Never steal plain keystrokes from a text field. Cmd+S in
            // Refine is unambiguous and does not edit text, so it stays.
            if context.section == .refine, event.modifiers.command, !event.modifiers.control,
               !event.modifiers.option, !event.modifiers.shift, event.keyCode == keyS {
                return .saveRefineAdjustments
            }
            return .none
        }

        if event.modifiers.hasCommandOrControlOrOption {
            guard event.modifiers.command, !event.modifiers.control, !event.modifiers.option else { return .none }
            if event.keyCode == keyS, !event.modifiers.shift {
                return context.section == .refine ? ShortcutAction.saveRefineAdjustments : ShortcutAction.none
            }
            if event.keyCode == keyR, event.modifiers.shift {
                return context.section == .refine ? ShortcutAction.resetRefineAdjustments : ShortcutAction.none
            }
            if event.keyCode == keyE, !event.modifiers.shift {
                return browseLike && context.hasSelectedAsset ? ShortcutAction.openRefine : ShortcutAction.none
            }
            if event.keyCode == keyPlus {
                return (context.isLoupePresented || context.section == .refine) ? ShortcutAction.zoomIn : ShortcutAction.none
            }
            if event.keyCode == keyMinus {
                return (context.isLoupePresented || context.section == .refine) ? ShortcutAction.zoomOut : ShortcutAction.none
            }
            if event.keyCode == keyZero, !event.modifiers.shift {
                return (context.isLoupePresented || context.section == .refine) ? ShortcutAction.resetZoom : ShortcutAction.none
            }
            return .none
        }

        if context.isImportReview || !photoSection || !context.hasSelectedAsset {
            return .none
        }

        let extend = event.modifiers.shift
        switch event.keyCode {
        case keyLeft:
            return context.preservesControlArrows ? ShortcutAction.none : ShortcutAction.previousPhoto(extendSelection: extend)
        case keyRight:
            return context.preservesControlArrows ? ShortcutAction.none : ShortcutAction.nextPhoto(extendSelection: extend)
        case keyUp:
            return context.preservesControlArrows ? ShortcutAction.none : ShortcutAction.previousRow(extendSelection: extend)
        case keyDown:
            return context.preservesControlArrows ? ShortcutAction.none : ShortcutAction.nextRow(extendSelection: extend)
        case keySpace:
            if browseLike { return ShortcutAction.toggleLoupe }
            return ShortcutAction.toggleZoom
        case keyReturn, keyPadEnter:
            return browseLike ? ShortcutAction.openRefine : ShortcutAction.none
        default:
            break
        }

        if extend {
            if let rating = shiftedDigitRatings[event.keyCode] {
                return ShortcutAction.setRating(rating)
            }
            if let rating = shiftedDigitCharacters[event.characters] {
                return ShortcutAction.setRating(rating)
            }
        }

        switch event.characters.lowercased() {
        case "x":
            return ShortcutAction.toggleBatchSelection
        case "p":
            return ShortcutAction.togglePick
        case "r":
            return ShortcutAction.toggleReject
        default:
            return ShortcutAction.none
        }
    }
}

/// Pure index/selection mathematics behind keyboard and mouse selection,
/// kept separate from AppState so the rules can be tested exhaustively.
public enum PhotoSelectionNavigator {
    public static func columnCount(containerWidth: Double, minimumItemWidth: Double, spacing: Double, horizontalPadding: Double) -> Int {
        let available = max(0, containerWidth - horizontalPadding)
        let step = minimumItemWidth + spacing
        guard step > 0 else { return 1 }
        return max(1, Int((available + spacing) / step))
    }

    public static func targetIndex(currentIndex: Int?, offset: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let currentIndex else { return offset >= 0 ? 0 : count - 1 }
        return min(max(currentIndex + offset, 0), count - 1)
    }

    public static func navigationSelection(
        visibleIDs: [String],
        currentID: String?,
        targetID: String,
        extendSelection: Bool,
        existingSelection: Set<String>,
        anchorID: String?
    ) -> (selection: Set<String>, anchorID: String?) {
        guard extendSelection else { return ([targetID], targetID) }

        let anchor: String
        if let anchorID, visibleIDs.contains(anchorID) {
            anchor = anchorID
        } else if let currentID, visibleIDs.contains(currentID) {
            anchor = currentID
        } else {
            anchor = targetID
        }

        guard let anchorIndex = visibleIDs.firstIndex(of: anchor),
              let targetIndex = visibleIDs.firstIndex(of: targetID) else {
            return ([targetID], targetID)
        }
        let lower = min(anchorIndex, targetIndex)
        let upper = max(anchorIndex, targetIndex)
        return (Set(visibleIDs[lower...upper]), anchor)
    }

    public static func toggledSelection(_ selection: Set<String>, targetID: String) -> Set<String> {
        var result = selection
        if result.contains(targetID) {
            result.remove(targetID)
        } else {
            result.insert(targetID)
        }
        return result
    }
}

/// The documented shortcut map, shown in Help → Keyboard Shortcuts.
/// Kept next to the translator so documentation cannot drift from code.
public enum KeyboardShortcutDocumentation {
    public struct Row: Identifiable, Sendable {
        public var id: String { action }
        public var action: String
        public var keys: String
        public var notes: String

        public init(action: String, keys: String, notes: String) {
            self.action = action
            self.keys = keys
            self.notes = notes
        }
    }

    public static let rows: [Row] = [
        Row(action: "Previous / next photo", keys: "← / →", notes: "Shift extends the batch selection"),
        Row(action: "Previous / next row", keys: "↑ / ↓", notes: "Contact-sheet rows; Shift extends selection"),
        Row(action: "Large preview (loupe)", keys: "Space", notes: "Browse and Cull; Space again returns to the contact sheet. The focused photo does not change."),
        Row(action: "Add / remove from batch", keys: "X", notes: "Also ⌘-click a thumbnail; Shift-click selects the range from the anchor photo"),
        Row(action: "Rate 1–5 stars", keys: "Shift+1 … Shift+5", notes: "Applies immediately — to the batch when the focused photo is in it, otherwise to the focused photo"),
        Row(action: "Clear rating", keys: "Shift+0", notes: ""),
        Row(action: "Toggle Pick", keys: "P", notes: "Catalog flag; applied immediately like ratings"),
        Row(action: "Toggle Reject", keys: "R", notes: "Catalog flag, round-trips to XMP Rating −1 on write"),
        Row(action: "Open in Refine", keys: "Return or ⌘E", notes: ""),
        Row(action: "Return to Browse", keys: "Esc", notes: "From the loupe or Refine"),
        Row(action: "Save Refine adjustments", keys: "⌘S", notes: "Refine module"),
        Row(action: "Reset Refine adjustments", keys: "⌘⇧R", notes: "Refine module; resets the draft, originals are never modified"),
        Row(action: "Zoom preview", keys: "⌘+ / ⌘− / ⌘0", notes: "Loupe and Refine; ⌘0 resets to fit"),
        Row(action: "Keyboard Shortcuts help", keys: "⌘⇧?", notes: "This list"),
    ]
}
