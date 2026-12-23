import SwiftUI
import AppKit
import ClipVaultCore

/// The right-hand pane: a full preview of the selected item, its details and actions.
struct PreviewPane: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var history: HistoryViewModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var state: PopupState

    var body: some View {
        if history.isMultiSelecting {
            multiSelection
        } else if let item = history.selectedItem {
            VStack(spacing: 0) {
                ItemPreview(item: item, revealed: state.revealed.contains(item.id))
                    .id(item.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                ItemDetails(item: item)
                Divider()
                actionBar(for: item)
            }
        } else {
            Text("No Selection")
                .font(.system(size: 12))
                .foregroundStyle(Theme.tertiaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var multiSelection: some View {
        let items = history.selectedItems
        return VStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up").font(.system(size: 30, weight: .light)).foregroundStyle(Theme.secondaryText)
            Text("\(items.count) Items Selected").font(.system(size: 14, weight: .medium))
            Text("↩ acts on all of them, joined by new lines. Open Actions for other ways to combine them.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            HStack(spacing: 8) {
                Button("Copy") { coordinator.copy(items) }
                Button("Paste") { coordinator.paste(items) }
                Button("Actions…") { state.openActions(ActionCatalog.actions(for: coordinator)) }
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func actionBar(for item: ClipItem) -> some View {
        HStack(spacing: 2) {
            IconButton(symbol: "doc.on.doc", label: "Copy") { coordinator.copy([item]) }
            IconButton(symbol: "arrow.down.doc", label: "Paste into the active app") { coordinator.paste([item]) }
            IconButton(symbol: item.isPinned ? "pin.fill" : "pin", label: item.isPinned ? "Unpin" : "Pin", isActive: item.isPinned) { history.togglePin() }
            IconButton(symbol: item.isFavorite ? "star.fill" : "star", label: item.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                       isActive: item.isFavorite) { history.toggleFavorite() }
            if item.isSensitive {
                let shown = state.revealed.contains(item.id)
                IconButton(symbol: shown ? "eye.slash" : "eye", label: shown ? "Hide sensitive content" : "Reveal sensitive content") {
                    if shown { state.revealed.remove(item.id) } else { state.revealed.insert(item.id) }
                }
            }
            Spacer()
            IconButton(symbol: "trash", label: "Delete") { history.deleteSelected() }
            IconButton(symbol: "ellipsis.circle", label: "More actions") {
                state.openActions(ActionCatalog.actions(for: coordinator))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 38)
    }
}

/// The content preview for one item, by type.
struct ItemPreview: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    let item: ClipItem
    let revealed: Bool
    @LocalState private var fullText: String?
    @LocalState private var formatted: NSAttributedString?
    @LocalState private var htmlSource: String?
    @LocalState private var showFormatted = false
    @LocalState private var image: NSImage?

    var body: some View {
        Group {
            if item.isSensitive && !revealed {
                concealed
            } else {
                switch item.contentType {
                case .image, .pdf: imagePreview
                case .file: filePreview
                case .color: colorPreview
                case .url: urlPreview
                case .other: otherPreview
                case .code: textPreview(code: true)
                case .text, .richText, .html: textPreview(code: false)
                }
            }
        }
        .task(id: item.id) { await load() }
    }

    private var text: String { fullText ?? item.text }

    private func load() async {
        if item.isTextTruncated { fullText = try? coordinator.store.fullText(id: item.id) }
        switch item.contentType {
        case .image:
            if let hash = item.storagePath {
                image = await ThumbnailCache.shared.image(hash: hash, maxPixel: 1400, blobs: coordinator.store.blobs)
            }
        case .pdf:
            if let hash = item.storagePath {
                image = await ThumbnailCache.shared.pdfThumbnail(hash: hash, maxPixel: 1200, blobs: coordinator.store.blobs)
            }
        case .file:
            if let path = item.metadata.filePaths?.first { image = await ThumbnailCache.shared.filePreview(path: path, size: 160) }
        case .richText, .html:
            let store = coordinator.store
            let id = item.id
            let reps = await Task.detached(priority: .utility) { (try? store.representations(itemID: id)) ?? [] }.value
            if let rtf = reps.first(where: { $0.type == PasteboardTypes.rtf })?.data, rtf.count < 2_000_000 {
                formatted = NSAttributedString(rtf: rtf, documentAttributes: nil)
            } else if let html = reps.first(where: { $0.type == PasteboardTypes.html })?.data, html.count < 500_000 {
                // HTML is shown as source, never rendered: rendering could fetch remote
                // resources, and clipboard content must not cause network requests.
                htmlSource = String(data: html, encoding: .utf8)
            }
        default: break
        }
    }

    private var concealed: some View {
        VStack(spacing: 8) {
            Image(systemName: "lock.fill").font(.system(size: 26, weight: .light)).foregroundStyle(Theme.secondaryText)
            Text("Sensitive Content Hidden").font(.system(size: 13, weight: .medium))
            Text((item.metadata.sensitiveKinds ?? []).compactMap { SensitiveKind(rawValue: $0)?.displayName }.joined(separator: ", "))
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.secondaryText)
            if let expires = item.expiresAt {
                Text("Deletes itself \(Formatters.short(expires, style: .relative))")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiaryText)
            }
            Text("Copy and paste still work. Use the eye button to reveal it.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func textPreview(code: Bool) -> some View {
        VStack(spacing: 0) {
            if formatted != nil || htmlSource != nil {
                Picker("", selection: $showFormatted) {
                    Text("Plain").tag(false)
                    Text(formatted != nil ? "Formatted" : "HTML Source").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 190)
                .padding(.top, 8)
                .accessibilityLabel("Preview style")
            }
            if showFormatted, let formatted {
                // Rich text carries its own colours, so it is shown on a paper-white card.
                AttributedTextView(text: formatted, identity: "rich-\(item.id)", background: .white)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(8)
            } else if showFormatted, let htmlSource {
                AttributedTextView(text: PreviewText.code(htmlSource, language: "html"), identity: "html-\(item.id)")
            } else if code {
                AttributedTextView(text: PreviewText.code(text, language: item.language), identity: "code-\(item.id)-\(text.count)")
            } else {
                AttributedTextView(text: PreviewText.plain(text), identity: "plain-\(item.id)-\(text.count)")
            }
        }
    }

    private var imagePreview: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                    .padding(12)
                    .accessibilityLabel(item.title)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var filePreview: some View {
        let paths = item.metadata.filePaths ?? []
        return ScrollView {
            VStack(spacing: 10) {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 150, maxHeight: 150)
                } else {
                    Image(systemName: "doc").font(.system(size: 44, weight: .ultraLight)).foregroundStyle(Theme.secondaryText)
                }
                ForEach(paths.prefix(40), id: \.self) { path in
                    let exists = FileManager.default.fileExists(atPath: path)
                    VStack(spacing: 2) {
                        Text((path as NSString).lastPathComponent).font(.system(size: 13, weight: .medium)).lineLimit(2)
                        Text((path as NSString).deletingLastPathComponent)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        if !exists {
                            Label("No longer at this location", systemImage: "exclamationmark.triangle")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.orange)
                        }
                    }
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                }
                if paths.count > 40 { Text("and \(paths.count - 40) more").font(.system(size: 11)).foregroundStyle(Theme.tertiaryText) }
            }
            .padding(14)
            .frame(maxWidth: .infinity)
        }
    }

    private var colorPreview: some View {
        let color = ColorValue(parsing: item.text) ?? ColorValue(red: 0, green: 0, blue: 0)
        return VStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.separator, lineWidth: 0.5))
                .frame(height: 120)
                .accessibilityLabel("Color swatch \(color.hex)")
            VStack(spacing: 6) {
                ForEach([("HEX", color.hex), ("RGB", color.rgbString), ("HSL", color.hslString)], id: \.0) { label, value in
                    Button {
                        coordinator.copyPlain(value, toast: "Copied \(value)")
                    } label: {
                        HStack {
                            Text(label).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.tertiaryText).frame(width: 34, alignment: .leading)
                            Text(value).font(Theme.mono(12))
                            Spacer()
                            Image(systemName: "doc.on.doc").font(.system(size: 10)).foregroundStyle(Theme.tertiaryText)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.subtleFill))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy \(label) value \(value)")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
    }

    private var urlPreview: some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let components = SmartDetector.wholeURL(trimmed).flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: components?.scheme == "https" ? "lock" : "link")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondaryText)
                    Text(components?.host ?? "Link").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                }
                Text(trimmed).font(Theme.mono(11.5)).foregroundStyle(Theme.secondaryText).textSelection(.enabled)
                if let path = components?.path, path.count > 1 {
                    detail("Path", path)
                }
                if let items = components?.queryItems, !items.isEmpty {
                    Text("QUERY").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.tertiaryText)
                    ForEach(Array(items.prefix(30).enumerated()), id: \.offset) { _, query in
                        detail(query.name, query.value ?? "")
                    }
                }
                if let fragment = components?.fragment { detail("Fragment", fragment) }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func detail(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 10.5)).foregroundStyle(Theme.tertiaryText)
            Text(value).font(Theme.mono(11.5)).textSelection(.enabled)
        }
    }

    private var otherPreview: some View {
        VStack(spacing: 8) {
            Image(systemName: "square.dashed").font(.system(size: 30, weight: .light)).foregroundStyle(Theme.secondaryText)
            Text("No Preview").font(.system(size: 13, weight: .medium))
            Text("This item is stored in its original pasteboard formats and can be copied or pasted as usual.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
            Text((item.metadata.pasteboardTypes ?? []).prefix(8).joined(separator: "\n"))
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.tertiaryText)
                .multilineTextAlignment(.center)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Facts about the item: source, dates, size, tags, collections, detected entities.
struct ItemDetails: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var history: HistoryViewModel
    @EnvironmentObject private var settings: AppSettings
    let item: ClipItem

    var body: some View {
        let tags = (try? coordinator.store.tagNames(for: item.id)) ?? []
        let collections = (try? coordinator.store.collectionNames(for: item.id)) ?? []
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                AppIconView(bundleIdentifier: item.sourceBundleIdentifier, size: 15)
                Text(item.sourceApplication ?? "Unknown app").font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                Spacer()
                Text(typeLabel).font(.system(size: 11)).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            HStack(spacing: 6) {
                Text(Formatters.full(item.lastUsedAt, style: settings.dateStyle))
                if item.copyCount > 1 { Text("· copied \(item.copyCount)×") }
                Spacer()
                Text(Formatters.size(item.byteSize))
            }
            .font(.system(size: 10.5))
            .foregroundStyle(Theme.tertiaryText)
            .lineLimit(1)

            if !tags.isEmpty || !collections.isEmpty || item.metadata.derivedBy != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(collections, id: \.self) { Chip(text: $0, symbol: "folder") }
                        ForEach(tags, id: \.self) { name in
                            Chip(text: name, symbol: "tag")
                                .onTapGesture { history.setFilter("tag", name) }
                                .help("Show items tagged “\(name)”")
                        }
                        if let by = item.metadata.derivedBy {
                            Chip(text: TextTransform(rawValue: by)?.displayName ?? "Derived", symbol: "wand.and.stars")
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var typeLabel: String {
        switch item.contentType {
        case .code: return LanguageDetector.displayName(for: item.language)
        case .image:
            return [item.metadata.imageFormat, item.metadata.width.flatMap { w in item.metadata.height.map { "\(w)×\($0)" } }]
                .compactMap { $0 }.joined(separator: " · ")
        case .pdf: return item.title
        default: return item.contentType.displayName
        }
    }
}
