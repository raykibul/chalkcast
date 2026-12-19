import AppKit
import Testing

@testable import AppShell

@MainActor
struct CopiedFileTests {
    private func files(on pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    @Test func aRenamedFileIsCopiedAgainUnderItsNewName() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let copied = CopiedFile()
        let old = URL(filePath: "/tmp/Lesson.mp4")
        let new = URL(filePath: "/tmp/Fractions.mp4")
        #expect(copied.copy(old, to: pasteboard))
        #expect(files(on: pasteboard) == [old])

        copied.moved(from: URL(filePath: "/tmp/Other.mp4"), to: URL(filePath: "/tmp/Else.mp4"))
        #expect(files(on: pasteboard) == [old])
        copied.moved(from: old, to: new)
        #expect(files(on: pasteboard) == [new])
    }

    @Test func somethingCopiedSinceIsLeftAlone() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let copied = CopiedFile()
        let old = URL(filePath: "/tmp/Lesson.mp4")
        copied.copy(old, to: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("hello", forType: .string)
        copied.moved(from: old, to: URL(filePath: "/tmp/Fractions.mp4"))
        #expect(files(on: pasteboard).isEmpty)
        #expect(pasteboard.string(forType: .string) == "hello")
    }
}
