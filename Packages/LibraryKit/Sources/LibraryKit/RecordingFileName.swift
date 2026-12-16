import Foundation

/// File naming for recordings: `YYYY-MM-DD HH.mm – <title>.mp4`.
///
/// Digits are always ASCII and the calendar always Gregorian, whatever the user's locale, so names sort by date and
/// can be read back on another Mac.
public enum RecordingFileName {
    public static let defaultTitle = "Lesson"

    /// What a file name in the recording format says about the recording.
    public struct Parsed: Equatable, Sendable {
        /// Start time, to the minute.
        public let date: Date
        public let title: String
    }

    /// Leaves room for an extension and a collision suffix within the 255 bytes a file name may take.
    private static let maximumStemBytes = 235
    private static let separator = " – "

    /// The file name for a recording. The title is sanitised first.
    public static func make(
        title: String = defaultTitle,
        date: Date,
        fileExtension: String = "mp4",
        timeZone: TimeZone = .current
    ) -> String {
        fileName(stem: stem(title: title, date: date, timeZone: timeZone), fileExtension: fileExtension)
    }

    /// Reads the date and title back. Returns `nil` for names that don't follow the format.
    public static func parse(_ fileName: String, timeZone: TimeZone = .current) -> Parsed? {
        guard let (prefix, title) = split(stem(of: fileName)) else { return nil }
        let numbers = prefix.split(whereSeparator: { "- .".contains($0) }).compactMap { Int($0) }
        guard numbers.count == 5 else { return nil }
        let components = DateComponents(
            year: numbers[0],
            month: numbers[1],
            day: numbers[2],
            hour: numbers[3],
            minute: numbers[4]
        )
        // Validated in UTC: a time that a daylight saving change skips in this time zone is still a well-formed name.
        guard components.isValidDate(in: calendar(.gmt)), let date = calendar(timeZone).date(from: components) else {
            return nil
        }
        return Parsed(date: date, title: title)
    }

    /// The title shown for any movie file: the title part of a recording name, or the whole name without extension.
    public static func title(of fileName: String) -> String {
        parse(fileName)?.title ?? stem(of: fileName)
    }

    /// Turns what the user typed into something that is safe in a file name.
    ///
    /// Slashes and colons become hyphens, line breaks and control characters become spaces, leading dots (which would
    /// hide the file) are dropped, very long titles are cut. An empty title becomes "Lesson".
    public static func sanitizedTitle(_ title: String) -> String {
        var cleaned = ""
        for scalar in title.unicodeScalars {
            switch scalar {
            case "/", ":":
                cleaned.unicodeScalars.append("-")
            case _ where CharacterSet.newlines.contains(scalar) || scalar.properties.generalCategory == .control:
                cleaned.unicodeScalars.append(" ")
            default:
                cleaned.unicodeScalars.append(scalar)
            }
        }
        cleaned = String(cleaned.drop(while: { $0 == "." || $0.isWhitespace }))
        let room = maximumStemBytes - "0000-00-00 00.00".utf8.count - separator.utf8.count
        cleaned = truncated(cleaned, toBytes: room).trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? defaultTitle : cleaned
    }

    /// A URL in `folder` that no file uses yet, adding " (2)", " (3)" and so on when the plain name is taken.
    public static func availableURL(
        in folder: URL,
        title: String = defaultTitle,
        date: Date,
        fileExtension: String = "mp4",
        timeZone: TimeZone = .current
    ) -> URL {
        availableURL(
            in: folder,
            stem: stem(title: title, date: date, timeZone: timeZone),
            fileExtension: fileExtension,
            isTaken: { FileFacts.exists(at: $0) }
        )
    }

    // MARK: - Internal

    /// The stem for `title`, keeping the date prefix of `currentName` if it has one.
    static func renamedStem(of currentName: String, to title: String) -> String {
        let title = sanitizedTitle(title)
        guard parse(currentName) != nil, let (prefix, _) = split(stem(of: currentName)) else { return title }
        return prefix + separator + title
    }

    static func availableURL(in folder: URL, stem: String, fileExtension: String, isTaken: (URL) -> Bool) -> URL {
        var number = 1
        while true {
            let numbered = number == 1 ? stem : "\(stem) (\(number))"
            let url = folder.appending(
                path: fileName(stem: numbered, fileExtension: fileExtension),
                directoryHint: .notDirectory
            )
            if !isTaken(url) { return url }
            number += 1
        }
    }

    private static func fileName(stem: String, fileExtension: String) -> String {
        fileExtension.isEmpty ? stem : "\(stem).\(fileExtension)"
    }

    private static func stem(of fileName: String) -> String {
        (fileName as NSString).deletingPathExtension
    }

    private static func stem(title: String, date: Date, timeZone: TimeZone) -> String {
        let parts = calendar(timeZone).dateComponents([.year, .month, .day, .hour, .minute], from: date)
        func pad(_ value: Int?, _ width: Int = 2) -> String {
            let digits = String(value ?? 0)
            return String(repeating: "0", count: max(0, width - digits.count)) + digits
        }
        let day = "\(pad(parts.year, 4))-\(pad(parts.month))-\(pad(parts.day))"
        return "\(day) \(pad(parts.hour)).\(pad(parts.minute))\(separator)\(sanitizedTitle(title))"
    }

    /// Splits "YYYY-MM-DD HH.mm – title" into its two parts, checking the shape but not the date.
    private static func split(_ stem: String) -> (prefix: String, title: String)? {
        let prefix = stem.prefix(16)
        let shape = prefix.map { $0.isASCII && $0.isNumber ? "0" : $0 }
        guard String(shape) == "0000-00-00 00.00" else { return nil }
        let rest = stem.dropFirst(16)
        guard rest.hasPrefix(separator), rest.count > separator.count else { return nil }
        return (String(prefix), String(rest.dropFirst(separator.count)))
    }

    private static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = timeZone
        return calendar
    }

    private static func truncated(_ text: String, toBytes limit: Int) -> String {
        var used = 0
        return String(
            text.prefix { character in
                used += character.utf8.count
                return used <= limit
            }
        )
    }
}
