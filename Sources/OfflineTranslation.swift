import AppKit
import Foundation
import SwiftUI
import Translation

/// On-device sentence translation backed by Apple's Translation framework.
///
/// The app ships no model of its own: the English <-> Simplified Chinese
/// language pack is a system asset (about 465 MB, shared with every other app)
/// and once installed translation runs entirely offline in roughly 0.1-0.5 s.
final class OfflineTranslator {
    static let shared = OfflineTranslator()

    enum Availability: Equatable {
        /// Language pack downloaded - translation runs fully offline.
        case installed
        /// The system supports the pair but the pack still needs downloading.
        case needsDownload
        /// Unsupported macOS version or language pair.
        case unsupported
    }

    private let lock = NSLock()
    private var sessions: [String: TranslationSession] = [:]

    private init() {}

    private var english: Locale.Language { Locale.Language(identifier: "en") }
    private var chinese: Locale.Language { Locale.Language(identifier: "zh-Hans") }

    /// Checks whether en<->zh can run on-device right now.
    func availability() async -> Availability {
        let availability = LanguageAvailability()
        let forward = await availability.status(from: english, to: chinese)
        let backward = await availability.status(from: chinese, to: english)
        if forward == .installed && backward == .installed { return .installed }
        if forward == .unsupported || backward == .unsupported { return .unsupported }
        return .needsDownload
    }

    /// Translates completely on-device. `completion` may arrive on any queue.
    func translate(
        _ text: String,
        toChinese: Bool,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            completion(.failure(ServiceError.unavailable))
            return
        }
        Task.detached(priority: .userInitiated) { [self] in
            guard await availability() == .installed else {
                completion(.failure(ServiceError.unavailable))
                return
            }
            do {
                let session = session(toChinese: toChinese)
                let response = try await session.translate(trimmed)
                let translated = response.targetText
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !translated.isEmpty else {
                    completion(.failure(ServiceError.unavailable))
                    return
                }
                completion(.success(translated))
            } catch {
                completion(.failure(error))
            }
        }
    }

    private func session(toChinese: Bool) -> TranslationSession {
        let key = toChinese ? "en>zh" : "zh>en"
        lock.lock()
        defer { lock.unlock() }
        if let existing = sessions[key] { return existing }
        let session = toChinese
            ? TranslationSession(installedSource: english, target: chinese)
            : TranslationSession(installedSource: chinese, target: english)
        sessions[key] = session
        return session
    }
}

/// Drives the system language-pack download. `prepareTranslation()` is only
/// reachable from a SwiftUI `.translationTask`, so a tiny hidden window
/// carries one while the pack is downloading.
final class OfflineLanguagePack {
    static let shared = OfflineLanguagePack()

    private(set) var isPreparing = false
    private var window: NSWindow?
    private var completion: ((Result<Void, Error>) -> Void)?

    private init() {}

    func prepare(completion: @escaping (Result<Void, Error>) -> Void) {
        guard !isPreparing else {
            completion(.failure(ServiceError.unavailable))
            return
        }
        isPreparing = true
        self.completion = completion

        let config = TranslationSession.Configuration(
            source: Locale.Language(identifier: "en"),
            target: Locale.Language(identifier: "zh-Hans")
        )
        let host = OfflinePrepareHost(config: config) { [self] session in
            Task {
                do {
                    try await session.prepareTranslation()
                    await MainActor.run { self.finish(.success(())) }
                } catch {
                    await MainActor.run { self.finish(.failure(error)) }
                }
            }
        }
        let hosting = NSHostingView(rootView: host)
        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 24, height: 24),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.contentView = hosting
        panel.orderFrontRegardless()
        window = panel
    }

    private func finish(_ result: Result<Void, Error>) {
        isPreparing = false
        window?.orderOut(nil)
        window = nil
        let callback = completion
        completion = nil
        callback?(result)
    }
}

private struct OfflinePrepareHost: View {
    let config: TranslationSession.Configuration
    let onSession: @Sendable (TranslationSession) -> Void

    var body: some View {
        Color.clear
            .translationTask(config) { session in
                onSession(session)
            }
    }
}
