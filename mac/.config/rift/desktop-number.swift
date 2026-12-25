// desktop-number: shows the current macOS Desktop number in the menu bar.
//
// On a trackpad swipe macOS only announces the new Desktop once the slide has
// stopped, about a second after the fingers lift. This reads the swipe's
// direction and changes the number as the fingers lift, then corrects itself
// from the real Desktop. Reads swipe gestures only, never keys.
//
// Started by Rift (`desktop.pl number`), so it uses Rift's Accessibility
// permission. Without that the number still works, just late.
import AppKit

let skylight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
func sym<T>(_ name: String, _ type: T.Type) -> T {
    guard let p = dlsym(skylight, name) else { fatalError("this macOS version has no \(name)") }
    return unsafeBitCast(p, to: type)
}
let connection = sym("SLSMainConnectionID", (@convention(c) () -> Int32).self)()
let copySpaces = sym("SLSCopyManagedDisplaySpaces", (@convention(c) (Int32) -> Unmanaged<CFArray>).self)
let menuBarDisplay = sym("SLSCopyActiveMenuBarDisplayIdentifier", (@convention(c) (Int32) -> Unmanaged<CFString>).self)
typealias Notify = @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?) -> Void
let register = sym("SLSRegisterNotifyProc", (@convention(c) (Notify, UInt32, UnsafeMutableRawPointer?) -> Int32).self)

/// Labels of every space in swipe order ("1", "2", ... or "F" for a fullscreen app) and where we are.
func spaces() -> (labels: [String], current: Int)? {
    guard let displays = copySpaces(connection).takeRetainedValue() as? [[String: Any]] else { return nil }
    let active = menuBarDisplay(connection).takeRetainedValue() as String
    var n = 0
    var found: (labels: [String], current: Int)?
    for display in displays {
        guard let list = display["Spaces"] as? [[String: Any]],
              let now = (display["Current Space"] as? [String: Any])?["id64"] as? NSNumber else { continue }
        let labels = list.map { space -> String in
            guard space["type"] as? Int == 0 else { return "F" }
            n += 1
            return String(n)
        }
        guard let current = list.firstIndex(where: { $0["id64"] as? NSNumber == now }) else { continue }
        if found == nil || display["Display Identifier"] as? String == active { found = (labels, current) }
    }
    return found
}

/// Solid rounded square with the number cut out; template, so it follows the menu bar's color.
func icon(_ label: String) -> NSImage {
    let image = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { rect in
        NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
        let text = NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .bold)])
        let size = text.size()
        NSGraphicsContext.current?.compositingOperation = .destinationOut
        let layer = NSImage(size: rect.size, flipped: false) { _ in
            text.draw(at: NSPoint(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2))
            return true
        }
        layer.draw(in: rect, from: .zero, operation: .destinationOut, fraction: 1)
        return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "Desktop \(label)"
    return image
}

final class Indicator {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    var shown = ""
    var predicted: Int?         // where we expect to land, until macOS confirms
    var base = 0                // where the swipe in progress started
    var settle: DispatchWorkItem?
    var tap: CFMachPort?

    init() {
        item.autosaveName = "desktop-number"
        let menu = NSMenu()
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        confirm()
    }

    func show(_ index: Int, _ labels: [String]) {
        guard labels.indices.contains(index), labels[index] != shown else { return }
        shown = labels[index]
        item.button?.image = icon(shown)
    }

    /// macOS says where we really are; drop any guess.
    func confirm() {
        settle?.cancel()
        predicted = nil
        if let s = spaces() { show(s.current, s.labels) }
    }

    func swipe(phase: Int64, progress: Double) {
        guard let s = spaces() else { return }
        switch phase {
        case 1: // began; a second quick swipe continues from the first one's target
            settle?.cancel()
            base = predicted ?? s.current
        case 4, 8: // ended, cancelled
            // measured on macOS 26: an ended swipe always lands on the side it
            // moved towards, whatever its length or speed
            let step = phase == 4 && progress != 0 ? (progress > 0 ? 1 : -1) : 0
            let target = min(max(base + step, 0), s.labels.count - 1)
            predicted = target
            show(target, s.labels)
            // a wrong guess gets no "desktop changed" message, so check anyway
            let check = DispatchWorkItem { [weak self] in self?.confirm() }
            settle = check
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: check)
        default: break
        }
    }

    func watchSwipes() {
        let callback: CGEventTapCallBack = { _, type, event, info in
            let me = Unmanaged<Indicator>.fromOpaque(info!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = me.tap { CGEvent.tapEnable(tap: tap, enable: true) }
            } else {
                func int(_ f: UInt32) -> Int64 { event.getIntegerValueField(CGEventField(rawValue: f)!) }
                func dbl(_ f: UInt32) -> Double { event.getDoubleValueField(CGEventField(rawValue: f)!) }
                if int(110) == 23, int(123) == 1 { // desktop swipe, horizontal
                    me.swipe(phase: int(132), progress: dbl(124))
                }
            }
            return Unmanaged.passUnretained(event)
        }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                eventsOfInterest: 1 << 30, callback: callback,
                                userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return } // no permission
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let indicator = Indicator()
indicator.watchSwipes()

// current space changed, space added, space removed
for event: UInt32 in [1329, 1327, 1328] {
    _ = register({ _, _, _, _ in DispatchQueue.main.async { indicator.confirm() } }, event, nil)
}
for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification] {
    NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in indicator.confirm() }
}
app.run()
