import AppKit

/// A connected display. Its `id` stays the same when it is unplugged and connected again.
struct Display: Equatable {
    var id: String
    /// In global AppKit coordinates.
    var frame: CGRect

    @MainActor static var connected: [Display] { NSScreen.screens.map { Display(id: $0.displayUUID, frame: $0.frame) } }

    /// The display the mouse pointer is on, which is where the teacher is looking.
    @MainActor static var underPointer: Display? {
        let pointer = NSEvent.mouseLocation
        return connected.first { NSMouseInRect(pointer, $0.frame, false) } ?? connected.first
    }
}

extension NSScreen {
    /// `CGDisplayCreateUUIDFromDisplayID` as a string. Display numbers, in contrast, change between restarts.
    var displayUUID: String {
        let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else {
            return "display \(number)"
        }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
