import AppKit

/// Shared layout metrics used by both `DaVinciKit` and `BrowserPane`.
///
/// `BrowserPane` cannot import `DaVinciKit`, so shared spacing, radii, heights
/// and browser chrome metrics live here as the single source of truth.
/// `DesignTokens` re-exports these values so chrome across the app stays on one
/// rhythm. See `docs/design.md` section 2.
public enum ChromeMetrics {
    // MARK: Spacing

    public enum Space {
        public static let xxs: CGFloat = 2
        public static let xs: CGFloat = 4
        public static let s: CGFloat = 6
        public static let m: CGFloat = 8
        public static let l: CGFloat = 12
        public static let xl: CGFloat = 16
        public static let xxl: CGFloat = 20
        public static let xxxl: CGFloat = 24
        public static let huge: CGFloat = 32
    }

    // MARK: Radii

    public enum Radius {
        public static let control: CGFloat = 6
        public static let window: CGFloat = 16
        /// Pane corner, concentric with the window at the pane inset.
        public static let pane: CGFloat = 10
        /// A floating overlay: find bar, toast, failure and status.
        public static let overlay: CGFloat = 12
        /// Pills only.
        public static func capsule(height: CGFloat) -> CGFloat { height / 2 }
    }

    // MARK: Heights

    public enum Height {
        /// The pane header row. All panes share it: the measured window
        /// buttons set the row centre, and the header is twice that centre
        /// until AppKit reports a different frame.
        public static let paneHeader: CGFloat = 40
        /// A pane header control's square box. The four controls plus their
        /// spacing fit the minimum pane width.
        public static let paneControl: CGFloat = 22
        public static let row: CGFloat = 28
        /// A Settings sidebar row.
        public static let settingsRow: CGFloat = 32
        /// A glass modal's result row (quick connect and the palette): one
        /// line of title text. About 8% taller than a standard row, rounded to
        /// whole points.
        public static let modalRow: CGFloat = 30
        /// A glass modal's field row. Its fill spans the whole row; the
        /// borderless field's own fitting height is only its text.
        public static let modalField: CGFloat = 32
        public static let toast: CGFloat = 32
        /// A pane's layout slot must keep this height: header, content gap,
        /// padding and about six terminal rows. The width minimum lives in
        /// `Size`, and both clamp a divider.
        public static let paneMinimumHeight: CGFloat = 160
    }

    // MARK: Browser chrome

    /// Layout metrics for browser pane toolbars, bars, authentication sheets
    /// and failure overlays.
    public enum Browser {
        /// Space between toolbar buttons and the address field.
        public static let toolbarSpacing: CGFloat = Space.s
        /// Horizontal inset inside the browser's auxiliary bars.
        public static let barHorizontalInset: CGFloat = 10
        /// Insets around the browser toolbar.
        public static var toolbarInsets: NSEdgeInsets {
            NSEdgeInsets(top: Space.s, left: Space.m, bottom: Space.s, right: Space.m)
        }
        /// Insets around the browser limitations bar.
        public static var limitsBarInsets: NSEdgeInsets {
            NSEdgeInsets(
                top: Space.s,
                left: barHorizontalInset,
                bottom: Space.s,
                right: barHorizontalInset
            )
        }
        /// Insets around the browser find and downloads bars.
        public static var barInsets: NSEdgeInsets {
            NSEdgeInsets(
                top: Space.xs,
                left: barHorizontalInset,
                bottom: Space.xs,
                right: barHorizontalInset
            )
        }
        /// Minimum height of the limitations notice bar.
        public static let limitsBarMinHeight: CGFloat = 36
        /// Fixed height of the downloads status bar.
        public static let downloadsBarHeight: CGFloat = Height.modalRow
        /// Fixed height of the find-in-page bar.
        public static let findBarHeight: CGFloat = Height.toast
        /// Minimum width of a browser toolbar icon button.
        public static let toolbarButtonMinWidth: CGFloat = 26

        /// Minimum width of the username and password fields in an HTTP auth sheet.
        public static let authFieldMinWidth: CGFloat = 260
        /// Initial frame size of the HTTP authentication accessory stack.
        public static let authAccessorySize = NSSize(width: 280, height: 58)
        /// Top inset separating the auth fields from the alert message.
        public static var authAccessoryInsets: NSEdgeInsets {
            NSEdgeInsets(top: Space.s, left: 0, bottom: 0, right: 0)
        }

        /// Horizontal margin around the browser failure overlay content.
        public static let failureInset: CGFloat = Space.xxxl
        /// Maximum readable width of the browser failure overlay text column.
        public static let failureMaxWidth: CGFloat = 520
        /// Vertical offset of the failure title above the overlay midline.
        public static let failureTitleOffsetY: CGFloat = Space.xxxl
        /// Height of the failure title label.
        public static let failureTitleHeight: CGFloat = Space.xxl
        /// Vertical offset of the failure detail below the overlay midline.
        public static let failureDetailOffsetY: CGFloat = Height.paneHeader
        /// Height of the failure detail label.
        public static let failureDetailHeight: CGFloat = 48
        /// Vertical offset of the reload button below the overlay midline.
        public static let failureButtonOffsetY: CGFloat = 84
        /// Minimum height of the failure overlay reload button.
        public static let failureButtonMinHeight: CGFloat = Height.paneControl
    }
}
