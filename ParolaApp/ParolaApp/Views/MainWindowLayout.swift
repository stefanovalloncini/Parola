import CoreGraphics

enum MainWindowLayout {
    static let minimumWidth: CGFloat = 920
    static let minimumHeight: CGFloat = 600

    static let sidebarMinWidth: CGFloat = 220
    static let sidebarIdealWidth: CGFloat = 240
    static let sidebarMaxWidth: CGFloat = 310

    /// What a page beside an inspector asks of the split view. macOS 27.0 counts the sidebar twice there and hangs or crashes when the window is narrower than the sum: https://developer.apple.com/forums/thread/836901
    static let pageFloor: CGFloat = 0
    /// Goes with `pageFloor`: measured at no width, a title stands one word to a line and asks for more height than the window has.
    static let pageHeightFloor: CGFloat = 0
    static let transcriptMinWidth: CGFloat = 280
    static let inspectorWidth: CGFloat = 300
    static let dividerWidth: CGFloat = 1

    static let batchQueueMinWidth: CGFloat = 280
    static let batchExportPaneWidth: CGFloat = 300

    static let transcriptReadableWidth: CGFloat = 520

    /// Panes narrower than this fold the inspector away instead of squeezing the reading column.
    static var inspectorCollapseWidth: CGFloat {
        transcriptReadableWidth + dividerWidth + inspectorWidth
    }

    static var transcriptPaneMinWidth: CGFloat {
        transcriptMinWidth + dividerWidth + inspectorWidth
    }

    static var batchPaneMinWidth: CGFloat {
        batchQueueMinWidth + dividerWidth + batchExportPaneWidth
    }

    static var narrowestPaneWidth: CGFloat {
        min(transcriptMinWidth, batchQueueMinWidth)
    }
}
