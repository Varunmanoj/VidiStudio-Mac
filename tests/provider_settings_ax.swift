// Native accessibility smoke for the installed provider controls.
// Never request a secure field's AXValue or alter a credential.
import ApplicationServices
import AppKit

func get(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
}
func text(_ element: AXUIElement, _ key: String) -> String { get(element, key) as? String ?? "" }
func children(_ e: AXUIElement) -> [AXUIElement] { (get(e,"AXChildren") as? [AXUIElement]) ?? [] }
func tree(_ e: AXUIElement) -> [AXUIElement] {
    var result: [AXUIElement] = []
    var seen = Set<AXUIElement>()
    func visit(_ element: AXUIElement) {
        guard seen.insert(element).inserted else { return }
        result.append(element)
        for child in children(element) { visit(child) }
    }
    visit(e)
    return result
}
func perform(_ e: AXUIElement, _ action: String) {
    _ = AXUIElementPerformAction(e,action as CFString)
}
func find(_ condition: () -> AXUIElement?) -> AXUIElement? {
    for _ in 0..<110 {
        if let e = condition() { return e }
        Thread.sleep(forTimeInterval: 0.15)
    }
    return nil
}
func title(_ e: AXUIElement) -> String {
    for key in ["AXTitle","AXDescription"] {
        let value = text(e,key)
        if !value.isEmpty { return value }
    }
    return text(e,"AXRole") == "AXStaticText" ? text(e,"AXValue") : ""
}
func fail(_ reason: String) -> Never { print(reason); exit(1) }

func sameNameProjectSources(_ name: String) -> [String] {
    ["\(name), Local video", "\(name), YouTube video"]
}

let args = Array(CommandLine.arguments.dropFirst())
guard AXIsProcessTrusted() else { fail("Accessibility permission unavailable") }
guard let running = NSWorkspace.shared.runningApplications.first(where: {
    $0.bundleURL?.path == "/Applications/VidiStudio.app"
}) else { fail("Installed VidiStudio is not running") }
let app = AXUIElementCreateApplication(running.processIdentifier)
_ = AXUIElementSetMessagingTimeout(app, 15)
func settings() -> AXUIElement? {
    (get(app,"AXWindows") as? [AXUIElement])?.first {
        text($0,"AXIdentifier") == "com_apple_SwiftUI_Settings_window"
    }
}
// On first access SwiftUI can report the inspector's container until an
// accessibility client queries its children. Materialize only the disclosure,
// then ask the app again. Never set focus or accept the group as the result.
func focusedHistoryDisclosure() -> AXUIElement? {
    let id = "inspector-section-AI Processing"
    func focused() -> AXUIElement? {
        guard let node = get(app, "AXFocusedUIElement") else { return nil }
        return (node as! AXUIElement)
    }
    func readDisclosure(_ node: AXUIElement) -> Bool {
        if ["AXList", "AXOutline", "AXTable"].contains(text(node, "AXRole")) { return false }
        if text(node, "AXIdentifier") == id {
            _ = get(node, "AXFocused")
            return true
        }
        return children(node).reversed().contains(where: readDisclosure)
    }
    guard var node = focused() else { return nil }
    if text(node, "AXRole") == "AXGroup", readDisclosure(node), let actual = focused() {
        node = actual
    }
    guard text(node, "AXRole") == "AXDisclosureTriangle", text(node, "AXIdentifier") == id else { return nil }
    return node
}
// Run on a paused, completed local test copy with transcript, summary, descriptions
// and at least one OpenAI recording. Only read the focused inspector, never all
// transcript rows. Return to Transcript after the last check.
if args.contains("--project-language") {
    guard let editor = (get(app,"AXWindows") as? [AXUIElement])?.first(where: {
        text($0, "AXIdentifier").hasPrefix("project-editor-")
    }) else { fail("Open a project editor to test Project Language.") }
    _ = running.activate(options: [])
    if let current = settings(), let close = get(current, "AXCloseButton") {
        perform(close as! AXUIElement, "AXPress")
    }
    perform(editor, "AXRaise")
    _ = AXUIElementSetAttributeValue(editor, "AXMain" as CFString, kCFBooleanTrue)
    Thread.sleep(forTimeInterval: 0.55)
    func press(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            event?.flags = flags
            event?.postToPid(running.processIdentifier)
        }
    }
    press(43, [.maskCommand, .maskShift])
    guard let window = find({ settings() }) else { fail("Project Settings did not open.") }
    func y(_ element: AXUIElement) -> CGFloat? {
        guard let raw = get(element, "AXPosition") else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(raw as! AXValue, .cgPoint, &point) ? point.y : nil
    }
    func verify() -> String? {
        guard let provider = find({ tree(window).first {
                  ["project-video-provider", "youtube-video-provider"].contains(text($0, "AXIdentifier"))
              } }),
              let language = tree(window).first(where: { text($0, "AXIdentifier") == "settings-project-language" }),
              get(language, "AXEnabled") as? Bool == true else { return "Missing the directly enabled Project Language picker." }
        guard let first = y(provider), let next = y(language), next > first, next - first < 70 else {
            return "Project Language is not directly below the provider."
        }
        perform(language, "AXScrollToVisible")
        AXUIElementSetMessagingTimeout(language, 0.5)
        perform(language, "AXShowMenu")
        let english = find { tree(window).first { text($0, "AXRole") == "AXMenuItem" && title($0) == "English" } }
        press(53)
        Thread.sleep(forTimeInterval: 0.25)
        return english == nil ? "Opening Project Settings must expose generation language choices." : nil
    }
    func resize(_ size: CGSize) {
        var value = size
        _ = AXUIElementSetAttributeValue(window, "AXSize" as CFString, AXValueCreate(.cgSize, &value)!)
        Thread.sleep(forTimeInterval: 0.35)
    }
    if let issue = verify() { fail(issue) }
    if let value = get(window, "AXSize") {
        var size = CGSize.zero
        if AXValueGetValue(value as! AXValue, .cgSize, &size) && size.width > 760 {
            resize(CGSize(width: 760, height: size.height))
            let issue = verify()
            resize(size)
            if let issue { fail("Compact window: " + issue) }
        }
    }
    if let close = get(window, "AXCloseButton") { perform(close as! AXUIElement, "AXPress") }
    print("PASS: Project Language is directly editable below the provider and exposes language choices on first open.")
    exit(0)
}
if args.contains("--description-voices") {
    guard let editor = (get(app, "AXWindows") as? [AXUIElement])?.first(where: {
        text($0, "AXIdentifier").hasPrefix("project-editor-") && title($0).hasSuffix("— Descriptions")
    }) else { fail("Open Descriptions in a local project with saved OpenAI audio and at least one missing recording.") }
    _ = running.activate(options: [])
    perform(editor, "AXRaise")
    let labels = tree(editor).map(title)
    guard labels.contains(where: { $0.contains("Voice · ") && $0.contains("(OpenAI Voices)") }),
          labels.contains(where: { $0.contains("Voice for generation · ") }) else {
        fail("The native row labels did not identify both a saved OpenAI voice and the voice for generation.")
    }
    print("PASS: Description row accessibility identifies the saved OpenAI voice and the configured voice for missing audio.")
    exit(0)
}
if args.contains("--tabs") {
    guard let target = (get(app,"AXWindows") as? [AXUIElement])?.first(where: {
        text($0, "AXIdentifier").hasPrefix("project-editor-") && title($0).hasSuffix("— Transcript")
    }) else { fail("Open the Transcript tab of the test copy") }
    _ = running.activate(options: [])
    perform(target, "AXRaise")
    _ = AXUIElementSetAttributeValue(target, "AXMain" as CFString, kCFBooleanTrue)
    Thread.sleep(forTimeInterval: 0.65)
    func menu(_ path: [String]) {
        guard let bar = get(app, "AXMenuBar") else { fail("Missing menu bar") }
        var items = children(bar as! AXUIElement)
        for level in path {
            guard let item = items.first(where: { title($0) == level }),
                  get(item, "AXEnabled") as? Bool == true else { fail("Missing or disabled \(level)") }
            perform(item, "AXPress")
            Thread.sleep(forTimeInterval: 0.4)
            items = children(item).first.map(children) ?? []
        }
    }
    func focusedGroup() -> AXUIElement? {
        guard let node = focusedHistoryDisclosure(),
              let parent = get(node,"AXParent") else { return nil }
        return (parent as! AXUIElement)
    }
    func verifyBounds(_ group: AXUIElement, _ control: String) {
        var size = CGSize.zero
        if let rect = get(group, "AXSize") { _ = AXValueGetValue(rect as! AXValue, .cgSize, &size) }
        guard size.width > 50 && size.height > 15 else { fail("Missing bounds for \(control)") }
        var origin = CGPoint.zero
        if let pos = get(group,"AXPosition") { _ = AXValueGetValue(pos as! AXValue, .cgPoint, &origin) }
        for child in children(group) {
            guard let frame = get(child, "AXSize"), let point = get(child, "AXPosition") else { continue }
            var childSize = CGSize.zero, childOrigin = CGPoint.zero
            _ = AXValueGetValue(frame as! AXValue, .cgSize, &childSize)
            _ = AXValueGetValue(point as! AXValue, .cgPoint, &childOrigin)
            if childSize.width > 0 && (childOrigin.x < origin.x - 2 || childOrigin.x + childSize.width > origin.x + size.width + 2) {
                fail("Row outside \(control) width")
            }
        }
    }
    let tabs = ["Transcript", "Summary", "Descriptions", "AD Transcript", "Overview"]
    for section in tabs {
        if section != "Transcript" { menu(["Project", "Editor Sections", "Show " + section]) }
        guard find({ title(target).hasSuffix("— " + section) ? target : nil }) != nil else {
            fail("Wrong section, expected \(section)")
        }
        menu(["Project", "AI Processing", "Show Processing History"])
        guard let group = find({ focusedGroup() }) else { fail("No processing focus in \(section)") }
        verifyBounds(group, section)
        let fields = tree(group).map(title)
        let transcript = ["Transcript", "AD Transcript", "Overview"].contains(section)
        let descriptions = ["Descriptions", "AD Transcript", "Overview"].contains(section)
        let summary = ["Summary", "Overview"].contains(section)
        for (key, expected) in [("Created with · Transcript", transcript), ("Transcript timing", transcript),
                                ("Created with · Summary", summary), ("Created with · Audio Descriptions", descriptions),
                                ("Description timing", descriptions), ("Created with · Narration", descriptions)] {
            guard fields.contains(where: { $0.hasPrefix(key + ":") }) == expected else {
                fail("Wrong scope for \(key) in \(section)")
            }
        }
        guard fields.contains(where: { $0.hasPrefix("Analysis provider:") && ($0.contains("OpenAI") || $0.contains("Gemini")) }),
              !fields.contains(where: { $0.hasPrefix("Next run") || $0.contains("gpt-") || $0.contains("gemini-") }),
              fields.contains(where: { $0.contains("GPT") }),
              !descriptions || fields.contains(where: { $0.contains("GPT Realtime") }),
              section == "Summary" || fields.contains(where: { $0.contains("OpenAI · ") && $0.contains(" segment") }) else {
            fail("Missing friendly model or segment count in \(section)")
        }
        if section == "Overview" {
            guard let card = tree(target).first(where: { title($0) == "Saved processing by task" && text($0,"AXRole") == "AXGroup" }) else {
                fail("Missing saved processing group in Overview")
            }
            verifyBounds(card, "Overview processing card")
            let rows = tree(card).map(title)
            for name in ["Transcript text", "Transcript timing", "Summary", "Description text", "Description timing", "Narration audio"] {
                guard rows.contains(where: { $0.hasPrefix(name + ":") }) else { fail("Missing \(name) in Overview") }
            }
        }
        print("PASS", section, "saved task scope, models and history focus")
    }
    menu(["Project", "Editor Sections", "Show Transcript"])
    exit(0)
}

// Run on All Projects, or with one editor open on a completed local test project.
if args.contains("--commands") {
    let editor = args.contains("--editor")
    guard let target = (get(app, "AXWindows") as? [AXUIElement])?.first(where: {
        let id = text($0, "AXIdentifier")
        return editor ? id.hasPrefix("project-editor-") : id == "studio"
    }) else { fail("Requested VidiStudio window is not open") }

    func closeSettings() {
        if let w = settings(), let button = get(w, "AXCloseButton") {
            perform(button as! AXUIElement, "AXPress")
            Thread.sleep(forTimeInterval: 0.45)
        }
    }
    func activateTarget() {
        _ = running.activate(options: [])
        perform(target, "AXRaise")
        _ = AXUIElementSetAttributeValue(target, "AXMain" as CFString, kCFBooleanTrue)
        Thread.sleep(forTimeInterval: 0.6)
        guard get(target, "AXMain") as? Bool == true else { fail("Target window is not active") }
    }
    func processingMenu() -> [AXUIElement] {
        guard let bar = get(app, "AXMenuBar") else { fail("Missing menu bar") }
        var items = children(bar as! AXUIElement)
        for level in ["Project", "AI Processing"] {
            guard let item = items.first(where: { title($0) == level }) else { fail("Missing menu \(level)") }
            perform(item, "AXPress")
            Thread.sleep(forTimeInterval: 0.45)
            items = children(item).first.map(children) ?? []
        }
        let actions = items.filter { !title($0).isEmpty }
        let expected = ["AI Provider Settings…", "Narration Settings…"] + (editor ? ["Show Processing History"] : [])
        let keys = actions.map { text($0, "AXMenuItemCmdChar").uppercased() }
        guard actions.map(title) == expected, keys == (editor ? ["P", "V", "H"] : ["P", "V"]),
              actions.allSatisfy({ get($0, "AXEnabled") as? Bool == true }) else {
            fail("Unexpected AI Processing menu \(actions.map(title)) with keys \(keys)")
        }
        return actions
    }
    func shortcut(_ code: CGKeyCode) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            event?.flags = [.maskCommand, .maskAlternate, .maskShift]
            event?.postToPid(running.processIdentifier)
        }
    }
    closeSettings()
    for useShortcut in [false, true] {
        for i in 0..<(editor ? 3 : 2) {
            activateTarget()
            if useShortcut { shortcut([35, 9, 4][i]) }
            else { perform(processingMenu()[i], "AXPress") }
            if i < 2 {
                let identifier = i == 0 ? "openai-api-key" : "narration-source"
                guard let control = find({ settings().flatMap { w in
                    tree(w).first { text($0, "AXIdentifier") == identifier }
                } }) else { fail("Did not navigate to \(identifier)") }
                if i == 1 && editor && text(control, "AXValue") != "Local video" {
                    fail("Wrong narration source for local project")
                }
                closeSettings()
            } else {
                // SwiftUI's native macOS disclosure reports a numeric AXValue. Ask the
                // application for keyboard focus instead of materializing every media row.
                func focusedHistory(expanded: Bool) -> AXUIElement? {
                    guard let item = focusedHistoryDisclosure(),
                          text(item, "AXDescription") == "AI Processing, " + (expanded ? "Expanded" : "Collapsed"),
                          (get(item, "AXValue") as? NSNumber)?.boolValue == expanded else { return nil }
                    return item
                }
                guard let disclosure = find({ focusedHistory(expanded: true) }) else {
                    fail("Processing history did not expand and receive keyboard focus")
                }
                if !useShortcut {
                    perform(disclosure, "AXPress")
                    guard find({ focusedHistory(expanded: false) }) != nil else {
                        fail("Could not collapse the history before testing its shortcut")
                    }
                }
            }
            print("PASS", useShortcut ? "shortcut" : "menu", ["AI", "Narration", "Processing history"][i])
        }
    }
    exit(0)
}

if let option = args.firstIndex(of: "--gallery-project-sources"), args.indices.contains(option + 1) {
    let expected = sameNameProjectSources(args[option + 1])
    _ = running.activate(options: [])
    guard let gallery = find({ (get(app, "AXWindows") as? [AXUIElement])?.first {
        text($0, "AXIdentifier") == "studio" || title($0).contains("All Projects")
    } }) else { fail("Open All Projects to verify source announcements.") }
    perform(gallery, "AXRaise")
    _ = AXUIElementSetAttributeValue(gallery, "AXMain" as CFString, kCFBooleanTrue)
    func isTable() -> Bool {
        tree(gallery).contains { text($0, "AXRole") == "AXTable" }
    }
    let startedInTable = isTable()
    func changeLayout(table: Bool) {
        let key: CGKeyCode = table ? 18 : 19
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
            event?.flags = [.maskCommand, .maskAlternate]
            event?.postToPid(running.processIdentifier)
        }
    }
    var failedLayout: String?
    for table in [false, true] {
        if isTable() != table { changeLayout(table: table) }
        guard find({
            guard isTable() == table else { return nil }
            let labels = tree(gallery).map(title)
            return expected.allSatisfy { name in
                labels.contains { table ? $0 == name : $0.hasPrefix(name + ", duration ") }
            } ? gallery : nil
        }) != nil else {
            failedLayout = table ? "list" : "grid"
            break
        }
    }
    if isTable() != startedInTable { changeLayout(table: startedInTable) }
    if let failedLayout { fail("All Projects \(failedLayout) lacked the local and YouTube accessible names.") }
    print("PASS: Both gallery layouts expose the local and YouTube sources of same-name projects.")
    exit(0)
}

if !args.contains("--inspect") {
    _ = running.activate(options: [])
    if settings() == nil {
        guard let bar = get(app,"AXMenuBar") else { fail("No Mac menu bar") }
        let menuBar = bar as! AXUIElement
        guard let open = tree(menuBar).first(where: {
            text($0, "AXRole") == "AXMenuItem" && (text($0,"AXMenuItemCmdChar") == "," || title($0) == "Settings…")
        }) else { fail("No native Settings command") }
        perform(open,"AXPress")
    }
}
guard let window = find({ settings() }) else { fail("Settings window unavailable") }

struct TestFailure: Error, CustomStringConvertible {
    var description: String
    init(_ text: String) { description = text }
}

func verifyProviderMatrix() throws {
    let pid = running.processIdentifier
    func wait(_ seconds: Double = 0.22) { Thread.sleep(forTimeInterval: seconds) }
    func dimensions(_ e: AXUIElement) -> CGRect {
        var size = CGSize.zero, point = CGPoint.zero
        if let rect = get(e, "AXSize") { _ = AXValueGetValue(rect as! AXValue, .cgSize, &size) }
        if let pos = get(e, "AXPosition") { _ = AXValueGetValue(pos as! AXValue, .cgPoint, &point) }
        return CGRect(origin: point, size: size)
    }
    func resize(_ requested: CGSize) {
        var target = requested
        _ = AXUIElementSetAttributeValue(window, "AXSize" as CFString, AXValueCreate(.cgSize, &target)!)
        wait(0.36)
    }
    func name(_ view: AXUIElement) -> String {
        if let label = get(view, "AXTitleUIElement") {
            let s = title(label as! AXUIElement)
            if !s.isEmpty { return s }
        }
        return title(view)
    }
    func section(_ key: String) throws {
        guard let row = find({ tree(window).first {
            text($0, "AXRole") == "AXRow" && tree($0).contains { title($0) == key }
        } }) else { throw TestFailure("Missing \(key) section") }
        _ = AXUIElementSetAttributeValue(row, "AXSelected" as CFString, kCFBooleanTrue)
        perform(window, "AXRaise")
        wait()
    }
    func field(_ key: String) throws -> AXUIElement {
        guard let e = find({ tree(window).first { text($0, "AXIdentifier") == key } }) else {
            throw TestFailure("Missing \(key)")
        }
        return e
    }
    func menus() -> [AXUIElement] {
        tree(window).filter { text($0, "AXRole") == "AXMenu" }
    }
    func cancelMenu() {
        guard !menus().isEmpty else { return }
        for down in [true,false] {
            CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.postToPid(pid)
        }
        wait()
    }
    func appearance() throws -> AXUIElement {
        try section("Appearance")
        guard let popup = find({ tree(window).first {
            text($0, "AXRole") == "AXPopUpButton" && name($0) == "Appearance"
        } }) else { throw TestFailure("Missing Appearance picker") }
        return popup
    }
    func setAppearance(_ choice: String) throws {
        let popup = try appearance()
        guard text(popup, "AXValue") != choice else { return }
        perform(popup, "AXPress")
        wait()
        guard let item = menus().flatMap(children).first(where: {title($0) == choice}) else {
            cancelMenu()
            throw TestFailure("Could not select \(choice) in the Appearance menu")
        }
        perform(item, "AXPress")
        wait(0.48)
        guard text(try appearance(), "AXValue") == choice else {
            throw TestFailure("Could not verify \(choice) appearance")
        }
    }
    func scroll(_ e: AXUIElement, _ key: String, focus: Bool = false) throws {
        perform(e, "AXScrollToVisible")
        if focus { _ = AXUIElementSetAttributeValue(e, "AXFocused" as CFString, kCFBooleanTrue) }
        wait(0.38)
        // SwiftUI pickers can lack AXScrollToVisible. Use the containing form’s
        // vertical scroll bar and verify the actual control bounds after scrolling.
        if let area = tree(window).first(where: {
            text($0, "AXRole") == "AXScrollArea" && dimensions($0).width > 300 && tree($0).contains(e)
        }) {
            for _ in 0..<14 {
                let rect = dimensions(e), bounds = dimensions(area).insetBy(dx: 0, dy: 2)
                if bounds.contains(rect) { break }
                guard let raw = get(area, "AXVerticalScrollBar") else { break }
                let bar = raw as! AXUIElement
                let offset = (get(bar, "AXValue") as? NSNumber)?.doubleValue ?? 0
                let step = rect.maxY > bounds.maxY ? 0.1 : -0.1
                let target = min(1, max(0, offset + step))
                guard offset != target, AXUIElementSetAttributeValue(bar, "AXValue" as CFString,
                    NSNumber(value: target)) == .success else { break }
                wait(0.26)
            }
            guard dimensions(area).contains(dimensions(e)) else {
                throw TestFailure("Cannot scroll \(key) into view")
            }
        }
        let rect = dimensions(e), bounds = dimensions(window)
        guard rect.width >= 10, rect.height >= 10, bounds.insetBy(dx: -1, dy: -1).contains(rect),
              !name(e).isEmpty else {
            throw TestFailure("Inaccessible \(key) at \(rect) in \(bounds)")
        }
    }
    // SwiftUI can rebuild the picker while a compact form scrolls. Only retry an
    // absent menu. A menu with wrong choices or state is always a test failure.
    func openPicker(_ id: String) throws -> [AXUIElement] {
        for action in ["AXShowMenu", "AXPress"] {
            let picker = try field(id)
            try scroll(picker, id, focus: true)
            guard get(picker, "AXEnabled") as? Bool == true else {
                throw TestFailure("Disabled picker \(id)")
            }
            AXUIElementSetMessagingTimeout(picker, 0.35)
            perform(picker, action)
            for _ in 0..<10 {
                wait(0.15)
                let items = menus().flatMap(children).filter { text($0,"AXRole") == "AXMenuItem" && !title($0).isEmpty }
                if !items.isEmpty { return items }
            }
            cancelMenu()
        }
        throw TestFailure("No accessible menu for \(id)")
    }
    func checkMenu(_ id: String, expected: [String], enabled: [String: Bool] = [:]) throws {
        defer { cancelMenu() }
        let items = try openPicker(id)
        let names = items.map(title)
        guard names == expected, items.filter({ !text($0, "AXMenuItemMarkChar").isEmpty }).count == 1 else {
            throw TestFailure("Missing or unchecked \(id) menu. Found \(names)")
        }
        for item in items {
            if let allowed = enabled[title(item)], get(item, "AXEnabled") as? Bool != allowed {
                throw TestFailure("Wrong enabled state in \(id) for \(title(item)), expected \(allowed)")
            }
        }
        print("Verified choices, availability and one selection", id)
    }
    cancelMenu()
    if args.contains("--openai-tuning") {
        let initialAppearance = text(try appearance(), "AXValue")
        defer { try? setAppearance(initialAppearance) }
        for style in ["Light", "Dark"] {
            try setAppearance(style)
            try section("Narration")
            let engine = try field("narration-engine")
            try scroll(engine, "Speech engine")
            guard text(engine, "AXValue") == "OpenAI Voices" else {
                throw TestFailure("Select OpenAI Voices for the source being checked.")
            }
            let ids = ["openai-voice", "openai-speech-rate", "openai-speech-pitch", "openai-speech-volume"]
            let shown = tree(window).map { text($0, "AXIdentifier") }.filter(ids.contains)
            guard shown == ids else { throw TestFailure("Incorrect OpenAI voice and tuning traversal order: \(shown)") }
            for (id, label, values) in [
                ("openai-speech-rate", "Speech rate", Array(stride(from: 50, through: 150, by: 10))),
                ("openai-speech-pitch", "Pitch", Array(stride(from: 80, through: 120, by: 5))),
                ("openai-speech-volume", "Speech volume", Array(stride(from: 10, through: 100, by: 10)))
            ] {
                let picker = try field(id)
                guard text(picker, "AXRole") == "AXSlider", name(picker) == label,
                      let original = get(picker, "AXValue") else {
                    throw TestFailure("Missing OpenAI slider, named percentage, or accessible value for \(id)")
                }
                try scroll(picker, label, focus: true)
                let atMaximum = CFEqual(original, get(picker, "AXMaxValue")) || text(picker, "AXValue") == "\(values.last!)%"
                let forward = atMaximum ? "AXDecrement" : "AXIncrement"
                let reverse = atMaximum ? "AXIncrement" : "AXDecrement"
                perform(picker, forward)
                wait()
                guard let changed = get(picker, "AXValue"), !CFEqual(original, changed) else {
                    throw TestFailure("Could not adjust the native slider for \(id)")
                }
                perform(picker, reverse)
                wait()
                guard let restored = get(picker, "AXValue"), CFEqual(original, restored) else {
                    throw TestFailure("Could not restore the \(id) slider value")
                }
                try checkMenu(id, expected: values.map { "\($0)%" })
            }
            let restore = try field("openai-controls-reset")
            let play = try field("openai-voice-sample")
            try scroll(restore, "Restore Defaults", focus: true)
            guard name(restore) == "Restore Defaults", dimensions(play).midX < dimensions(restore).midX,
                  abs(dimensions(play).midY - dimensions(restore).midY) < 8 else {
                throw TestFailure("Restore Defaults must be next to Play Sample.")
            }
            let sliders = try ids.dropFirst().map { try field($0) }
            let originals = sliders.compactMap { get($0, "AXValue") }
            if originals.count == sliders.count && originals.allSatisfy({
                ($0 as? String)?.contains("100") == true || ($0 as? NSNumber)?.doubleValue == 1
            }) {
                for slider in sliders { perform(slider, "AXDecrement") }
                wait()
                perform(restore, "AXPress")
                wait()
                guard zip(sliders, originals).allSatisfy({ slider, original in
                    get(slider, "AXValue").map { CFEqual($0, original) } ?? false
                }) else { throw TestFailure("Restore Defaults did not reset all three sliders.") }
            }
            print("PASS: OpenAI narration tuning and Restore Defaults in", style)
        }
        return
    }
    if args.contains("--language-settings") {
        try section("AI")
        let provider = try field("local-ai-provider")
        let localLanguage = try field("gemini-output-language")
        let youtubeLanguage = try field("youtube-output-language")
        let lastOverride = try field("local-provider-text_rewrite")
        guard dimensions(provider).midY < dimensions(lastOverride).midY,
              dimensions(lastOverride).midY < dimensions(localLanguage).midY,
              dimensions(localLanguage).midY < dimensions(youtubeLanguage).midY else {
            throw TestFailure("The provider controls must precede both generation languages.")
        }
        let defaults = URL(fileURLWithPath: "/Applications/VidiStudio.app/Contents/Resources/Engine/_internal/ai-defaults.json")
        guard let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: defaults)) as? [String: Any],
              let languages = catalog["outputLanguageOptions"] as? [String: String],
              let openAICodes = catalog["openAIOutputLanguageCodes"] as? [String] else {
            throw TestFailure("Missing packaged language choices.")
        }
        let taskProviders = try ["transcript", "summary", "audio_descriptions"].map { task in
            text(try field("local-provider-" + task), "AXValue")
        }
        let includesOpenAI = taskProviders.contains { $0.contains("OpenAI") }
        func labels(_ entries: [String: String]) -> [String] {
            ["Auto"] + entries.values.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        let allowed = Set(openAICodes)
        let localEntries = includesOpenAI ? languages.filter { allowed.contains($0.key) } : languages
        try checkMenu("gemini-output-language", expected: labels(localEntries))
        try checkMenu("youtube-output-language", expected: labels(languages))
        return
    }
    if let option = args.firstIndex(of: "--project-picker-sources"), args.indices.contains(option + 1) {
        let expected = Set(sameNameProjectSources(args[option + 1]))
        try section("Projects")
        let picker = try field("settings-project-choice")
        AXUIElementSetMessagingTimeout(picker, 0.5)
        perform(picker, "AXPress")
        defer { cancelMenu() }
        guard find({
            menus().first { menu in expected.isSubset(of: Set(children(menu).map(title))) }
        }) != nil else {
            throw TestFailure("Project settings for must expose both the local and YouTube project sources.")
        }
        print("PASS: Project Settings exposes distinct source names for same-name choices.")
        return
    }
    if let option = args.firstIndex(of: "--open-listed-project"), args.indices.contains(option + 1) {
        let projectName = args[option + 1]
        try section("Projects")
        let button = try field("settings-open-listed-project")
        try scroll(button, "Open Project menu", focus: true)
        AXUIElementSetMessagingTimeout(button, 0.5)
        perform(button, "AXPress")
        if let duplicate = args.firstIndex(of: "--verify-duplicate-project-name"), args.indices.contains(duplicate + 1) {
            let expected = Set(sameNameProjectSources(args[duplicate + 1]))
            guard find({ menus().first { menu in expected.isSubset(of: Set(children(menu).map(title))) } }) != nil else {
                cancelMenu()
                throw TestFailure("Same-name library projects must expose their respective sources.")
            }
        }
        guard let choice = find({ menus().flatMap(children).first {
            let spokenName = title($0)
            return ["Local video", "YouTube video", "Cloud Storage video"].contains { spokenName == "\(projectName), \($0)" }
                && get($0, "AXEnabled") as? Bool == true
        } }) else {
            cancelMenu()
            throw TestFailure("The Settings button did not list the requested project.")
        }
        perform(choice, "AXPress")
        guard find({ (get(app, "AXWindows") as? [AXUIElement])?.first {
            text($0, "AXIdentifier").hasPrefix("project-editor-") && title($0).hasPrefix(projectName)
        } }) != nil, find({ tree(window).first {
            ["project-video-provider","youtube-video-provider"].contains(text($0, "AXIdentifier"))
        } }) != nil else {
            throw TestFailure("Selecting the listed project did not open its editor and update Settings.")
        }
        print("PASS: Open Project menu opened the requested library project.", projectName)
        return
    }
    if args.contains("--empty-projects") {
        let initialSize = dimensions(window).size
        let initialTheme = text(try appearance(), "AXValue")
        do {
            for theme in ["Light", "Dark"] {
                try setAppearance(theme)
                for page in ["Appearance", "Projects", "Narration", "AI", "Storage", "Help", "About"] {
                    try section(page)
                    let heading = try field("settings-page-title")
                    guard name(heading) == page, dimensions(heading).height > 0 else {
                        throw TestFailure("Settings must show the selected page heading: " + page + " in " + theme)
                    }
                }
                print("PASS: Settings page headings", theme)
                for width in [initialSize.width, min(initialSize.width, 740)] {
                    resize(CGSize(width: width, height: initialSize.height))
                    try section("Projects")
                    guard name(try field("settings-page-title")) == "Projects" else {
                        throw TestFailure("Projects lost its accessible page heading.")
                    }
                    let openProject = try field("settings-open-listed-project")
                    let card = dimensions(try field("settings-no-open-projects-card"))
                    let title = dimensions(try field("settings-no-open-projects-title"))
                    let messageElement = try field("settings-no-open-projects-message")
                    guard name(messageElement) == "Open a project to manage its project-specific settings." else {
                        throw TestFailure("Unexpected No Open Projects message.")
                    }
                    let message = dimensions(messageElement)
                    guard card.width >= 140, title.width > 0, message.width > 0,
                          card.insetBy(dx: -1, dy: -1).contains(title),
                          card.insetBy(dx: -1, dy: -1).contains(message),
                          abs(title.midX - card.midX) <= 1, abs(message.midX - card.midX) <= 1,
                          abs(dimensions(openProject).midX - card.midX) <= 1,
                          get(openProject, "AXEnabled") as? Bool == true else {
                        throw TestFailure("No Open Projects must be centered in its card. Card: \(card), title: \(title), message: \(message)")
                    }
                    print("PASS: centered No Open Projects", theme, Int(dimensions(window).width))
                }
            }
        } catch {
            resize(initialSize)
            try? setAppearance(initialTheme)
            throw error
        }
        resize(initialSize)
        try setAppearance(initialTheme)
        try section("Projects")
        return
    }
    func geminiChoices(_ id: String) throws -> [String] {
        let picker = try field("gemini-model-" + id)
        try scroll(picker, id, focus: true)
        AXUIElementSetMessagingTimeout(picker, 0.35)
        perform(picker, "AXShowMenu")
        wait()
        defer { cancelMenu() }
        let choices = menus().flatMap(children).filter {
            text($0, "AXRole") == "AXMenuItem" && get($0, "AXEnabled") as? Bool == true
        }.map(title).filter { !$0.isEmpty }
        guard !choices.isEmpty else { throw TestFailure("Missing Gemini choices for " + id) }
        guard Set(choices).count == choices.count,
              choices.allSatisfy({ !$0.contains("gemini-") && !$0.contains("Flash Lite") && !$0.contains("Latest") }) else {
            throw TestFailure("Duplicated or internal Gemini model labels for " + id)
        }
        print("Gemini choices", id, choices)
        return choices
    }
    func verifyQuality() throws {
        let quality = try field("openai-quality")
        let original = text(quality, "AXValue")
        let presets = ["Lower cost", "Balanced", "Higher quality"]
        let modelIDs = ["transcript", "local_video", "summary", "audio_descriptions", "screen_text", "text_rewrite"]
        let ids = Set(modelIDs.map { "openai-model-" + $0 } + ["openai-reasoning", "openai-detail"])
        func verifyRows(_ value: String) throws {
            let visible = tree(window).map { text($0, "AXIdentifier") }.filter { ids.contains($0) }
            guard text(quality, "AXValue") == value, Set(visible) == (value == "Custom" ? ids : []) else {
                throw TestFailure("Unexpected OpenAI controls for \(value): \(visible)")
            }
        }
        try verifyRows(original)
        // Leave a user's individual Custom choices intact.
        guard presets.contains(original), get(quality, "AXEnabled") as? Bool == true else { return }
        func select(_ value: String) throws {
            let items = try openPicker("openai-quality")
            guard let item = items.first(where: { title($0) == value }),
                  get(item, "AXEnabled") as? Bool == true else {
                cancelMenu()
                throw TestFailure("Unavailable Quality choice \(value)")
            }
            perform(item, "AXPress")
            wait(0.55)
            try verifyRows(value)
        }
        do {
            try select("Custom")
            try checkMenu("openai-reasoning", expected: ["Low", "Medium", "High"])
            try checkMenu("openai-detail", expected: ["Low", "Medium", "High"])
            for value in presets where value != original { try select(value) }
            try select(original)
        } catch {
            cancelMenu()
            try? select(original)
            throw error
        }
        print("Verified all OpenAI quality choices and restored", original)
    }
    func checkEditor(_ compact: Bool, _ style: String) throws {
        guard let editor = (get(app,"AXWindows") as? [AXUIElement])?.first(where: {
            text($0,"AXIdentifier").hasPrefix("project-editor-") && title($0).hasSuffix("— Transcript")
        }) else { throw TestFailure("Open the test copy on Transcript") }
        var oldSize = dimensions(editor).size
        defer {
            _ = AXUIElementSetAttributeValue(editor,"AXSize" as CFString,AXValueCreate(.cgSize, &oldSize)!)
            perform(window,"AXRaise")
            _ = AXUIElementSetAttributeValue(window, "AXMain" as CFString, kCFBooleanTrue)
            wait(0.8)
        }
        var requested = CGSize(width: compact ? 940 : 1260, height: oldSize.height)
        _ = AXUIElementSetAttributeValue(editor,"AXSize" as CFString,AXValueCreate(.cgSize, &requested)!)
        wait(0.6)
        let width = dimensions(editor).width
        guard compact ? width < 1150 : width >= 1150 else { throw TestFailure("Unexpected editor width \(width)") }
        let check = Process()
        check.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        check.arguments = ["--tabs"]
        try check.run()
        check.waitUntilExit()
        guard check.terminationStatus == 0 else { throw TestFailure("Editor \(style) width \(width)") }
        print("Verified five editor tabs", style, Int(width))
    }
    if args.contains("--all-models") {
        try section("AI")
        let tasks = ["transcript", "local_video", "summary", "audio_descriptions", "screen_text", "text_rewrite",
                     "tts_audio", "youtube_transcript", "youtube_imported_transcript", "youtube_imported_audio",
                     "youtube_summary", "youtube_audio_descriptions", "youtube_screen_text", "youtube_text_rewrite", "youtube_tts_audio"]
        for id in tasks { _ = try geminiChoices(id) }
        return
    }
    if args.contains("--launch-catalog") {
        // Opt-in with two real saved keys. Do not press a reload button or read a password.
        try section("AI")
        for provider in ["gemini", "openai"] {
            let status = name(try field(provider + "-key-status"))
            guard status.localizedCaseInsensitiveContains("key verified"),
                  status.localizedCaseInsensitiveContains("models") else {
                throw TestFailure("Launch catalog not verified for " + provider)
            }
            print("Verified launch catalog", provider)
        }
        let video = try geminiChoices("summary")
        let descriptions = try geminiChoices("audio_descriptions")
        guard video == descriptions else { throw TestFailure("Launch catalog mismatch") }
        return
    }
    if args.contains("--reload-openai") {
        try section("AI")
        let action = try field("openai-key-check")
        guard get(action, "AXEnabled") as? Bool == true else { throw TestFailure("OpenAI reload unavailable") }
        try scroll(action, "Reload OpenAI", focus: true)
        perform(action, "AXPress")
        let end = Date().addingTimeInterval(45)
        var checking = false
        repeat {
            wait(0.2)
            let status = name(try field("openai-key-status"))
            if status.localizedCaseInsensitiveContains("checking") || get(action, "AXEnabled") as? Bool == false {
                checking = true
            } else if checking && status.localizedCaseInsensitiveContains("key verified") {
                print("Verified live OpenAI model reload", status)
                return
            }
        } while Date() < end
        throw TestFailure("No verified OpenAI reload observed")
    }
    let initialSize = dimensions(window).size
    let initialAppearance = text(try appearance(), "AXValue")
    guard ["System", "Light", "Dark"].contains(initialAppearance) else {
        throw TestFailure("Current appearance unavailable")
    }
    do {
        for style in ["Light", "Dark"] {
            try setAppearance(style)
            if args.contains("--with-editor") {
                try checkEditor(false, style)
                try checkEditor(true, style)
            }
            for size in [CGSize(width: 980, height: 740), CGSize(width: 800, height: 570)] {
                resize(size)
                let width = dimensions(window).width
                guard abs(width - size.width) < 4 else { throw TestFailure("Expected Settings width \(size.width), got \(width)") }
                try section("AI")
                let key = try field("openai-api-key")
                try scroll(key, "OpenAI key", focus: true)
                guard text(key, "AXSubrole") == "AXSecureTextField",
                      get(key, "AXFocused") as? Bool == true else { throw TestFailure("Secure field could not be focused") }
                func checkKeyActions(_ provider: String, _ key: AXUIElement, _ state: AXUIElement) throws {
                    let prefix = provider.lowercased() + "-key-"
                    let copy = try field(prefix + "copy-icon")
                    let keyFrame = dimensions(key), icon = dimensions(state)
                    let copyFrame = dimensions(copy)
                    let empty = name(state).lowercased().contains("no api key entered") ||
                        name(state).lowercased().contains("no openai api key entered")
                    if empty {
                        guard name(copy) == "Copy \(provider) API key",
                              get(copy, "AXEnabled") as? Bool == false, copyFrame.width >= 8,
                              icon.maxX <= copyFrame.minX, dimensions(window).contains(copyFrame) else {
                            throw TestFailure("Empty \(provider) must show a disabled Copy button")
                        }
                        return
                    }
                    let remove = try field(prefix + "delete-icon"), delete = dimensions(remove)
                    guard name(copy) == "Copy \(provider) API key", name(remove) == "Delete \(provider) API key",
                          get(copy, "AXEnabled") as? Bool == true, icon.width >= 8, copyFrame.width >= 8,
                          keyFrame.maxX <= icon.minX, icon.maxX <= copyFrame.minX, copyFrame.maxX <= delete.minX,
                          abs(icon.midY - keyFrame.midY) < 6, abs(copyFrame.midY - icon.midY) < 6,
                          abs(delete.midY - icon.midY) < 6, delete.maxX <= dimensions(window).maxX else {
                        throw TestFailure("Status, Copy and Delete must be named and ordered beside the \(provider) key")
                    }
                }
                let state = try field("openai-key-status")
                try checkKeyActions("OpenAI", key, state)
                let check = try field("openai-key-check"), site = try field("openai-keys-site")
                try scroll(check, "Check key")
                try scroll(site, "API keys page")
                guard !dimensions(check).intersects(dimensions(site)),
                      width < 950 || abs(dimensions(check).midY - dimensions(site).midY) < 3 else {
                    throw TestFailure("Overlapping or misaligned actions")
                }
                // The installed test profile uses either a disconnected key or
                // a verified project with access to the supported catalogue.
                // The key check can finish while reading other controls. Take a settled snapshot.
                var geminiStatus = try field("gemini-key-status")
                let deadline = Date().addingTimeInterval(30)
                while name(geminiStatus).localizedCaseInsensitiveContains("checking") && Date() < deadline {
                    wait(0.4)
                    geminiStatus = try field("gemini-key-status")
                }
                guard !name(geminiStatus).localizedCaseInsensitiveContains("checking") else {
                    throw TestFailure("Gemini key check did not finish")
                }
                let gemini = name(geminiStatus).localizedCaseInsensitiveContains("key verified")
                do {
                    let geminiKey = try field("gemini-api-key")
                    try scroll(geminiKey, "Gemini key", focus: true)
                    guard text(geminiKey, "AXSubrole") == "AXSecureTextField" else {
                        throw TestFailure("Gemini key must remain masked")
                    }
                    try checkKeyActions("Gemini", geminiKey, geminiStatus)
                }
                let openAI = name(state).localizedCaseInsensitiveContains("key verified")
                guard try get(field("openai-quality"), "AXEnabled") as? Bool == openAI else {
                    throw TestFailure("OpenAI model profile availability disagrees with verification")
                }
                if width > 950 {
                    print("Verified provider status", "Gemini", gemini, "OpenAI", openAI)
                    if gemini && CommandLine.arguments.contains("--catalog") {
                        let videos = try geminiChoices("summary")
                        let descriptions = try geminiChoices("audio_descriptions")
                        let narration = try geminiChoices("tts_audio")
                        guard videos == descriptions, Set(videos).isDisjoint(with: narration) else {
                            throw TestFailure("Inconsistent Gemini choices across tasks")
                        }
                    }
                    let provider = try field("local-ai-provider")
                    let firstOverride = try field("local-provider-transcript")
                    let localLanguage = try field("gemini-output-language")
                    let youtubeLanguage = try field("youtube-output-language")
                    guard dimensions(provider).midY < dimensions(firstOverride).midY,
                          dimensions(firstOverride).midY < dimensions(localLanguage).midY,
                          dimensions(localLanguage).midY < dimensions(youtubeLanguage).midY else {
                        throw TestFailure("The default provider and task overrides must appear before the local and YouTube language choices")
                    }
                    var allowed = ["Gemini": gemini, "OpenAI": openAI]
                    try checkMenu("local-ai-provider", expected: ["Gemini", "OpenAI"], enabled: allowed)
                    let selected = text(try field("local-ai-provider"), "AXValue")
                    guard let inherited = allowed[selected] else { throw TestFailure("Missing default provider") }
                    let defaultTitle = "Use default (\(selected))"
                    allowed[defaultTitle] = inherited
                    for task in ["transcript", "summary", "audio_descriptions", "screen_text", "text_rewrite"] {
                        try checkMenu("local-provider-" + task, expected: [defaultTitle, "Gemini", "OpenAI"],
                                      enabled: allowed)
                    }
                }
                try scroll(try field("local-provider-text_rewrite"), "Text operations", focus: true)
                try verifyQuality()
                if tree(window).contains(where:{text($0, "AXIdentifier") == "openai-detail"}) {
                    try scroll(try field("openai-detail"), "Output detail", focus: openAI)
                }
                try section("Narration")
                let source = try field("narration-source")
                try scroll(source, "Narration source", focus: true)
                if width < 950 { try checkMenu("narration-source", expected: ["Local video", "YouTube video"]) }
                try checkMenu("narration-engine", expected: ["Apple Voices", "Piper Voices", "Gemini Voices",
                    "OpenAI Voices", "Sarvam Voices", "ElevenLabs Voices"], enabled: [
                        "Apple Voices": true, "Piper Voices": true, "Gemini Voices": gemini, "OpenAI Voices": openAI
                    ])
                print("Verified secure field, status, controls and scrolling", style, Int(width), Int(dimensions(window).height))
            }
        }
    } catch {
        cancelMenu()
        resize(initialSize)
        try setAppearance(initialAppearance)
        try section("AI")
        throw error
    }
    resize(initialSize)
    try setAppearance(initialAppearance)
    try section("AI")
    print("PASS: restored original appearance and size")
}
if args.contains("--matrix") || args.contains("--openai-tuning") || args.contains("--language-settings") || args.contains("--empty-projects") || args.contains("--open-listed-project") || args.contains("--project-picker-sources") {
    do { try verifyProviderMatrix() } catch { fail(String(describing: error)) }
    exit(0)
}
let section = args.contains("--narration") ? "Narration" : "AI"
if !args.contains("--inspect") {
    guard let row = find({ tree(window).first { e in
        text(e,"AXRole") == "AXRow" && tree(e).contains { title($0) == section }
    }}) else { fail("Settings sidebar item unavailable") }
    _ = AXUIElementSetAttributeValue(row,"AXSelected" as CFString,kCFBooleanTrue)
    perform(window, "AXRaise")
}
let expected = section == "AI" ? "openai-api-key" : "narration-source"
guard let field = find({ tree(window).first { text($0,"AXIdentifier") == expected } }) else { fail("Missing " + expected) }
if args.contains("--focus") {
    perform(field,"AXScrollToVisible")
    _ = AXUIElementSetAttributeValue(field,"AXFocused" as CFString,kCFBooleanTrue)
}
Thread.sleep(forTimeInterval: 0.3)
var seen = Set<String>()
for e in tree(window) {
    let id = text(e,"AXIdentifier")
    if !["openai-","local-provider-","local-ai-provider","narration-source"].contains(where:{id.hasPrefix($0)}) { continue }
    let role = text(e,"AXRole")
    let name = title(e)
    if role == "AXTextField" && text(e,"AXSubrole") != "AXSecureTextField" { fail("API field is not secure") }
    var size = CGSize.zero, pos = CGPoint.zero
    if let bounds = get(e,"AXSize") { _ = AXValueGetValue(bounds as! AXValue, .cgSize, &size) }
    if let origin = get(e,"AXPosition") { _ = AXValueGetValue(origin as! AXValue, .cgPoint, &pos) }
    print(id,role,role == "AXTextField" ? text(e,"AXSubrole") : name,
          "enabled",get(e,"AXEnabled") as? Bool ?? false,"focus",get(e,"AXFocused") as? Bool ?? false,
          Int(pos.x),Int(pos.y),Int(size.width),Int(size.height))
    seen.insert(id)
}
if section == "AI" && !seen.isSuperset(of:["openai-api-key","openai-key-check","local-ai-provider"]) {
    fail("Provider controls unavailable")
}
