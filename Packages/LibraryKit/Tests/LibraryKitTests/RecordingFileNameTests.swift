import Foundation
import Testing

@testable import LibraryKit

@Suite struct RecordingFileNameTests {
    private let dhaka = TimeZone(identifier: "Asia/Dhaka")!
    private let morning = Date(timeIntervalSince1970: 1_766_028_605)  // 2025-12-18 09:30:05 in Dhaka

    @Test func followsTheFormat() {
        #expect(RecordingFileName.make(date: morning, timeZone: dhaka) == "2025-12-18 09.30 – Lesson.mp4")
        #expect(
            RecordingFileName.make(title: "Algebra 1", date: morning, fileExtension: "mov", timeZone: dhaka)
                == "2025-12-18 09.30 – Algebra 1.mov"
        )
    }

    @Test(arguments: ["Lesson", "Fractions – part 2", "দশম শ্রেণি: গণিত", "v1.2 notes", "数学 👩‍🏫", "2025-01-01 10.00 – x"])
    func roundTrips(title: String) throws {
        let name = RecordingFileName.make(title: title, date: morning, timeZone: dhaka)
        let parsed = try #require(RecordingFileName.parse(name, timeZone: dhaka))
        #expect(parsed.title == RecordingFileName.sanitizedTitle(title))
        #expect(parsed.date == Date(timeIntervalSince1970: 1_766_028_600))
    }

    @Test(arguments: [
        "Lesson.mp4", "2025-13-01 09.30 – x.mp4", "2025-02-30 09.30 – x.mp4", "2025-12-18 24.30 – x.mp4",
        "2025-12-18 09.30 - x.mp4", "2025-12-18 09.30 – .mp4", "২০২৫-১২-১৮ ০৯.৩০ – x.mp4", "",
    ])
    func rejectsOtherNames(name: String) {
        #expect(RecordingFileName.parse(name) == nil)
    }

    @Test func readsATimeSkippedByDaylightSaving() {
        let newYork = TimeZone(identifier: "America/New_York")!
        #expect(RecordingFileName.parse("2025-03-09 02.30 – x.mp4", timeZone: newYork) != nil)
    }

    @Test(arguments: [
        ("a/b:c", "a-b-c"), ("  padded \n", "padded"), ("two\nlines", "two lines"), ("...hidden", "hidden"),
        ("", "Lesson"), (" ./ ", "-"), ("\u{0}\u{7}", "Lesson"), ("Why?", "Why?"),
    ])
    func sanitises(input: String, expected: String) {
        #expect(RecordingFileName.sanitizedTitle(input) == expected)
    }

    @Test func longTitlesStillFitInAFileName() throws {
        let folder = try TemporaryFolder()
        let title = String(repeating: "গণিত👩‍🏫", count: 100)
        for _ in 1...3 {
            let url = RecordingFileName.availableURL(in: folder.url, title: title, date: morning)
            try Data().write(to: url)
        }
        #expect(try folder.contents.count == 3)
    }

    @Test func avoidsTakenNames() throws {
        let folder = try TemporaryFolder()
        func next() -> URL {
            RecordingFileName.availableURL(in: folder.url, title: "Maths", date: morning, timeZone: dhaka)
        }
        try Data().write(to: next())
        try Data().write(to: next())
        #expect(next().lastPathComponent == "2025-12-18 09.30 – Maths (3).mp4")
    }
}
