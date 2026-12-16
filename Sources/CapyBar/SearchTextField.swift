import AppKit
import SwiftUI

/// During composition the input method gets every key first. Unused commands
/// return to the panel through `onCommand`.
@MainActor
final class SearchTextField: NSTextField, NSTextFieldDelegate {
    var onEdit: (_ text: String, _ isComposing: Bool) -> Void = { _, _ in }
    var onCommand: (Selector) -> Bool = { _ in false }

    /// Shared with the inline completion so both spans line up.
    static let textFont = NSFont.preferredFont(forTextStyle: .body)

    // Ignore late commits after the panel closes.
    private var isListening = false

    init() {
        super.init(frame: .zero)
        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        font = Self.textFont
        placeholderString = "Search"
        setAccessibilityLabel("Search")
        lineBreakMode = .byClipping
        usesSingleLineMode = true
        cell?.isScrollable = true
        cell?.wraps = false
        delegate = self
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    private var editor: NSTextView? { currentEditor() as? NSTextView }

    var isComposing: Bool { editor?.hasMarkedText() ?? false }

    /// AppKit selects all on focus. Restore the caret only when focus actually changes.
    func takeFocus() {
        isListening = true
        guard let window, editor == nil || window.firstResponder !== editor else { return }
        window.makeFirstResponder(self)
        editor?.selectedRange = NSRange(location: (stringValue as NSString).length, length: 0)
    }

    /// Sync panel edits without interrupting composition.
    func show(_ query: String) {
        guard !isComposing, stringValue != query else { return }
        // An input method may hold on to what it last typed (Korean rewrites its last
        // syllable): it starts afresh on the new text.
        editor?.inputContext?.discardMarkedText()
        stringValue = query
        editor?.selectedRange = NSRange(location: (query as NSString).length, length: 0)
    }

    func discardComposition() {
        guard let editor, editor.hasMarkedText() else { return }
        editor.inputContext?.discardMarkedText()
        // Empty marked text takes what was composed out of the field.
        editor.setMarkedText(
            "", selectedRange: NSRange(location: 0, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func stopEditing() {
        isListening = false
        discardComposition()
        window?.makeFirstResponder(nil)
        stringValue = ""
    }

    /// Some input methods commit without sending a text change notification.
    func report() {
        guard isListening, let editor else { return }
        var text = editor.string as NSString
        let marked = editor.markedRange()
        let isComposing = editor.hasMarkedText() && marked.location != NSNotFound
        if isComposing, NSMaxRange(marked) <= text.length {
            text = text.replacingCharacters(in: marked, with: "") as NSString
        }
        onEdit(text as String, isComposing)
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ notification: Notification) {
        report()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        onCommand(commandSelector)
    }
}

struct SearchTextFieldHost: NSViewRepresentable {
    let field: SearchTextField
    let query: String

    func makeNSView(context: Context) -> SearchTextField { field }

    func updateNSView(_ nsView: SearchTextField, context: Context) {
        nsView.show(query)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SearchTextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 100, height: nsView.intrinsicContentSize.height)
    }
}
