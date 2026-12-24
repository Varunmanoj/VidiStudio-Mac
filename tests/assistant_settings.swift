import SwiftUI
import AppKit

/// Exercise the production section, including the automatic packaged tool check,
/// without enabling the user's bridge or writing to their plugin marketplace.
@main struct AssistantSettingsTest {
    @MainActor @Observable final class Presentation { var expanded = false }
    @MainActor static func main() async {
        do { try await test() }
        catch { print("Settings test error: \(error)"); exit(1) }
    }
    @MainActor static func test() async throws {
        _ = NSApplication.shared
        let resources = Bundle.main.resourceURL!
        let temporary = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        precondition(resources.standardizedFileURL.path == temporary.standardizedFileURL.path)
        let installed = URL(fileURLWithPath: CommandLine.arguments[1])
        let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        try FileManager.default.createSymbolicLink(at: resources.appendingPathComponent("Engine"),
                                                  withDestinationURL: installed.deletingLastPathComponent())
        // Process-local defaults exercise the wrapping summary and reset control
        // without persisting any permissions or connecting a broker.
        UserDefaults.standard.register(defaults: ["assistantAlwaysAllowed.v1": ["projects", "transcript", "frames", "results", "audio", "video", "write"]])
        var checked = 0
        for width: CGFloat in [520, 740] {
            for dark in [false, true] {
                for developer in [false, true] {
                    let rect = NSRect(x: 0, y: 0, width: width, height: 740)
                    let state = Presentation()
                    let prompts = Binding(get: { state.expanded }, set: { state.expanded = $0 })
                    let host = NSHostingView(rootView: Form { AssistantSettings(developerMode: developer, promptsExpanded: prompts) }
                        .formStyle(.grouped).environment(\.colorScheme, dark ? .dark : .light))
                    let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    window.contentView = host
                    host.frame = rect
                    window.displayIfNeeded()
                    host.layoutSubtreeIfNeeded()
                    let service = ConnectedAssistants.shared
                    for _ in 0..<200 {
                        try await Task.sleep(for: .milliseconds(60))
                        if !service.checking && service.toolReport != nil { break }
                    }
                    precondition(!service.ready && service.project == nil)
                    guard let report = service.toolReport, report.tools == 45, report.gallery == 21,
                          AssistantSettings.prompts.count == 11, AssistantSettings.prompts.first?.0 == "Analyze This Video" else {
                        throw Failure("Missing packaged tool check.")
                    }
                    try await Task.sleep(for: .milliseconds(160))
                    host.layoutSubtreeIfNeeded()
                    let prefix = "assistant-mac-\(dark ? "dark" : "light")-\(Int(width))" + (developer ? "-developer" : "")
                    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw Failure("No bitmap.") }
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(prefix + ".png"))
                    // An offscreen host exposes native text values via its scroll view.
                    // VoiceOver's combined SwiftUI labels require a foreground app check.
                    var values: [String: NSRect] = [:]
                    var scrolling = false
                    var contentHeight: CGFloat = 0
                    func visit(_ view: NSView) {
                        if let scroll = view as? NSScrollView, let doc = scroll.documentView {
                            contentHeight = max(contentHeight, doc.frame.height)
                            scrolling = scrolling || (doc.frame.height > scroll.contentSize.height &&
                                                    doc.frame.width <= scroll.contentSize.width + 1)
                            for element in scroll.accessibilityChildren() ?? [] {
                                guard let node = element as? NSAccessibilityProtocol else { continue }
                                guard let value = node.accessibilityValue() as? String, !value.isEmpty else { continue }
                                values[value] = node.accessibilityFrame()
                            }
                        }
                        for subview in view.subviews { visit(subview) }
                    }
                    visit(host)
                    let expected = [service.toolStatus]
                    precondition(report.library_tools.count == 21 && report.editor_tools.count == 24)
                    precondition(report.library_tools.contains("check_openai_media_models") && report.library_tools.contains("compress_video_for_attachment") && report.library_tools.contains("get_project_details") &&
                                 report.library_tools.contains("get_transcript") &&
                                 report.editor_tools.contains("save_generated_summary"))
                    var frames: [NSRect] = []
                    for value in expected {
                        guard let frame = values[value], frame.width > 0, frame.height > 0,
                              frame.width <= width + 1, !frames.contains(where: { $0.intersects(frame) }) else {
                            throw Failure("Missing or overlapping status row. \(value) in \(values[value].debugDescription)")
                        }
                        frames.append(frame)
                    }
                    guard values["No open editor"] == nil,
                          AssistantSettings.prompts.allSatisfy({ values[$0.1] == nil }) else {
                        throw Failure("Inactive controls or expanded prompts in \(prefix).")
                    }
                    let collapsedHeight = contentHeight
                    guard collapsedHeight > 0 else { throw Failure("Missing scroll container.") }
                    for expand in [true, false] {
                        prompts.wrappedValue = expand
                        try await Task.sleep(for: .milliseconds(460))
                        host.layoutSubtreeIfNeeded()
                        values.removeAll()
                        scrolling = false
                        contentHeight = 0
                        visit(host)
                        // LazyVGrid materializes cells as they enter the viewport.
                        // Visit every row before checking all eleven prompt values.
                        if expand {
                            var list: NSScrollView?
                            func locateList(_ view: NSView) {
                                if let scroll = view as? NSScrollView,
                                   scroll.documentView?.frame.height == contentHeight { list = scroll }
                                for child in view.subviews { locateList(child) }
                            }
                            locateList(host)
                            guard let list, let doc = list.documentView else { throw Failure("No prompt viewport") }
                            let initial = list.contentView.bounds.origin
                            let step = max(1, list.contentSize.height / 2)
                            for page in 0..<20 {
                                let bottom = max(0, doc.frame.height - list.contentSize.height)
                                let offset = min(CGFloat(page) * step, bottom)
                                list.contentView.scroll(to: NSPoint(x: 0, y: offset))
                                list.reflectScrolledClipView(list.contentView)
                                try await Task.sleep(for: .milliseconds(120))
                                host.layoutSubtreeIfNeeded()
                                visit(host)
                                if offset >= doc.frame.height - list.contentSize.height { break }
                            }
                            list.contentView.scroll(to: initial)
                            list.reflectScrolledClipView(list.contentView)
                            if let left = values[AssistantSettings.prompts[0].1],
                               let right = values[AssistantSettings.prompts[1].1], left.maxX > right.minX {
                                throw Failure("Prompt columns overlap in \(prefix).")
                            }
                            print(prefix, "missing", AssistantSettings.prompts.filter { values[$0.1] == nil }.map { $0.0 })
                        }
                        guard expand ? scrolling && contentHeight > collapsedHeight : abs(contentHeight - collapsedHeight) < 2,
                              AssistantSettings.prompts.allSatisfy({ (values[$0.1] != nil) == expand }) else {
                            throw Failure("Prompts expansion \(expand) failed in \(prefix), \(contentHeight) vs \(collapsedHeight).")
                        }
                    }
                    let names = report.library_tools + report.editor_tools
                    guard Set(report.tool_descriptions.keys) == Set(names),
                          report.tool_descriptions["list_projects"] == "Share the All Projects list." else {
                        throw Failure("Incomplete tool descriptions.")
                    }
                    let expanded = NSHostingView(rootView: Form {
                        AssistantSettings(developerMode: developer, promptsExpanded: prompts, toolsExpanded: true)
                    }.formStyle(.grouped).environment(\.colorScheme, dark ? .dark : .light))
                    window.contentView = expanded
                    expanded.frame = rect
                    try await Task.sleep(for: .milliseconds(580))
                    expanded.layoutSubtreeIfNeeded()
                    contentHeight = 0
                    visit(expanded)
                    guard contentHeight > rect.height, let table = expanded.bitmapImageRepForCachingDisplay(in: expanded.bounds)
                    else { throw Failure("Missing scrollable tools table.") }
                    expanded.cacheDisplay(in: expanded.bounds, to: table)
                    try table.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(prefix + "-tools.png"))
                    checked += 1
                    window.close()
                }
            }
        }
        print("PASS: \(checked) Mac Settings layouts, scroll access and distinct native status values.")
    }

    struct Failure: Error {
        let reason: String
        init(_ message: String) { reason = message }
    }
}
