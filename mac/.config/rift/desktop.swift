// Things Rift can't do with macOS Desktops (its own virtual workspaces are off):
//
//   move left|right|up|down   move the focused window, like Hyprland's movewindow;
//                             at the left or right edge, send it next door
//   focus left|right          focus the window on that side; with none there, go to
//                             the nearest Desktop that has windows
//   send 1..10|left|right     send the focused window to a Desktop and go with it,
//                             like Hyprland's movetoworkspace
//   toggle float|fullscreen|orientation
//   serve                     stay running and do the above on request, so a key
//                             press doesn't wait for all this to start
//
// Run through desktop.pl, which builds it. Uses private macOS calls (SkyLight, seen
// on macOS 26), which a future update could change. SIP can stay on.
import AppKit

func fail(_ why: String) -> Never { print(why); exit(1) }

// MARK: private macOS calls

let skylight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
let everywhere = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
func sym<T>(_ name: String, _ type: T.Type) -> T {
    guard let p = dlsym(skylight, name) ?? dlsym(everywhere, name) else { fail("this macOS version has no \(name)") }
    return unsafeBitCast(p, to: type)
}
let connection = sym("SLSMainConnectionID", (@convention(c) () -> Int32).self)()
let copySpaces = sym("SLSCopyManagedDisplaySpaces", (@convention(c) (Int32) -> Unmanaged<CFArray>).self)
let spacesOf = sym("SLSCopySpacesForWindows", (@convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>).self)

func displays() -> [[String: Any]] { copySpaces(connection).takeRetainedValue() as? [[String: Any]] ?? [] }
/// Desktop ids in Mission Control order; type 0 = normal, others are fullscreen apps
func desktopIds() -> [Int] {
    displays().flatMap { $0["Spaces"] as? [[String: Any]] ?? [] }
        .filter { $0["type"] as? Int == 0 }.compactMap { $0["id64"] as? Int }
}
func isShown(_ id: Int) -> Bool {
    displays().contains { ($0["Current Space"] as? [String: Any])?["id64"] as? Int == id }
}

func move(_ window: Int, to desktop: Int) {
    guard let Move = NSClassFromString("SLSBridgedMoveWindowsToManagedSpaceOperation") as? NSObject.Type else {
        fail("this macOS version no longer has the move operation")
    }
    typealias Init = @convention(c) (AnyObject, Selector, NSArray, UInt64) -> Unmanaged<AnyObject>
    let new = (Move as AnyObject).perform(NSSelectorFromString("alloc")).takeUnretainedValue()
    let op = sym("objc_msgSend", Init.self)(new, NSSelectorFromString("initWithWindows:spaceID:"), [window], UInt64(desktop))
    _ = op.takeUnretainedValue().perform(NSSelectorFromString("performWithWMBridgeDelegate"))
}

/// Make this exact window the front one.
func bringToFront(_ window: Int, pid: pid_t) {
    var psn: UInt64 = 0
    _ = sym("GetProcessForPID", (@convention(c) (pid_t, UnsafeMutableRawPointer) -> Int32).self)(pid, &psn)
    _ = sym("_SLPSSetFrontProcessWithOptions", (@convention(c) (UnsafeMutableRawPointer, UInt32, UInt32) -> Int32).self)(&psn, UInt32(window), 0x200)
}

/// Press Option+N, macOS's own "Switch to Desktop N".
func goTo(_ n: Int) {
    let keys: [CGKeyCode] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29] // 1..9, 0
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: keys[n - 1], keyDown: down)
        e?.flags = .maskAlternate
        e?.post(tap: .cghidEventTap)
    }
}

// MARK: Rift

struct Window: Decodable {
    struct ID: Codable, Equatable { let pid: pid_t, idx: Int }
    struct Frame: Decodable {
        struct Origin: Decodable { let x, y: Double }
        struct Size: Decodable { let width, height: Double }
        let origin: Origin, size: Size
        var rect: CGRect { CGRect(x: origin.x, y: origin.y, width: size.width, height: size.height) }
    }
    let id: ID, window_server_id: Int?, is_focused: Bool, is_floating: Bool, frame: Frame
}

@discardableResult func rift(_ args: String...) -> Data { rift(args) }
@discardableResult func rift(_ args: [String]) -> Data {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/rift-cli")
    p.arguments = args
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { fail("can't run rift-cli") }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return data
}
func windows(on desktop: Int? = nil) -> [Window] {
    let data = desktop.map { rift("query", "windows", "--space-id", String($0)) } ?? rift("query", "windows")
    return (try? JSONDecoder().decode([Window].self, from: data)) ?? []
}
func focus(_ w: Window) {
    guard let id = try? JSONEncoder().encode(w.id), let wsid = w.window_server_id else { return }
    rift("execute", "window", "focus", "--window-id", String(decoding: id, as: UTF8.self), "--window-server-id", String(wsid))
}

func wait(_ seconds: Double) { usleep(UInt32(seconds * 1_000_000)) }
/// Check every `every` seconds until it's true; false if it never was.
func until(_ limit: Double, every: Double, _ ok: () -> Bool) -> Bool {
    let end = Date() + limit
    while true {
        if ok() { return true }
        if Date() > end { return false }
        wait(every)
    }
}

// MARK: making room before we arrive

// Rift only tiles a Desktop once it's on screen, so the window already there
// would shrink just after landing. Work out what Rift is going to do and do it
// while that Desktop is still hidden. A wrong guess costs nothing: Rift lays
// everything out itself on arrival, like it would have anyway.

let gap = 4.0 // settings.layout.gaps.inner in config.toml

@_silgen_name("_AXUIElementCreateWithRemoteToken") func axElement(_ token: CFData) -> Unmanaged<AXUIElement>?
@_silgen_name("_AXUIElementGetWindow") func axWindowID(_ e: AXUIElement, _ id: UnsafeMutablePointer<UInt32>) -> AXError

/// An app only lists its windows on the current Desktop, but elements can be
/// built from (pid, number), and windows get low numbers: try them in order.
func hiddenWindow(_ window: Int, pid: pid_t) -> AXUIElement? {
    let end = Date() + 0.1
    for number in UInt64(0)..<3000 where Date() < end {
        var token = Data()
        withUnsafeBytes(of: pid) { token.append(contentsOf: $0) }
        withUnsafeBytes(of: Int32(0)) { token.append(contentsOf: $0) }
        withUnsafeBytes(of: Int32(0x636f636f)) { token.append(contentsOf: $0) } // "coco"
        withUnsafeBytes(of: number) { token.append(contentsOf: $0) }
        var id: UInt32 = 0, role: CFTypeRef?
        if let e = axElement(token as CFData)?.takeRetainedValue(), axWindowID(e, &id) == .success, id == UInt32(window),
           AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &role) == .success, role as? String == kAXWindowRole {
            AXUIElementSetMessagingTimeout(e, 0.3)
            return e
        }
    }
    return nil
}

func currentSize(_ e: AXUIElement) -> CGSize? {
    var now: CFTypeRef?, size = CGSize.zero
    guard AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &now) == .success, let now else { return nil }
    AXValueGetValue(now as! AXValue, .cgSize, &size)
    return size
}

/// Returns the size the window really took: some have a minimum.
@discardableResult func setFrame(_ e: AXUIElement, _ f: CGRect) -> CGSize {
    var origin = f.origin, size = f.size
    AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
    AXUIElementSetAttributeValue(e, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
    return currentSize(e) ?? f.size
}

/// Window number of the tile Rift has selected on a hidden Desktop, read from its saved state.
func selectedTile(on desktop: Int) -> Int? {
    let file = NSTemporaryDirectory() + "rift-desktop-\(getpid()).ron"
    defer { unlink(file) }
    rift("execute", "save-layout", file)
    guard let state = try? String(contentsOfFile: file, encoding: .utf8),
          let start = state.range(of: "name:\"[^\"]*\",space:\\(\(desktop)\\)", options: .regularExpression),
          let nodes = state.range(of: "nodes:[", range: start.upperBound..<state.endIndex),
          let end = state.range(of: "layout_mode:", range: nodes.upperBound..<state.endIndex) else { return nil }
    // nodes refer to each other by position: Split(first, second) or Leaf(window)
    let slot = #/value:None|value:Some\(\(parent:(None|Some\(\(idx:\d+,version:\d+\)\)),selected:(\w+(?:\(\w+\))?),kind:(?:Split\(orientation:\w+,ratio:[\d.]+,children:\(\(idx:(\d+),version:\d+\),\(idx:(\d+)|Leaf\(members:Single\(\(pid:\d+,idx:(\d+)|Leaf)/#
    let all = state[nodes.upperBound..<end.lowerBound].matches(of: slot).map(\.output)
    guard var at = all.firstIndex(where: { $0.1 == "None" }) else { return nil }
    for _ in all {
        if let window = all[at].5 { return Int(window) }
        guard let first = all[at].3.flatMap({ Int($0) }), let second = all[at].4.flatMap({ Int($0) }) else { return nil }
        at = all[at].2 == "Some(true)" ? second : first
        guard all.indices.contains(at) else { return nil }
    }
    return nil
}

/// Whether macOS has visible windows on a Desktop: right after a restart, Rift
/// doesn't know about a Desktop's windows until you've been there.
func hasWindows(_ desktop: Int) -> Bool {
    let shown = sym("SLSWindowIsOrderedIn", (@convention(c) (Int32, UInt32, UnsafeMutablePointer<UInt8>) -> Int32).self)
    let all = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return all.contains { w in
        guard w[kCGWindowLayer as String] as? Int == 0, let id = w[kCGWindowNumber as String] as? Int else { return false }
        var visible: UInt8 = 0
        _ = shown(connection, UInt32(id), &visible)
        return visible != 0 && spacesOf(connection, 7, [id] as CFArray).takeRetainedValue() as? [Int] == [desktop]
    }
}

/// Shrink the tile Rift will split and return the frame left for the arriving
/// window: all of `area` if the Desktop is empty.
func makeRoom(on desktop: Int, area: CGRect) -> CGRect? {
    let tiles = windows(on: desktop).filter { !$0.is_floating }
    if tiles.isEmpty { return hasWindows(desktop) ? nil : area }
    guard let id = tiles.count == 1 ? tiles[0].window_server_id : selectedTile(on: desktop),
          let tile = tiles.first(where: { $0.window_server_id == id }),
          let element = hiddenWindow(id, pid: tile.id.pid) else { return nil }
    // Rift only re-tiles a Desktop when you're on it, so after a window left,
    // the sizes it reports can be old. One tile always fills the area; with
    // more there's no telling, so leave it to Rift.
    let all = tiles.reduce(CGRect.null) { $0.union($1.frame.rect) }
    if tiles.count > 1, !same(all, area) { return nil }
    // split along the longer side, newcomer second, edges on whole points
    let f = tiles.count == 1 ? area : tile.frame.rect
    if f.width >= f.height {
        let half = (f.width - gap) / 2
        let took = setFrame(element, CGRect(x: f.minX, y: f.minY, width: (f.minX + half).rounded() - f.minX, height: f.height))
        let x = (f.minX + max(half, took.width) + gap).rounded()
        return CGRect(x: x, y: f.minY, width: f.maxX - x, height: f.height)
    }
    let half = (f.height - gap) / 2
    let took = setFrame(element, CGRect(x: f.minX, y: f.minY, width: f.width, height: (f.minY + half).rounded() - f.minY))
    let y = (f.minY + max(half, took.height) + gap).rounded()
    return CGRect(x: f.minX, y: y, width: f.width, height: f.maxY - y)
}

// MARK: pictures

// Windows glide as pictures, like in Hyprland, while the real ones change once
// underneath: animating those makes most apps stutter. Needs Screen Recording
// permission for Rift; without it everything works the same, minus the glide.

/// Pictures come from macOS's screen recording service. When that drops out, a
/// call can hang for many seconds. So wait only briefly, go on without, and don't
/// ask again for a minute.
enum Picture {
    static let restFile = NSHomeDirectory() + "/.cache/rift/no-pictures"
    nonisolated(unsafe) static var hung = false
    static var allowed: Bool {
        guard CGPreflightScreenCaptureAccess() else { return false }
        return changed(restFile).map { -$0.timeIntervalSinceNow > 60 } ?? true
    }

    static func screen() -> CGImage? { take(screenArea, 1, 0) }
    static func below(_ window: Int) -> CGImage? { take(screenArea, 4, window) }
    static func window(_ window: Int) -> CGImage? { take(.null, 8, window) }

    private static func take(_ area: CGRect, _ which: UInt32, _ window: Int) -> CGImage? {
        final class Box: @unchecked Sendable { var image: CGImage? }
        let box = Box(), done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            // the 1 leaves out window shadows
            box.image = sym("CGWindowListCreateImage", Capture.self)(area, which, UInt32(window), 1)?.takeRetainedValue()
            done.signal()
        }
        if done.wait(timeout: .now() + 0.15) == .success { return box.image }
        hung = true
        FileManager.default.createFile(atPath: restFile, contents: nil)
        return nil
    }
}
func changed(_ file: String) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date
}

var screenArea: CGRect { CGDisplayBounds(CGMainDisplayID()) }
/// Layers count from the bottom of the screen, windows from the top.
func flip(_ f: CGRect) -> CGRect { CGRect(x: f.minX, y: screenArea.height - f.maxY, width: f.width, height: f.height) }

/// Show one part of a picture of the whole screen.
func show(_ part: CGRect, of image: CGImage, on layer: CALayer) {
    let f = flip(part), all = screenArea.size
    layer.contents = image
    layer.contentsRect = CGRect(x: f.minX / all.width, y: f.minY / all.height, width: f.width / all.width, height: f.height / all.height)
}

func animate(_ seconds: Double, _ change: () -> Void) {
    CATransaction.begin()
    CATransaction.setAnimationDuration(seconds)
    CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1))
    change()
    CATransaction.commit()
    CATransaction.flush()
}

/// A window's picture, with room for how it looks at its new size on top.
struct Card {
    let layer = CALayer(), fresh = CALayer()
    init(at frame: CGRect, on panel: NSPanel) {
        place(frame)
        fresh.opacity = 0
        layer.addSublayer(fresh)
        panel.contentView!.layer!.addSublayer(layer)
    }
    func place(_ frame: CGRect) {
        layer.frame = flip(frame)
        fresh.frame = CGRect(origin: .zero, size: frame.size)
    }
    func blend(_ seconds: Double, _ setPicture: (CALayer) -> Void) {
        CATransaction.begin(); CATransaction.setDisableActions(true); setPicture(fresh); CATransaction.commit()
        animate(seconds) { fresh.opacity = 1 }
    }
}

/// Panels may only be freed on the main thread, so keep them here until then.
nonisolated(unsafe) var usedPanels: [NSPanel] = []

/// A see-through, click-through panel over the whole screen. Main thread only.
func makePanel(_ behavior: NSWindow.CollectionBehavior = []) -> NSPanel {
    let panel = NSPanel(contentRect: CGRect(origin: .zero, size: screenArea.size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    panel.level = .floating
    panel.collectionBehavior = behavior.union([.stationary, .ignoresCycle])
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.animationBehavior = .none
    panel.contentView!.layer = CALayer()
    panel.contentView!.wantsLayer = true
    usedPanels.append(panel)
    return panel
}

/// Put a panel in a space of our own above all Desktops, so it doesn't slide with them.
func raiseAboveDesktops(_ panel: NSPanel) {
    _ = sym("SLSSpaceAddWindowsAndRemoveFromSpaces", (@convention(c) (Int32, UInt64, CFArray, Int32) -> Int32).self)(connection, Above.space, [panel.windowNumber] as CFArray, 7)
}
enum Above {
    static let space: UInt64 = {
        let space = sym("SLSSpaceCreate", (@convention(c) (Int32, Int32, CFDictionary?) -> UInt64).self)(connection, 1, nil)
        _ = sym("SLSSpaceSetAbsoluteLevel", (@convention(c) (Int32, UInt64, Int32) -> Int32).self)(connection, space, 100)
        _ = sym("SLSShowSpaces", (@convention(c) (Int32, CFArray) -> Int32).self)(connection, [space] as CFArray)
        return space
    }()
}

let windowBounds = sym("SLSGetWindowBounds", (@convention(c) (Int32, UInt32, UnsafeMutablePointer<CGRect>) -> Int32).self)
func bounds(_ window: Int) -> CGRect { var f = CGRect.zero; _ = windowBounds(connection, UInt32(window), &f); return f }
func same(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
}

// MARK: move and focus

struct Layout: Decodable {
    struct Node: Decodable {
        let children: [Node], window_id: Window.ID?, layout_kind: String?, frame: Window.Frame
        /// Closed windows can leave zero-size slots behind; those don't count.
        var hasWindow: Bool { window_id != nil && frame.size.width > 0 || children.contains { $0.hasWindow } }
        /// The splits around a window, innermost first, and which side it's on.
        func splits(around id: Window.ID) -> [(split: Node, side: Int)]? {
            if window_id == id { return [] }
            for (side, child) in children.enumerated() {
                if let inner = child.splits(around: id) { return inner + [(self, side)] }
            }
            return nil
        }
    }
    let container_tree: Node?, floating_windows: [Window.ID]?, selected_window: Window.ID?, focused_window: Window.ID?

    /// Splits with something on their other side too. `level` counts from the window.
    func neighbours(of id: Window.ID) -> [(level: Int, kind: String?, side: Int)] {
        (container_tree?.splits(around: id) ?? []).enumerated().compactMap { level, at in
            guard at.split.children.count == 2, at.split.children[1 - at.side].hasWindow else { return nil }
            return (level, at.split.layout_kind, at.side)
        }
    }

    /// Rift commands that move the window that way; nil if it's at the edge.
    /// Rift's own move_node needs a neighbour on that side. Without one, as in a
    /// full-width stack, turn the split the window is in.
    func steps(moving direction: String) -> [String]? {
        guard let id = selected_window, floating_windows?.contains(id) != true else { return nil }
        let axis = ["left", "right"].contains(direction) ? "horizontal" : "vertical"
        let from = ["left", "up"].contains(direction) ? 1 : 0
        let around = neighbours(of: id), move = "layout move-node " + direction
        if around.contains(where: { $0.kind == axis && $0.side == from }) { return [move] }
        if axis == "horizontal", around.contains(where: { $0.kind == axis }) { return nil }
        guard let nearest = around.first, nearest.kind != axis else { return nil }
        // toggle-orientation turns the split around the selection; for one
        // further out, select that split itself first
        let up = nearest.level > 0 ? nearest.level + 1 : 0
        return Array(repeating: "layout ascend", count: up) + ["layout toggle-orientation", move]
    }

    func hasNeighbour(_ direction: String) -> Bool {
        guard let id = focused_window ?? selected_window else { return false }
        // a floating window isn't in the tree, so let Rift decide
        if floating_windows?.contains(id) == true { return container_tree?.hasWindow == true }
        return neighbours(of: id).contains { $0.kind == "horizontal" && $0.side == (direction == "left" ? 1 : 0) }
    }
}
func layout() -> Layout? { try? JSONDecoder().decode(Layout.self, from: rift("query", "layout")) }

func move(_ direction: String) -> String {
    if let steps = layout()?.steps(moving: direction) { return glide(steps) }
    return sides[direction] != nil ? send(direction) : "nothing on that side"
}
func focus(_ direction: String) -> String {
    guard layout()?.hasNeighbour(direction) == true else { return hop(sides[direction]!) }
    rift("execute", "window", "focus", direction)
    return "focused"
}

// MARK: send and hop

let sides = ["left": -1, "right": 1]

func send(_ where_: String) -> String {
    let desktops = desktopIds(), all = windows()
    guard let w = all.first(where: { $0.is_focused }), let wid = w.window_server_id else { return "no focused window" }
    // tiles always fill the whole tiling area between them
    let area = all.filter { !$0.is_floating }.reduce(CGRect.null) { $0.union($1.frame.rect) }
    let pid = w.id.pid, tiled = !w.is_floating
    let on = spacesOf(connection, 7, [wid] as CFArray).takeRetainedValue() as? [Int] ?? []
    guard on.count == 1, let here = desktops.firstIndex(of: on[0]) else { return "window isn't on a normal desktop" }
    let to = sides[where_].map { here + $0 } ?? Int(where_)! - 1
    guard desktops.indices.contains(to), to < 10 else {
        NSSound.beep()
        return "no Desktop \(to + 1) (there are \(desktops.count))"
    }
    if to == here { return "already on Desktop \(to + 1)" }
    let home = desktops[here], target = desktops[to]

    // Start the slide first and move the window as it begins, so it leaves with
    // one desktop and comes in with the other. The other way round it blinks
    // out before anything slides.
    let room = DispatchGroup(), moved = DispatchSemaphore(value: 0), landed = DispatchSemaphore(value: 0)
    let from = bounds(wid), begun = Date()
    var ghost: (panel: NSPanel, card: Card)?, goal = from
    func slide(to frame: CGRect) { animate(0.38) { ghost?.card.place(frame) } }
    // the picture has to be up before the slide starts, or it slides along
    if tiled, Picture.allowed, let image = Picture.window(wid) {
        DispatchQueue.main.sync {
            NSApplication.shared.setActivationPolicy(.accessory)
            let panel = makePanel(.canJoinAllSpaces), card = Card(at: from, on: panel)
            card.layer.contents = image
            panel.orderFrontRegardless()
            CATransaction.flush()
            raiseAboveDesktops(panel)
            ghost = (panel, card)
        }
        wait(0.02)
    }
    goTo(to + 1)
    let gliding = ghost != nil // no picture: just move it
    if tiled {
        DispatchQueue.global(qos: .userInteractive).async(group: room) {
            let frame = makeRoom(on: target, area: area)
            if let frame { DispatchQueue.main.async { goal = frame; slide(to: frame) } }
            guard let frame, frame.width > 100, frame.height > 100, let e = hiddenWindow(wid, pid: pid) else { return }
            _ = moved.wait(timeout: .now() + 1) // it's still in view until then
            // Rift holds a window to its old tile until it notices it left, so
            // resize it only then. If that takes too long (new windows), leave
            // it: Rift tiles it on arrival.
            let letGo = until(0.4, every: 0.005) { !windows(on: home).contains { $0.window_server_id == wid } }
            guard letGo else { return }
            guard gliding else { return _ = setFrame(e, frame) }
            // The real one would slide in next to its picture: keep it past the
            // outer bottom corner until then, already at its new size.
            let screen = screenArea
            setFrame(e, CGRect(x: to > here ? screen.maxX - 1 : screen.minX + 1 - frame.width, y: screen.maxY - 1,
                               width: frame.width, height: frame.height))
            wait(0.06) // let it redraw
            if let image = Picture.window(wid) { DispatchQueue.main.async { ghost?.card.blend(0.15) { $0.contents = image } } }
            _ = landed.wait(timeout: .now() + 2)
            setFrame(e, frame)
        }
    }
    let start = Date()
    _ = NSApplication.shared // move needs its window server setup; slow, so only now
    wait(max(0, 0.05 + start.timeIntervalSinceNow))
    move(wid, to: target)
    moved.signal()
    let opened = until(1.5, every: 0.002) { isShown(target) }
    landed.signal()
    guard opened else {
        DispatchQueue.main.sync { ghost?.panel.orderOut(nil) }
        return "Desktop \(to + 1) didn't open"
    }

    // macOS now puts that desktop's last used window in front: be quicker, or
    // ours disappears behind it for a moment
    bringToFront(wid, pid: pid)
    wait(0.03)
    bringToFront(wid, pid: pid)

    _ = room.wait(timeout: .now() + 0.5)
    if ghost != nil {
        // drop the picture once the slide is over and the real window is in
        // place; if Rift put it somewhere else, glide there first
        wait(max(0, 0.5 + begun.timeIntervalSinceNow))
        if !until(0.25, every: 0.005, { same(bounds(wid), DispatchQueue.main.sync { goal }) }) {
            DispatchQueue.main.sync { goal = bounds(wid); slide(to: goal) }
            wait(0.3)
        }
        wait(0.03)
        DispatchQueue.main.sync { animate(0.08) { ghost?.card.layer.opacity = 0 } }
        wait(0.1)
        DispatchQueue.main.sync { ghost?.panel.orderOut(nil) }
    }

    // Rift 0.9.4 sometimes misses a new window's first move and leaves it
    // untiled; moving it out and back gets noticed. Only if needed: it's visible.
    let listed = { windows(on: target).first { $0.window_server_id == wid } }
    let missed = !until(0.5, every: 0.02) { listed() != nil }
    if missed {
        move(wid, to: home)
        wait(0.05)
        move(wid, to: target)
        _ = until(0.5, every: 0.02) { listed() != nil }
    }
    // and make sure Rift agrees about the focus, its own can land late
    for _ in 0..<2 {
        wait(0.12)
        if let w = listed(), !w.is_focused { focus(w) }
    }
    return "window \(wid) -> Desktop \(to + 1)" + (missed ? " (Rift missed it at first)" : "")
}

func hop(_ step: Int) -> String {
    let desktops = desktopIds()
    guard let start = desktops.firstIndex(where: isShown) else { return "not on a normal desktop" }
    var i = start + step
    while desktops.indices.contains(i), windows(on: desktops[i]).isEmpty { i += step }
    guard desktops.indices.contains(i), i < 10 else { return "no desktop with windows on that side" }
    goTo(i + 1)
    // wait for Rift too, it lists the windows of the desktop it thinks is active
    struct Display: Decodable { let space: Int? }
    guard until(1.5, every: 0.02, {
        (try? JSONDecoder().decode([Display].self, from: rift("query", "displays")))?.contains { $0.space == desktops[i] } == true
    }) else { return "Desktop \(i + 1) didn't open" }

    // land on the window closest to where we came from
    let all = windows(), tiled = all.filter { !$0.is_floating }
    let nearest = (tiled.isEmpty ? all : tiled).min { ($0.frame.origin.x - $1.frame.origin.x) * Double(step) < 0 }
    if let nearest { focus(nearest) }
    return "Desktop \(i + 1), window \(nearest?.window_server_id ?? 0)"
}

// MARK: glide

/// The wallpaper of the last Desktop, so the next glide needn't wait for it.
nonisolated(unsafe) var wallpaper: (desktop: Int?, image: CGImage)?
/// Left for the helper to do once it has answered.
nonisolated(unsafe) var afterwards: (() -> Void)?

/// Run Rift commands that rearrange this Desktop, and glide pictures of its
/// windows from their old spots to their new ones.
func glide(_ steps: [String]) -> String {
    func run() { for step in steps { rift(["execute"] + step.split(separator: " ").map(String.init)) } }
    // Floating windows too: they stay put, but the pictures would cover them.
    // None of these depend on each other, so do them side by side.
    DispatchQueue.main.async { NSApplication.shared.setActivationPolicy(.accessory) }
    var all: [Window] = [], onScreen: [Int] = [], shot: CGImage?
    DispatchQueue.concurrentPerform(iterations: 3) { i in
        switch i {
        case 0: all = windows().filter { $0.window_server_id != nil }
        case 1:
            onScreen = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                .compactMap { $0[kCGWindowNumber as String] as? Int }
        default: if Picture.allowed { shot = Picture.screen() }
        }
    }
    guard let shot, !all.isEmpty, let screen = NSScreen.screens.first else { run(); return "moved" }
    // front to back, so overlapping ones stack the same, with the one you're
    // moving on top
    let mine = all.first { $0.is_focused }?.window_server_id
    let stacked = onScreen.filter { id in all.contains { $0.window_server_id == id } }
    let ids = stacked.filter { $0 == mine } + stacked.filter { $0 != mine }
    guard ids.count == all.count, let lowest = stacked.last else { run(); return "moved" }

    // One picture of the screen, cut up, is much quicker than one per window. Only
    // a window that's partly covered, or under the Dock, needs its own.
    let clear = CGRect(x: 0, y: screen.frame.maxY - screen.visibleFrame.maxY, width: screen.frame.width, height: screen.visibleFrame.height)
        .insetBy(dx: -2, dy: -2)
    func inView(_ i: Int, _ frames: [CGRect]) -> Bool {
        guard clear.contains(frames[i]) else { return false }
        let depth = stacked.firstIndex(of: ids[i])!
        return !ids.indices.contains {
            stacked.firstIndex(of: ids[$0])! < depth && frames[$0].insetBy(dx: 2, dy: 2).intersects(frames[i])
        }
    }
    let old = ids.map(bounds), desktop = desktopIds().first(where: isShown)
    var own = [CGImage?](repeating: nil, count: ids.count), behind: CGImage?
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: ids.count + 1) { i in
        if i == ids.count { behind = wallpaper.flatMap { $0.desktop == desktop ? $0.image : nil } ?? Picture.below(lowest); return }
        guard !inView(i, old) else { return }
        let image = Picture.window(ids[i])
        lock.withLock { own[i] = image }
    }
    guard let behind, ids.indices.allSatisfy({ own[$0] != nil || inView($0, old) }) else { run(); return "moved, no pictures" }

    var panel: NSPanel!, cards: [Card] = []
    DispatchQueue.main.sync {
        panel = makePanel()
        // the backdrop only covers the windows, not the menu bar and Dock
        let area = old.reduce(CGRect.null) { $0.union($1) }.intersection(screenArea), back = CALayer()
        back.frame = flip(area)
        show(area, of: behind, on: back)
        panel.contentView!.layer!.addSublayer(back)
        for i in ids.indices.reversed() {
            let card = Card(at: old[i], on: panel)
            if let image = own[i] { card.layer.contents = image } else {
                show(old[i], of: shot, on: card.layer)
                // the corners of a cut-out have wallpaper in them
                card.layer.cornerRadius = 12
                card.layer.masksToBounds = true
            }
            cards.insert(card, at: 0)
        }
        panel.orderFrontRegardless()
        CATransaction.flush()
    }
    run() // takes longer to reach Rift than the pictures take to appear
    var new = old
    // Rift sets the windows one by one. Go at the first change, and steer the
    // pictures along if more follow.
    func follow(for seconds: Double, untilFirst: Bool) {
        let end = Date() + seconds
        while Date() < end {
            let now = ids.map(bounds)
            if now != new {
                new = now
                DispatchQueue.main.sync { animate(0.25) { for i in ids.indices { cards[i].place(new[i]) } } }
                if untilFirst { return }
            }
            wait(0.004)
        }
    }
    follow(for: 0.2, untilFirst: true)
    let end = Date() + 0.29
    follow(for: 0.06, untilFirst: false)
    // blend into how the resized ones look now, below our pictures
    if ids.indices.contains(where: { old[$0].size != new[$0].size }),
       let after = Picture.below(DispatchQueue.main.sync { panel.windowNumber }) {
        for i in ids.indices where old[i].size != new[i].size {
            let whole = inView(i, new)
            guard let image = whole ? after : Picture.window(ids[i]) else { break }
            DispatchQueue.main.sync {
                cards[i].blend(0.12) { if whole { show(new[i], of: image, on: $0) } else { $0.contents = image } }
            }
        }
    }
    wait(max(0, end.timeIntervalSinceNow))
    DispatchQueue.main.sync { panel.orderOut(nil) }
    afterwards = { wallpaper = Picture.below(lowest).map { (desktop, $0) } }
    return "moved"
}

// MARK: commands

let toggles = ["float": "window toggle-float", "fullscreen": "window toggle-fullscreen", "orientation": "layout toggle-orientation"]
/// nil if it's not one of ours
func command(_ args: [String]) -> String? {
    guard args.count == 2 else { return nil }
    let what = args[1]
    switch args[0] {
    case "move" where ["left", "right", "up", "down"].contains(what): return move(what)
    case "focus" where sides[what] != nil: return focus(what)
    case "send" where sides[what] != nil || (1...10).contains(Int(what) ?? 0): return send(what)
    case "toggle": return toggles[what].map { glide([$0]) }
    default: return nil
    }
}

// MARK: the helper

/// Takes commands from desktop.pl over a socket, and only the ones above, since
/// it has Rift's permissions. Answers "got it" at once, and quits when anything
/// looks off: desktop.pl notices and starts a new one.
func serve() -> Never {
    signal(SIGPIPE, SIG_IGN)
    umask(0o077)
    let dir = NSHomeDirectory() + "/.cache/rift", path = dir + "/desktop.sock"

    let lock = open(dir + "/helper.lock", O_CREAT | O_RDWR, 0o600)
    guard until(1, every: 0.05, { flock(lock, LOCK_EX | LOCK_NB) == 0 }) else { fail("already running") }

    let program = dir + "/desktop", source = NSHomeDirectory() + "/.config/rift/desktop.swift"
    let version = changed(program), written = changed(source)

    let server = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { fail("socket path too long") }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
    unlink(path)
    let bound = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard bound == 0, listen(server, 4) == 0 else { fail("can't listen on \(path)") }
    // rift-cli must not inherit these
    for fd in [lock, server] { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }

    NSApplication.shared.setActivationPolicy(.accessory)
    // or macOS slows it down for sitting idle in the background
    let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "window keys")
    // go when Rift goes: a new Rift starts its own
    var riftGone: DispatchSourceProcess?
    if let rift = NSRunningApplication.runningApplications(withBundleIdentifier: "git.acsandmann.rift").first {
        riftGone = DispatchSource.makeProcessSource(identifier: rift.processIdentifier, eventMask: .exit, queue: .global())
        riftGone?.setEventHandler { _exit(0) }
        riftGone?.resume()
    }

    Thread.detachNewThread {
        Thread.current.qualityOfService = .userInteractive
        while true {
            let client = accept(server, nil, nil)
            guard client >= 0 else { if errno == EINTR { continue }; _exit(1) }
            autoreleasepool {
                _ = fcntl(client, F_SETFD, FD_CLOEXEC)
                var limit = timeval(tv_sec: 1, tv_usec: 0)
                setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
                var buffer = [UInt8](repeating: 0, count: 512)
                let count = read(client, &buffer, buffer.count)
                guard count > 0 else { return }
                if changed(program) != version || changed(source) != written { _exit(0) } // out of date
                let words = String(decoding: buffer[..<count], as: UTF8.self)
                    .trimmingCharacters(in: .newlines).split(separator: "\t").map(String.init)
                guard write(client, "got it\n", 7) == 7 else { return } // gave up waiting
                let stuck = DispatchWorkItem { _exit(1) }
                DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: stuck)
                _ = command(words)
                stuck.cancel()
                _ = write(client, "done\n", 5)
            }
            close(client)
            if Picture.hung { _exit(0) } // start clean instead of leaving that spinning
            afterwards?()
            afterwards = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { usedPanels.removeAll { !$0.isVisible } }
        }
    }
    withExtendedLifetime((awake, riftGone)) { NSApplication.shared.run() }
    _exit(0)
}

let args = Array(CommandLine.arguments.dropFirst())
if args == ["serve"] { serve() }
// the work runs beside the main thread, which has to stay free to draw the glide
DispatchQueue.global(qos: .userInteractive).async {
    guard let result = command(args) else {
        fail("usage: desktop.pl move left|right|up|down | focus left|right | send 1..10|left|right | toggle float|fullscreen|orientation | serve | number")
    }
    print(result)
    fflush(stdout)
    _exit(0) // not exit(): a hung picture must not hold it up
}
RunLoop.main.run()
