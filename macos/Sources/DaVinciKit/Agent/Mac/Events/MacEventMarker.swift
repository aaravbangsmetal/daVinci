import CoreGraphics
import Foundation

/// The marker every event we post carries in `eventSourceUserData`. The stop
/// watcher uses it to tell our events from the person's.
public enum MacEventMarker {
    /// The ASCII bytes of "daVinci" as a 56-bit integer.
    public static let value: Int64 = 0x6461_5669_6E63_69

    public static func apply(to event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: value)
    }

    public static func isOurs(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == value
    }
}

/// Cuts UTF-16 text into chunks of at most 20 code units for
/// `keyboardSetUnicodeString`, never splitting a surrogate pair.
public enum MacUnicodeChunker {
    public static let chunkSize = 20

    public static func chunks(_ text: String) -> [[UniChar]] {
        let units = Array(text.utf16)
        var result: [[UniChar]] = []
        var index = 0
        while index < units.count {
            var end = min(index + chunkSize, units.count)
            if end < units.count {
                let last = units[end - 1]
                if last >= 0xD800 && last <= 0xDBFF {
                    end -= 1
                }
            }
            if end <= index {
                end = min(index + chunkSize, units.count)
            }
            result.append(Array(units[index..<end]))
            index = end
        }
        return result
    }
}
