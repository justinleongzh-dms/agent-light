// Agent Light: a small traffic light in the corner of the screen that shows what Claude is doing.
// hook.py keeps one file per Claude session in sessions/; this app combines them into one light,
// with a list next to it: one line per chat, with its name.
//   red    = a session stopped and needs me (a question, a permission, an approval). Flashes.
//   yellow = a session is working. Pulses slowly.
//   green  = nothing needs me. Steady.
// If any session needs me the light is red, even if others are working.
// When everything finishes, green flashes for at least 10 seconds, and keeps flashing until I switch back to Claude.
// Drag the light to move it. Right-click it to change its size, hide the chat names or quit.

import Cocoa

let sessionsFolder = NSString(string: "~/.claude/agent-light/sessions").expandingTildeInPath
let claudeAppID = "com.anthropic.claudefordesktop"
let minimumFlashSeconds = 10.0

let sizes: [(name: String, scale: CGFloat)] = [
    ("Small", 0.75),
    ("Medium", 1.0),
    ("Large", 1.5),
    ("Extra large", 2.0),
]

// The size I picked last time (Medium if never picked)
var scale = CGFloat(UserDefaults.standard.double(forKey: "scale"))
if scale == 0 {
    scale = 1.0
}

// True if I hid the chat names in the right-click menu
var hideNames = UserDefaults.standard.bool(forKey: "hideNames")

func lightSize() -> NSSize {
    let lampSize = 18 * scale
    let gap = 5 * scale
    return NSSize(width: lampSize + 2 * gap, height: 3 * lampSize + 4 * gap)
}

// One Claude chat, as the list shows it
struct Chat {
    var name: String
    var state: String   // "waiting", "idle" or "working"
    var secondsOld: Double
}

// What the list says for each state, in the order the list is sorted
let listOrder = ["waiting", "idle", "working"]
let words = ["waiting": "needs you", "idle": "done", "working": "working"]
let colours: [String: NSColor] = ["waiting": .systemRed, "idle": .systemGreen, "working": .systemYellow]

// Read every session's file: line 1 is the state, line 2 is the chat's name
func readChats() -> [Chat] {
    let files = (try? FileManager.default.contentsOfDirectory(atPath: sessionsFolder)) ?? []
    var chats: [Chat] = []

    for file in files {
        if file.hasPrefix(".") { continue }  // a file still being written
        let path = sessionsFolder + "/" + file
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { continue }
        guard let modified = attributes[.modificationDate] as? Date else { continue }

        let lines = text.components(separatedBy: "\n")
        var state = lines[0].trimmingCharacters(in: .whitespaces)
        var name = lines.count > 1 ? lines[1] : ""
        if name.isEmpty { name = "New chat" }
        if state == "asking" { state = "working" }
        let secondsOld = -modified.timeIntervalSinceNow
        let minutesOld = secondsOld / 60

        // "Working" with no news for 15 minutes: the reply was probably stopped halfway
        if state == "working" && minutesOld > 15 { continue }
        // Finished half an hour ago: old news
        if state == "idle" && minutesOld > 30 { continue }
        // Not heard from in 12 hours: the chat was probably closed
        if minutesOld > 12 * 60 { continue }
        if !listOrder.contains(state) { continue }

        chats.append(Chat(name: name, state: state, secondsOld: secondsOld))
    }

    // Needs me first, then done, then working; by name inside each group, so lines don't jump around
    return chats.sorted { a, b in
        let placeA = listOrder.firstIndex(of: a.state)!
        let placeB = listOrder.firstIndex(of: b.state)!
        if placeA != placeB { return placeA < placeB }
        return a.name < b.name
    }
}

// The one state the big light should show
func combinedState(_ chats: [Chat]) -> String {
    let states = chats.map { $0.state }
    if states.contains("waiting") { return "waiting" }
    if states.contains("working") { return "working" }
    return "idle"
}

// The list next to the light: a dot, the chat's name and one word per chat
class ChatListView: NSView {
    var chats: [Chat] = []

    func nameText(_ chat: Chat) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: 12 * scale)
        return NSAttributedString(string: chat.name, attributes: [.font: font, .foregroundColor: NSColor.white])
    }

    func wordText(_ chat: Chat) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: 12 * scale)
        let grey = NSColor(white: 0.72, alpha: 1)
        return NSAttributedString(string: words[chat.state]!, attributes: [.font: font, .foregroundColor: grey])
    }

    // How big the list must be to fit its lines
    func neededSize() -> NSSize {
        let widestName = chats.map { nameText($0).size().width }.max() ?? 0
        let widestWord = chats.map { wordText($0).size().width }.max() ?? 0
        let width = (8 + 9 + 7) * scale + widestName + 14 * scale + widestWord + 10 * scale
        let height = CGFloat(chats.count) * 19 * scale + 10 * scale
        return NSSize(width: ceil(width), height: ceil(height))
    }

    override func draw(_ dirtyRect: NSRect) {
        let onlyDots = dirtyRect.width <= 10 * scale
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8 * scale, yRadius: 8 * scale)
        NSColor(white: 0.12, alpha: 0.92).setFill()
        box.fill()
        NSColor(white: 0.4, alpha: 1).setStroke()
        box.lineWidth = 1
        box.stroke()

        for (row, chat) in chats.enumerated() {
            let middle = bounds.height - 5 * scale - (CGFloat(row) + 0.5) * 19 * scale
            let dotSize = 9 * scale
            let dot = NSBezierPath(ovalIn: NSRect(x: 8 * scale, y: middle - dotSize / 2, width: dotSize, height: dotSize))
            colours[chat.state]!.withAlphaComponent(dotBrightness(chat)).setFill()
            dot.fill()
            if onlyDots { continue }

            let name = nameText(chat)
            name.draw(at: NSPoint(x: 24 * scale, y: middle - name.size().height / 2))
            let word = wordText(chat)
            word.draw(at: NSPoint(x: bounds.width - 10 * scale - word.size().width, y: middle - word.size().height / 2))
        }
    }

    // Needs me: fast flash. Working: slow pulse. Done: flashes for 10 seconds, then steady.
    func dotBrightness(_ chat: Chat) -> CGFloat {
        let seconds = Date().timeIntervalSince1970
        let fastFlash = 0.3 + 0.7 * CGFloat(abs(sin(seconds * 4)))
        let slowPulse = 0.55 + 0.45 * CGFloat(abs(sin(seconds * 2)))
        if chat.state == "waiting" { return fastFlash }
        if chat.state == "working" { return slowPulse }
        if chat.secondsOld < minimumFlashSeconds { return fastFlash }
        return 1.0
    }
}

class TrafficLightView: NSView {
    var state = "idle"
    var brightness: CGFloat = 1.0

    override func draw(_ dirtyRect: NSRect) {
        // Dark rounded box
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8 * scale, yRadius: 8 * scale)
        NSColor(white: 0.12, alpha: 0.92).setFill()
        box.fill()
        NSColor(white: 0.4, alpha: 1).setStroke()
        box.lineWidth = 1
        box.stroke()

        // Three lamps, top to bottom
        drawLamp(colour: .systemRed, row: 0, isOn: state == "waiting")
        drawLamp(colour: .systemYellow, row: 1, isOn: state == "working")
        drawLamp(colour: .systemGreen, row: 2, isOn: state == "idle")
    }

    func drawLamp(colour: NSColor, row: Int, isOn: Bool) {
        let lampSize = 18 * scale
        let gap = 5 * scale
        let x = (bounds.width - lampSize) / 2
        let y = bounds.height - gap - lampSize - CGFloat(row) * (lampSize + gap)  // y counts up from the bottom
        let lamp = NSBezierPath(ovalIn: NSRect(x: x, y: y, width: lampSize, height: lampSize))
        let alpha = isOn ? brightness : 0.18
        colour.withAlphaComponent(alpha).setFill()
        lamp.fill()
    }

    // Right-click: a menu with the sizes and Quit
    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        for (index, size) in sizes.enumerated() {
            let item = NSMenuItem(title: size.name, action: #selector(pickSize(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = size.scale == scale ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(NSMenuItem.separator())
        let namesItem = NSMenuItem(title: "Show chat names", action: #selector(switchNames(_:)), keyEquivalent: "")
        namesItem.target = self
        namesItem.state = hideNames ? .off : .on
        menu.addItem(namesItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Quit light", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc func switchNames(_ item: NSMenuItem) {
        hideNames = !hideNames
        UserDefaults.standard.set(hideNames, forKey: "hideNames")
    }

    @objc func pickSize(_ item: NSMenuItem) {
        scale = sizes[item.tag].scale
        UserDefaults.standard.set(Double(scale), forKey: "scale")
        resizeKeepingTopRight()
    }
}

// Change the window to the current scale without moving its top-right corner
func resizeKeepingTopRight() {
    let old = window.frame
    let size = lightSize()
    let newFrame = NSRect(x: old.maxX - size.width, y: old.maxY - size.height, width: size.width, height: size.height)
    window.setFrame(newFrame, display: true)
    light.needsDisplay = true
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)  // no Dock icon

// Start in the top-right corner, just under the menu bar
let startSize = lightSize()
let screen = NSScreen.main!.visibleFrame
let frame = NSRect(x: screen.maxX - startSize.width - 12, y: screen.maxY - startSize.height - 12,
                   width: startSize.width, height: startSize.height)

let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
window.isOpaque = false
window.backgroundColor = .clear
window.hasShadow = true
window.level = .floating                                    // stays above other windows
window.collectionBehavior = [.canJoinAllSpaces, .stationary] // shows on every desktop
window.isMovableByWindowBackground = true

let light = TrafficLightView(frame: NSRect(origin: .zero, size: startSize))
light.autoresizingMask = [.width, .height]
window.contentView = light
window.setFrameAutosaveName("AgentLightTrafficLight")       // remembers where you dragged it
resizeKeepingTopRight()                                     // the saved spot may be from a different size
window.orderFrontRegardless()

// The list has its own window, so the light itself never moves or changes size
let list = ChatListView(frame: .zero)
let listWindow = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
listWindow.isOpaque = false
listWindow.backgroundColor = .clear
listWindow.hasShadow = false                                // a shadow is redrawn with every flash, which costs battery
listWindow.level = .floating
listWindow.collectionBehavior = [.canJoinAllSpaces, .stationary]
listWindow.ignoresMouseEvents = true                        // clicks go through to whatever is behind it
listWindow.contentView = list

var shownLines = ""             // what the list says now
var shownSize = NSSize.zero     // and how big it is

// Show the chats next to the light, or hide the list if there is nothing to say
func updateList(_ chats: [Chat]) {
    if chats.isEmpty || hideNames {
        listWindow.orderOut(nil)
        return
    }
    list.chats = chats

    // Measure and draw the text only when it changed; otherwise redraw just the dots
    let lines = "\(scale) " + chats.map { $0.name + " " + $0.state }.joined(separator: "\n")
    if lines != shownLines {
        shownLines = lines
        shownSize = list.neededSize()
        list.needsDisplay = true
    } else {
        list.setNeedsDisplay(NSRect(x: 8 * scale, y: 0, width: 9 * scale, height: list.bounds.height))
    }

    let size = shownSize
    let lightFrame = window.frame
    let screenFrame = (window.screen ?? NSScreen.main!).visibleFrame

    // Open towards the middle of the screen, so it never runs off the edge
    var x = lightFrame.maxX + 4
    if lightFrame.midX > screenFrame.midX {
        x = lightFrame.minX - 4 - size.width
    }
    let y = max(screenFrame.minY, lightFrame.maxY - size.height)
    let newFrame = NSRect(x: x, y: y, width: size.width, height: size.height)
    if listWindow.frame != newFrame {
        listWindow.setFrame(newFrame, display: false)
        list.needsDisplay = true
    }
    if !listWindow.isVisible {
        listWindow.orderFrontRegardless()
    }
}

var finishedAt: Date? = nil  // when everything last finished; nil once I've seen it

// 10 times a second: combine the sessions, set the flash or pulse, redraw only if something changed
Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
    let chats = readChats()
    updateList(chats)
    let newState = combinedState(chats)
    let stateChanged = newState != light.state
    let justFinished = light.state == "working" && newState == "idle"
    light.state = newState
    let seconds = Date().timeIntervalSince1970

    if justFinished {
        finishedAt = Date()
    }
    if newState != "idle" {
        finishedAt = nil
    }

    // Stop the green flash once it has run 10 seconds and Claude is the app in front
    if let finished = finishedAt {
        let secondsSinceDone = -finished.timeIntervalSinceNow
        let claudeInFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == claudeAppID
        if secondsSinceDone > minimumFlashSeconds && claudeInFront {
            finishedAt = nil
            light.brightness = 1.0
            light.needsDisplay = true
        }
    }

    if light.state == "waiting" {
        light.brightness = 0.3 + 0.7 * CGFloat(abs(sin(seconds * 4)))   // fast flash
        light.needsDisplay = true
    } else if light.state == "working" {
        light.brightness = 0.55 + 0.45 * CGFloat(abs(sin(seconds * 2)))  // slow pulse
        light.needsDisplay = true
    } else if finishedAt != nil {
        light.brightness = 0.3 + 0.7 * CGFloat(abs(sin(seconds * 4)))   // done: fast flash until I look
        light.needsDisplay = true
    } else {
        light.brightness = 1.0
        if stateChanged {
            light.needsDisplay = true
        }
    }
}

app.run()
