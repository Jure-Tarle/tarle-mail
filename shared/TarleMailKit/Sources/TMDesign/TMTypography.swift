import SwiftUI

/// Text styles built on Dynamic Type text styles; no fixed point sizes.
public enum TMTypography {
    public static let screenTitle = Font.title2.weight(.semibold)
    public static let sectionTitle = Font.headline
    /// Message list: sender and subject lines.
    public static let sender = Font.headline
    public static let subject = Font.subheadline
    public static let preview = Font.subheadline
    public static let body = Font.body
    public static let secondary = Font.footnote
    public static let timestamp = Font.caption
    /// Stateful messages such as banners.
    public static let banner = Font.callout
}
