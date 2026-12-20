import AppKit
import SwiftUI

@main struct AIKeyControlsHarness {
    @MainActor static func main() async {
        _ = NSApplication.shared
        for needed in [false, true] {
            for gemini in [false, true] {
                for openAI in [false, true] {
                    let notice = AIKeyNotice(
                        gemini: .status(needed: needed, present: gemini, verified: gemini),
                        openAI: .status(needed: !needed, present: openAI, verified: openAI))
                    precondition(notice.message.contains("Gemini") == !gemini)
                    precondition(notice.message.contains("OpenAI") == !openAI)
                    precondition(notice.message.isEmpty == (gemini && openAI))
                    precondition(!notice.invalid)
                }
            }
        }
        let mixed = AIKeyNotice(gemini: .status(needed: true, present: true, verified: false, invalid: true),
                                openAI: .status(needed: true, present: true, verified: false))
        precondition(mixed.invalid && mixed.message == "Gemini API key invalid. Verify your OpenAI API key.")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for blank in ["", " ", "\t\n", "\u{00a0}"] {
            precondition(!APIKeyClipboard.canCopy(blank))
            let count = board.changeCount
            precondition(!APIKeyClipboard.copy(blank, to: board) && board.changeCount == count)
        }
        for sample in ["gemini-example", "openai-example"] {
            precondition(APIKeyClipboard.canCopy(" \(sample) "))
            precondition(APIKeyClipboard.copy(" \(sample) \n", to: board))
            let id = board.changeCount
            precondition(!APIKeyClipboard.copy(" \t", to: board) && board.changeCount == id)
            precondition(board.string(forType: .string) == sample)
            for type in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"] {
                precondition(board.types?.contains(.init(type)) == true)
            }
        }

        // Render the production SwiftUI views against a throwaway defaults suite only.
        let suite = "VidiStudio.AIKeyTests." + UUID().uuidString
        let storage = UserDefaults(suiteName: suite)!
        defer { storage.removePersistentDomain(forName: suite) }
        let missing = AIKeyNotice(gemini: .missing, openAI: .missing)
        func banner(_ notice: AIKeyNotice, _ width: CGFloat, _ scheme: ColorScheme, _ store: UserDefaults) -> NSView {
            let view = NSHostingView(rootView: AIKeyBanner(notice: notice) {}
                .defaultAppStorage(store).environment(\.colorScheme, scheme).frame(width: width))
            view.setFrameSize(view.fittingSize)
            view.layoutSubtreeIfNeeded()
            return view
        }
        let gallery = banner(missing, 1000, .light, storage)
        let editor = banner(missing, 440, .dark, storage)
        precondition(gallery.fittingSize.height > 0 && editor.fittingSize.height > 0)
        precondition(banner(AIKeyNotice(), 440, .light, storage).fittingSize.height == 0)
        storage.set(true, forKey: "dismissedAIKeyWarning")
        for _ in 0..<30 {
            if gallery.fittingSize.height == 0 && editor.fittingSize.height == 0 { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        precondition(gallery.fittingSize.height == 0 && editor.fittingSize.height == 0)
        for notice in [missing, mixed, AIKeyNotice(openAI: .missing)] {
            precondition(banner(notice, 640, .dark, UserDefaults(suiteName: suite)!).fittingSize.height == 0)
        }
    }
}
