// Used by test_installed_menu_icons.py against the running, foreground app.
import AppKit
import ApplicationServices
import Vision

func attribute(_ element: AXUIElement, _ key: String) -> AnyObject? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
    return value
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
}

func title(_ element: AXUIElement) -> String {
    attribute(element, kAXTitleAttribute) as? String ?? ""
}

func frame(_ element: AXUIElement) -> CGRect {
    guard let position = attribute(element, kAXPositionAttribute),
          let size = attribute(element, kAXSizeAttribute) else { return .zero }
    var point = CGPoint.zero, dimensions = CGSize.zero
    AXValueGetValue(position as! AXValue, .cgPoint, &point)
    AXValueGetValue(size as! AXValue, .cgSize, &dimensions)
    return CGRect(origin: point, size: dimensions)
}

func pause(_ interval: TimeInterval) {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: interval))
}

func fail(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(1)
}

// Opt-in cold launch check. Ask the running app to quit normally so unsaved
// work can veto termination. Read the bar as soon as Accessibility exposes it.
func sampleLaunch() throws {
    let bundle = URL(fileURLWithPath: "/Applications/VidiStudio.app")
    let id = "Varunmanojkumar.VidiStudio"
    if let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
        guard running.terminate() else { fail("The app declined to quit") }
        for _ in 0..<500 where !running.isTerminated { pause(0.01) }
        guard running.isTerminated else { fail("The app is waiting to close") }
    }
    NSWorkspace.shared.openApplication(at: bundle, configuration: NSWorkspace.OpenConfiguration()) { _, error in
        if let error { fail(error.localizedDescription) }
    }
    let end = ProcessInfo.processInfo.systemUptime + 10
    var process: AXUIElement?
    var states: [[String]] = []
    var samples = 0
    while ProcessInfo.processInfo.systemUptime < end {
        if process == nil, let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            process = AXUIElementCreateApplication(app.processIdentifier)
        }
        if let process, let bar = attribute(process, kAXMenuBarAttribute) {
            let titles = children(bar as! AXUIElement).map(title)
            if !titles.isEmpty {
                if states.last != titles { states.append(titles) }
                samples += 1
            }
        }
        pause(0.003)
    }
    let result = try JSONSerialization.data(withJSONObject: ["samples": samples, "states": states])
    FileHandle.standardOutput.write(result)
}

if CommandLine.arguments.dropFirst().elementsEqual(["--sample-launch"]) {
    guard AXIsProcessTrusted() else { fail("Accessibility permission required") }
    try sampleLaunch()
    exit(0)
}

guard CommandLine.arguments.count >= 3, AXIsProcessTrusted(),
      let app = NSRunningApplication.runningApplications(withBundleIdentifier: "Varunmanojkumar.VidiStudio").first else {
    fail("Start VidiStudio and grant the test runner Accessibility access.")
}
// Only inspect the app that owns the displayed menu bar. SwiftUI's
// focused command set changes when another window takes the foreground.
func requireForeground() {
    guard app.isActive else { fail("VidiStudio lost foreground focus during the menu check") }
}
if !app.isActive { app.activate(options: []) }
pause(0.8)
requireForeground()
let process = AXUIElementCreateApplication(app.processIdentifier)
guard let bar = attribute(process, kAXMenuBarAttribute) else { fail("Could not read menu bar") }
let roots = children(bar as! AXUIElement)
var items = roots
var openMenus: [AXUIElement] = []
defer {
    for menu in openMenus.reversed() { AXUIElementPerformAction(menu, kAXCancelAction as CFString) }
}
if ["--section", "--gallery"].contains(CommandLine.arguments[1]) {
    let allowed = ["Show Transcript", "Show Summary", "Show Descriptions", "Show AD Transcript", "Show Overview"]
    let section = CommandLine.arguments[2]
    let gallery = CommandLine.arguments[1] == "--gallery"
    guard gallery || allowed.contains(section) else { fail("Unknown editor section") }
    for name in gallery ? ["Window", "VidiStudio"] : ["Project", "Editor Sections", section] {
        guard let item = items.first(where: { title($0) == name }),
              AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else { fail("Cannot select " + name) }
        pause(0.4)
        items = children(item).first.map(children) ?? []
    }
    exit(0)
}

let menuPath = CommandLine.arguments.dropFirst(2)
let allowsEmptyMenu = menuPath.first == "--allow-empty"
for name in menuPath.dropFirst(allowsEmptyMenu ? 1 : 0) {
    requireForeground()
    guard let item = items.first(where: {title($0) == name}),
          AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else { fail("Cannot open "+name) }
    pause(0.7)
    requireForeground()
    if children(item).first.map(frame)?.height ?? 0 == 0 {
        // AXPress can finish dismissing a previously tracked menu. Retry only
        // when there is no displayed menu, never when its contents differ.
        AXUIElementPerformAction(item, kAXPressAction as CFString)
        pause(0.7)
    }
    guard let menu = children(item).first else { fail("No open menu for "+name) }
    openMenus.append(menu)
    items = children(menu)
}
requireForeground()
let bounds = frame(openMenus.last!)
if allowsEmptyMenu, !items.contains(where: { !title($0).isEmpty }) {
    let result = try JSONSerialization.data(withJSONObject: ["menus": roots.map(title), "rows": [], "labels": []])
    FileHandle.standardOutput.write(result)
    exit(0)
}
guard bounds.width > 0, bounds.height > 0 else { fail("Menu is not displayed on the unlocked desktop") }
// A display rectangle can include floating controls from other apps. Capture
// the foreground app's own popup only. Core Graphics includes the transparent
// margin around the menu, while Accessibility reports the visible bounds.
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    as? [[String: Any]] ?? []
let candidates = windows.compactMap { info -> (UInt32, CGRect)? in
    guard info[kCGWindowOwnerPID as String] as? Int32 == app.processIdentifier,
          let id = info[kCGWindowNumber as String] as? UInt32,
          let raw = info[kCGWindowBounds as String] as? NSDictionary,
          let frame = CGRect(dictionaryRepresentation: raw),
          abs(frame.midX - bounds.midX) < 1, abs(frame.midY - bounds.midY) < 1,
          frame.contains(bounds),
          abs((frame.width - bounds.width) - (frame.height - bounds.height)) < 2 else { return nil }
    return (id, frame)
}
guard candidates.count == 1, let (windowID, frameBounds) = candidates.first else {
    fail("Menu is not displayed on the unlocked desktop")
}
let file = URL(fileURLWithPath: CommandLine.arguments[1])
let capture = Process()
capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
capture.arguments = ["-x", "-o", "-a", "-l" + String(windowID), file.path]
try capture.run()
capture.waitUntilExit()
requireForeground()
guard capture.terminationStatus == 0,
      let image = NSBitmapImageRep(data: try Data(contentsOf: file))?.cgImage else { fail("Menu capture failed") }
let scale = CGFloat(image.width) / frameBounds.width
let visible = bounds.offsetBy(dx: -frameBounds.minX, dy: -frameBounds.minY)
    .applying(CGAffineTransform(scaleX: scale, y: scale))
guard abs(CGFloat(image.height) - frameBounds.height * scale) < 1,
      let menuImage = image.cropping(to: visible),
      let png = NSBitmapImageRep(cgImage: menuImage).representation(using: .png, properties: [:]) else {
    fail("Menu capture failed")
}
try png.write(to: file)
let rows: [[String: Any]] = items.compactMap { item in
    let rect = frame(item)
    guard rect.height > 0, !title(item).isEmpty else { return nil }
    return ["title": title(item), "y": rect.midY-bounds.minY, "height":rect.height,
            "key": attribute(item, "AXMenuItemCmdChar") as? String ?? "",
            "modifiers": attribute(item, "AXMenuItemCmdModifiers") as? Int ?? 0]
}
// Keep accurate recognition for the complete rendered title. Use character
// positions from the fast recognizer for the first word, since the accurate
// recognizer sometimes includes the adjacent icon in the word's bounds.
let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
let positions = VNRecognizeTextRequest()
positions.recognitionLevel = .fast
try VNImageRequestHandler(cgImage: menuImage).perform([request, positions])
func leftEdge(of word: String, in candidate: VNRecognizedText) -> CGFloat? {
    let text = candidate.string
    var range = text.range(of: word, options: .caseInsensitive)
    // Mirror the two Vision spellings handled by normalized() in the Python test.
    if range == nil, word == "AI" || word == "OpenAI" {
        range = text.range(of: String(word.dropLast()) + "l", options: .caseInsensitive)
    }
    guard let range else { return nil }
    return try? candidate.boundingBox(for: range)?.boundingBox.minX
}
let labels: [[String: Any]] = (request.results ?? []).compactMap { observation in
    guard let candidate = observation.topCandidates(1).first else { return nil }
    let y = (1 - observation.boundingBox.midY) * bounds.height
    let word = rows.first { abs(($0["y"] as! CGFloat) - y) < 9 }
        .flatMap { ($0["title"] as? String)?.split(separator: " ").first }
        .map { String($0).replacingOccurrences(of: "…", with: "") }
    let x = word.flatMap { name -> CGFloat? in
        for item in positions.results ?? [] where abs((1 - item.boundingBox.midY) * bounds.height - y) < 8 {
            if let fast = item.topCandidates(1).first, let edge = leftEdge(of: name, in: fast) { return edge }
        }
        return leftEdge(of: name, in: candidate)
    } ?? observation.boundingBox.minX
    return ["text": candidate.string, "x": x * bounds.width, "y": y]
}
let data = try JSONSerialization.data(withJSONObject: ["menus": roots.map(title), "rows":rows,
    "windows": (attribute(process, kAXWindowsAttribute) as? [AXUIElement] ?? []).map(title),
    "width":bounds.width, "height":bounds.height, "labels":labels])
FileHandle.standardOutput.write(data)
