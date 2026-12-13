import SwiftUI
import Accessibility

struct InspectorSection<Content: View>: View {
    private let title: String
    private let content: Content
    @AppStorage private var expanded: Bool

    @Binding private var focusRequest: Bool
    @FocusState private var keyboardFocus: Bool
    @AccessibilityFocusState private var accessibilityFocus: Bool

    init(_ title: String, id: String? = nil, focusRequest: Binding<Bool> = .constant(false),
         @ViewBuilder content: () -> Content) {
        _focusRequest = focusRequest
        self.title = title
        self.content = content()
        _expanded = AppStorage(wrappedValue: true, "inspectorSection.\(id ?? title).expanded")
    }

    private var disclosureState: String { expanded ? "Expanded" : "Collapsed" }

    private var disclosureBinding: Binding<Bool> {
        Binding(get: { expanded }, set: { visible in
            guard expanded != visible else { return }
            expanded = visible
            // A native disclosure value alone is not reliably spoken by VoiceOver.
            // Announce only an activation, never the initial or restored preference.
            AccessibilityNotification.Announcement("\(title), \(visible ? "Expanded" : "Collapsed")").post()
        })
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    // Keep the native disclosure role separate from the heading role.
                    DisclosureGroup(isExpanded: disclosureBinding) { EmptyView() } label: { EmptyView() }
                        .fixedSize()
                        .focused($keyboardFocus)
                        .accessibilityFocused($accessibilityFocus)
                        .task(id: focusRequest) {
                            guard focusRequest else { return }
                            expanded = true
                            await Task.yield()
                            guard !Task.isCancelled else { return }
                            keyboardFocus = true
                            accessibilityFocus = true
                            focusRequest = false
                        }
                        .accessibilityLabel("\(title), \(disclosureState)")
                        .accessibilityValue(disclosureState)
                        .accessibilityHint(expanded ? "Collapse \(title)" : "Expand \(title)")
                        .accessibilityIdentifier("inspector-section-\(title)")
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityHeading(.h2)
                    Spacer(minLength: 0)
                }
                if expanded {
                    content.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityGroup(title)
    }
}

extension View {
    /// Keep every child control reachable while exposing the visual section as a named group.
    func accessibilityGroup(_ name: String) -> some View {
        accessibilityElement(children: .contain).accessibilityLabel(name)
    }
}
