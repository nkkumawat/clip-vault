import Foundation

public enum SkipReason: Equatable, Sendable {
    case paused, internalWrite, concealed, excludedApplication, excludedPattern
    case sensitive, rule(String), nothing(String), failed(String)

    public var description: String {
        switch self {
        case .paused: return "Monitoring is paused"
        case .internalWrite: return "Written by ClipVault"
        case .concealed: return "Marked private by the source app"
        case .excludedApplication: return "Source app is excluded"
        case .excludedPattern: return "Matched an excluded pattern"
        case .sensitive: return "Sensitive content is not saved"
        case .rule(let name): return "Rule “\(name)”"
        case .nothing(let why): return "Nothing to save (\(why))"
        case .failed(let why): return "Could not save (\(why))"
        }
    }
}

public enum CaptureOutcome: Sendable {
    /// `derived` holds extra entries created by rule transformations.
    case stored(item: ClipItem, isNew: Bool, derived: [ClipItem])
    case skipped(SkipReason)

    public var item: ClipItem? {
        if case .stored(let item, _, _) = self { return item }
        return nil
    }
}

/// The capture pipeline: privacy checks → classification → sensitivity → rules → storage.
/// Independent of any UI; safe to call from a background queue.
public final class CaptureService: @unchecked Sendable {
    public let store: ItemStore
    public let settings: AppSettings
    /// Called with (title, body) when a rule asks for a notification.
    public var onNotification: ((String, String) -> Void)?

    public init(store: ItemStore, settings: AppSettings) {
        self.store = store
        self.settings = settings
    }

    public func process(_ snapshot: PasteboardSnapshot, source: SourceApplication? = nil, now: Date = Date()) -> CaptureOutcome {
        if settings.monitoringPaused { return .skipped(.paused) }
        if snapshot.has(PasteboardTypes.internalMarker) { return .skipped(.internalWrite) }
        if settings.ignoreConcealed, !PasteboardTypes.privacyMarkers.isDisjoint(with: snapshot.types) {
            return .skipped(.concealed)
        }
        if let bundle = source?.bundleIdentifier,
           settings.excludedBundleIdentifiers.contains(where: { $0.caseInsensitiveCompare(bundle) == .orderedSame }) {
            return .skipped(.excludedApplication)
        }

        let classifier = ContentClassifier(captureImages: settings.captureImages, captureFiles: settings.captureFiles,
                                           captureRichText: settings.captureRichText)
        var draft: ItemDraft
        switch classifier.classify(snapshot, source: source, now: now) {
        case .draft(let value): draft = value
        case .nothing(let why): return .skipped(.nothing(why))
        }

        if draft.contentType.isTextual {
            for pattern in settings.excludedPatterns where !pattern.isEmpty {
                if let regex = RuleEngine.regex(pattern) {
                    let window = draft.text.count > RuleEngine.regexWindow ? String(draft.text.prefix(RuleEngine.regexWindow)) : draft.text
                    if regex.firstMatch(in: window, range: NSRange(window.startIndex..., in: window)) != nil {
                        return .skipped(.excludedPattern)
                    }
                }
            }
        }

        // Sensitive data.
        if settings.sensitiveDetection, draft.contentType.isTextual {
            let kinds = SensitiveDataDetector.detect(in: draft.text, includePasswords: settings.detectPasswords)
            if !kinds.isEmpty {
                let confident = kinds.contains(where: \.isHighConfidence)
                switch settings.sensitiveAction {
                case .skip:
                    // A shape-based password guess alone is too weak a signal to drop a copy.
                    if confident { return .skipped(.sensitive) }
                case .expire:
                    if confident { draft.expiresAt = now.addingTimeInterval(Double(max(1, settings.sensitiveExpiryMinutes)) * 60) }
                case .flagOnly:
                    break
                }
                draft.isSensitive = true
                draft.metadata.sensitiveKinds = kinds.map(\.rawValue).sorted()
            }
        }

        // Automation rules.
        var outcome = RuleOutcome()
        if settings.rulesEnabled, let rules = try? store.rules(), !rules.isEmpty {
            let context = RuleContext(text: draft.text, contentType: draft.contentType,
                                      sourceApplication: source?.name, sourceBundleIdentifier: source?.bundleIdentifier,
                                      filePaths: draft.metadata.filePaths ?? [], isSensitive: draft.isSensitive)
            outcome = RuleEngine.evaluate(rules, context: context)
            for message in outcome.notifications { notify(title: message, draft: draft) }
            if outcome.skip { return .skipped(.rule(outcome.matchedRules.last ?? "rule")) }
            if outcome.favorite { draft.isFavorite = true }
            if outcome.pin { draft.isPinned = true }
            if draft.isFavorite || draft.isPinned { draft.expiresAt = nil }
        }

        do {
            let result = try store.insert(draft, duplicateHandling: settings.duplicateHandling)
            let item = result.item
            for tag in outcome.tags { try store.addTag(tag, to: [item.id]) }
            for name in outcome.collections {
                let collection = try store.createCollection(name)
                try store.add(items: [item.id], toCollection: collection.id)
            }
            if result.isNew {
                if outcome.favorite, !item.isFavorite { try store.setFavorite(true, ids: [item.id]) }
            }

            // Transformations never touch the original: each result is stored as its own entry.
            var derived: [ClipItem] = []
            if result.isNew, draft.contentType.isTextual {
                for transform in outcome.transforms {
                    guard let text = try? transform.apply(to: draft.text, language: draft.language), text != draft.text else { continue }
                    var meta = ItemMetadata()
                    meta.derivedFrom = item.id
                    meta.derivedBy = transform.rawValue
                    let copy = ItemDraft(contentType: draft.contentType == .code ? .code : .text, text: text,
                                         contentHash: Hashing.sha256Hex("text:" + text),
                                         sourceApplication: draft.sourceApplication,
                                         sourceBundleIdentifier: draft.sourceBundleIdentifier,
                                         createdAt: now.addingTimeInterval(0.001), language: draft.language, metadata: meta,
                                         isSensitive: draft.isSensitive, expiresAt: draft.expiresAt)
                    derived.append(try store.insert(copy, duplicateHandling: .keepPosition).item)
                }
            }

            if result.isNew, settings.automaticCleanup {
                try store.cleanup(maxItems: settings.historyLimit, retentionDays: settings.retentionDays, now: now)
            }
            Log.debug("captured \(draft.contentType.rawValue) (\(item.byteSize) bytes) new=\(result.isNew)")
            return .stored(item: (try? store.item(id: item.id)) ?? item, isNew: result.isNew, derived: derived)
        } catch {
            Log.error("capture failed: \(error)")
            return .skipped(.failed(error.localizedDescription))
        }
    }

    private func notify(title: String, draft: ItemDraft) {
        guard settings.notificationsEnabled else { return }
        // Notification bodies never include sensitive content.
        let body = draft.isSensitive ? "Sensitive \(draft.contentType.displayName.lowercased()) captured"
            : "\(draft.contentType.displayName) from \(draft.sourceApplication ?? "unknown app")"
        onNotification?(title, body)
    }
}
