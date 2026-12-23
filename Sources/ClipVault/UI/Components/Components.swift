import SwiftUI
import AppKit
import ClipVaultCore

/// A keyboard key, as shown in hints and the shortcut overlay.
struct KeyCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium, design: .rounded))
            .foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 17)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.subtleFill))
            .accessibilityHidden(true)
    }
}

struct Chip: View {
    let text: String
    var symbol: String?
    var tint: Color = Theme.secondaryText

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .medium)) }
            Text(text).font(.system(size: 11)).lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(Theme.subtleFill))
    }
}

/// A borderless icon button with a hover highlight and a VoiceOver label.
struct IconButton: View {
    let symbol: String
    let label: String
    var isActive = false
    var tint: Color?
    let action: () -> Void
    @LocalState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint ?? (isActive ? Color.accentColor : Theme.secondaryText))
                .frame(width: 28, height: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Theme.subtleFill : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The app mark used in the popup header.
struct LogoMark: View {
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(Color.accentColor)
            Image(nsImage: MenuBarIcon.image(paused: false))
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .foregroundStyle(.white)
                .padding(size * 0.14)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct AppIconView: View {
    let bundleIdentifier: String?
    var size: CGFloat = 14

    var body: some View {
        if let icon = ThumbnailCache.shared.appIcon(bundleIdentifier: bundleIdentifier) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: size, height: size)
        }
    }
}

/// The leading glyph of a list row: a thumbnail, colour swatch, file icon or type symbol.
struct ItemGlyph: View {
    let item: ClipItem
    let blobs: BlobStore
    var size: CGFloat = 26
    @LocalState private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: item.contentType == .file ? .fit : .fill)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            } else if item.contentType == .color, let color = ColorValue(parsing: item.text) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.separator, lineWidth: 0.5))
                    .frame(width: size, height: size)
            } else {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.subtleFill).frame(width: size, height: size)
                Image(systemName: item.isSensitive ? "lock.fill" : item.contentType.symbolName)
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .frame(width: size, height: size)
        .task(id: item.storagePath ?? item.contentHash) { await load() }
        .accessibilityHidden(true)
    }

    private func load() async {
        let pixels = Int(size * 3)
        switch item.contentType {
        case .image:
            guard let hash = item.storagePath else { return }
            image = await ThumbnailCache.shared.image(hash: hash, maxPixel: pixels, blobs: blobs)
        case .pdf:
            guard let hash = item.storagePath else { return }
            image = await ThumbnailCache.shared.pdfThumbnail(hash: hash, maxPixel: pixels, blobs: blobs)
        case .file:
            guard let path = item.metadata.filePaths?.first else { return }
            image = await ThumbnailCache.shared.filePreview(path: path, size: size)
        default:
            image = nil
        }
    }
}

/// Read-only, selectable text with attributes (used for code and rich text previews).
struct AttributedTextView: NSViewRepresentable {
    let text: NSAttributedString
    /// Changes whenever the content does, so updates can be skipped otherwise.
    let identity: String
    var background: NSColor?

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.isRichText = true
            view.textContainerInset = NSSize(width: 10, height: 10)
            view.textContainer?.lineFragmentPadding = 2
            view.setAccessibilityLabel("Preview")
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        view.drawsBackground = background != nil
        if let background { view.backgroundColor = background }
        guard context.coordinator.identity != identity else { return }
        context.coordinator.identity = identity
        view.textStorage?.setAttributedString(text)
        view.scroll(.zero)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var identity = "" }
}

enum PreviewText {
    static let maxCharacters = 60_000

    static func plain(_ text: String) -> NSAttributedString {
        NSAttributedString(string: clipped(text), attributes: [
            .font: NSFont.systemFont(ofSize: 12.5),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph(),
        ])
    }

    static func code(_ text: String, language: String?) -> NSAttributedString {
        let clippedText = clipped(text)
        let out = NSMutableAttributedString(string: clippedText, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph(),
        ])
        let length = (clippedText as NSString).length
        for token in SyntaxHighlighter.tokens(for: clippedText, language: language) where NSMaxRange(token.range) <= length {
            out.addAttribute(.foregroundColor, value: Theme.syntaxColor(token.kind), range: token.range)
        }
        return out
    }

    private static func clipped(_ text: String) -> String {
        text.count > maxCharacters ? String(text.prefix(maxCharacters)) + "\n…" : text
    }

    private static func paragraph() -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        return style
    }
}

struct ToastView: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.system(size: 12, weight: .medium))
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.separator, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
            .accessibilityAddTraits(.updatesFrequently)
    }
}

/// Click to record a shortcut. Esc cancels; Delete clears (when clearing is allowed).
struct ShortcutRecorder: View {
    let combo: KeyCombo?
    var allowsClearing = false
    /// Returns a conflict to reject the combination, or `nil` to accept it.
    let validate: (KeyCombo) -> ShortcutConflict?
    let onChange: (KeyCombo?) -> Void

    @LocalState private var recording = false
    @LocalState private var problem: String?
    @LocalState private var monitor: Any?

    var body: some View {
        HStack(spacing: 8) {
            if let problem {
                Text(problem).font(.system(size: 11)).foregroundStyle(.red).lineLimit(2).frame(maxWidth: 220, alignment: .trailing)
            }
            Button(action: { recording ? stop() : start() }) {
                Text(recording ? "Type shortcut…" : (combo?.displayString ?? "None"))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .frame(minWidth: 92)
                    .padding(.vertical, 3)
                    .padding(.horizontal, 8)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(recording ? Color.accentColor.opacity(0.18) : Theme.subtleFill))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(recording ? Color.accentColor : Theme.separator, lineWidth: recording ? 1.5 : 0.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Shortcut: \(combo?.accessibilityDescription ?? "none"). Activate to record a new one.")
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        problem = nil
        recording = true
        // Release global hot keys so the combination being typed reaches this window.
        HotKeyCenter.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let candidate = KeyCombo(event: event)
            if candidate.keyCode == KeyCombo.Key.escape, candidate.modifiers.isEmpty {
                stop()
            } else if allowsClearing, candidate.keyCode == KeyCombo.Key.delete, candidate.modifiers.isEmpty {
                onChange(nil)
                stop()
            } else if let conflict = validate(candidate) {
                problem = conflict.message
                NSSound.beep()
            } else {
                onChange(candidate)
                stop()
            }
            return nil
        }
    }

    private func stop() {
        guard recording else { return }
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        HotKeyCenter.shared.resume()
    }
}
