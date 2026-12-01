#if os(iOS)
import Foundation

/// The "current" and "next" text for one-line lyric displays (car mode, lock
/// screen, Dynamic Island). Duets often carry singer tags as their own timed
/// lines ("周杰伦："), which would otherwise fill the only line on screen; a tag
/// is joined to the line it introduces.
enum LyricLineDisplay {
    static func texts(at index: Int, in lines: [TimedLyricLine]) -> (current: String, next: String) {
        guard lines.indices.contains(index) else { return ("", "") }
        let (current, used) = joined(from: index, in: lines)
        guard let after = firstNonEmpty(from: used + 1, in: lines) else { return (current, "") }
        return (current, joined(from: after, in: lines).text)
    }

    /// A short line ending in a colon: a singer or part label.
    static func isLabel(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let last = trimmed.last, last == "：" || last == ":" else { return false }
        return trimmed.count <= 16
    }

    /// The line at `index`, with a label merged into the line after it.
    /// Returns the text and the index of the last line it used.
    private static func joined(from index: Int, in lines: [TimedLyricLine]) -> (text: String, last: Int) {
        let text = lines[index].text.trimmingCharacters(in: .whitespaces)
        guard isLabel(text), let following = firstNonEmpty(from: index + 1, in: lines),
              !isLabel(lines[following].text) else { return (text, index) }
        return (text + " " + lines[following].text.trimmingCharacters(in: .whitespaces), following)
    }

    private static func firstNonEmpty(from index: Int, in lines: [TimedLyricLine]) -> Int? {
        guard index < lines.count else { return nil }
        return lines[index...].firstIndex { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}
#endif
