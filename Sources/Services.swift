import Foundation
import AppKit
import AVFoundation

// MARK: - Text classification

enum SelectionKind {
    case word
    case sentence
}

enum TextClassifier {
    static let maxLength = 500

    /// Trim surrounding whitespace and punctuation so "armature," still counts as a word.
    static func normalized(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let trim = CharacterSet.punctuationCharacters
            .union(CharacterSet.symbols)
            .union(CharacterSet(charactersIn: "《》「」『』【】"))
        text = text.trimmingCharacters(in: trim)
        return text
    }

    static func kind(of raw: String) -> SelectionKind {
        let text = normalized(raw)
        guard !text.isEmpty else { return .sentence }

        // CJK / kana / hangul have no word separators: always sentence mode.
        if text.unicodeScalars.contains(where: isEastAsian) { return .sentence }
        if text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) {
            return .sentence
        }
        if text.contains(where: { ".,;:!?，。！？；：、（）()[]{}\"“”‘’…—-".contains($0) }) {
            return .sentence
        }
        if text.count > 40 { return .sentence }
        return .word
    }

    static func isChineseDominant(_ text: String) -> Bool {
        let total = max(1, text.count)
        let han = text.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
        return Double(han) / Double(total) > 0.18
    }

    private static func isEastAsian(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x3040...0x30FF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0x4E00...0x9FFF).contains(v)
            || (0xAC00...0xD7AF).contains(v)
    }

    static func tagLabel(_ tag: String) -> String {
        let names: [String: String] = [
            "zk": "中考", "gk": "高考", "cet4": "CET-4", "cet6": "CET-6",
            "ky": "考研", "toefl": "TOEFL", "ielts": "IELTS", "gre": "GRE"
        ]
        let parts = tag.split(separator: " ").compactMap { names[String($0)] }
        return parts.isEmpty ? tag : parts.joined(separator: " · ")
    }
}

// MARK: - Offline dictionary (ECDICT, bundled)

struct LocalDictEntry: Codable {
    let p: String
    let t: String
    let g: String
}

struct LocalDictFile: Codable {
    let entries: [String: LocalDictEntry]
    let forms: [String: String]
}

struct WordLookup {
    let word: String
    let baseWord: String?
    let phonetic: String?
    let definitions: [String]
    let tags: String?
}

final class LocalDictionary {
    static let shared = LocalDictionary()

    private var cached: LocalDictFile?
    private let lock = NSLock()

    func warmUp() { _ = database() }

    var entryCount: Int { database()?.entries.count ?? 0 }

    private func database() -> LocalDictFile? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cached { return cached }
        guard let url = Bundle.main.url(forResource: "local_dict", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(LocalDictFile.self, from: data) else {
            return nil
        }
        cached = file
        return file
    }

    func lookup(_ rawWord: String) -> WordLookup? {
        guard let db = database() else { return nil }
        let key = rawWord.lowercased()

        var entry: LocalDictEntry?
        var base: String?
        if let direct = db.entries[key] {
            entry = direct
        } else if let baseWord = db.forms[key], let redirected = db.entries[baseWord] {
            entry = redirected
            base = baseWord
        }
        guard let found = entry else { return nil }

        let definitions = found.t
            .components(separatedBy: "\\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        return WordLookup(
            word: rawWord,
            baseWord: base,
            phonetic: found.p.isEmpty ? nil : found.p,
            definitions: definitions,
            tags: found.g.isEmpty ? nil : found.g
        )
    }
}

// MARK: - Online services (optional enhancement + sentence translation)

/// One bilingual example. `marked` is the English sentence with Youdao's
/// <b>…</b> tags around the target word (including inflected forms).
struct ExampleSentence: Equatable {
    let english: String
    let chinese: String
    let marked: String
}

struct WordEnhancement {
    var ukPhonetic: String?
    var usPhonetic: String?
    var audioURL: URL?
    var provider: String
    var examples: [ExampleSentence] = []
    /// Chinese definitions, used automatically when the local dictionary
    /// has no entry for the word.
    var definitions: [String] = []
}

struct TranslationOutcome {
    let text: String
    let provider: String
}

enum ServiceError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        "翻译服务暂时不可用，请检查网络连接后重试。"
    }
}

// MARK: - Sentence translation: hedged provider race

/// Why a provider came back empty. Decides how long it gets benched.
private enum ProviderFailure {
    case rateLimited
    case unreachable
    /// Answered, but had nothing useful - not the provider's fault.
    case noResult
}

private struct TranslationProvider {
    let id: String
    let call: (String, Bool, @escaping (TranslationOutcome?, ProviderFailure?) -> Void) -> Void
}

private final class OutcomeBox {
    let outcome: TranslationOutcome?

    init(outcome: TranslationOutcome) {
        self.outcome = outcome
    }
}

/// Strips the light markup some providers embed so SwiftUI `Text` shows plain copy.
private enum TextCleanup {
    static func clean(_ raw: String) -> String {
        var text = raw
        if text.contains("<") {
            text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        }
        return decodeEntities(text)
    }

    static func decodeEntities(_ raw: String) -> String {
        guard raw.contains("&") else { return raw }
        let map = [
            "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
            "&apos;": "'", "&#39;": "'", "&nbsp;": " "
        ]
        var text = raw
        for (entity, value) in map {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        return text
    }
}

final class OnlineServices {
    static let shared = OnlineServices()

    /// No URLCache, short timeouts, and enough sockets that a hedged request
    /// never queues behind the one that is already stalled.
    private let session: URLSession

    /// Re-selecting the same sentence should be instant.
    private let cache = NSCache<NSString, OutcomeBox>()

    /// A provider that just failed is skipped for a while instead of being
    /// retried on every selection - retrying a dead endpoint is exactly what
    /// used to cost ten seconds per sentence.
    private let stateLock = NSLock()
    private var cooldownUntil: [String: Date] = [:]
    private var averageLatency: [String: Double] = [:]

    /// If the current provider has not answered by now, start the next one too.
    private let hedgeDelay: TimeInterval = 0.35
    /// Hard ceiling for one translation, however many providers fail.
    private let overallDeadline: TimeInterval = 6

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        config.httpMaximumConnectionsPerHost = 4
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
        cache.countLimit = 120
    }

    @discardableResult
    private func fetch(
        _ url: URL,
        method: String = "GET",
        body: Data? = nil,
        timeout: TimeInterval = 6,
        completion: @escaping (Data?, Int) -> Void
    ) -> URLSessionDataTask {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("GlanceTranslate/1.0", forHTTPHeaderField: "User-Agent")
        if let body = body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let task = session.dataTask(with: request) { data, response, error in
            guard error == nil, let http = response as? HTTPURLResponse else {
                completion(nil, 0)
                return
            }
            completion(data, http.statusCode)
        }
        task.resume()
        return task
    }

    // MARK: Providers

    /// Ordered fastest-first. The on-device translator answers in ~0.1-0.5 s
    /// without touching the network; Google's web endpoint is the fast online
    /// path; Youdao and MyMemory are backups; Transmart is a last resort.
    private var providers: [TranslationProvider] {
        var list: [TranslationProvider] = []

        // On-device first: once the system language pack is installed this
        // never touches the network, so a VPN or a rate limit cannot break it.
        if AppSettings.shared.offlineTranslate {
            list.append(TranslationProvider(id: "offline") { text, toChinese, done in
                OfflineTranslator.shared.translate(text, toChinese: toChinese) { result in
                    switch result {
                    case .success(let translated):
                        done(TranslationOutcome(text: translated, provider: "系统离线翻译"), nil)
                    case .failure:
                        // Language pack missing or on-device model unavailable:
                        // hand over to the network providers immediately.
                        done(nil, .noResult)
                    }
                }
            })
        }

        list.append(contentsOf: [
            TranslationProvider(id: "google") { [self] text, toChinese, done in
                var components = URLComponents(string: "https://clients5.google.com/translate_a/t")
                components?.queryItems = [
                    URLQueryItem(name: "client", value: "dict-chrome-ex"),
                    URLQueryItem(name: "sl", value: "auto"),
                    URLQueryItem(name: "tl", value: toChinese ? "zh-CN" : "en"),
                    URLQueryItem(name: "q", value: text)
                ]
                guard let url = components?.url else {
                    done(nil, .unreachable)
                    return
                }
                fetch(url, timeout: 5) { data, status in
                    if status == 429 {
                        done(nil, .rateLimited)
                        return
                    }
                    guard let data = data,
                          let json = (try? JSONSerialization.jsonObject(with: data)) as? [Any],
                          let translated = Self.parseGoogleChunks(json) else {
                        done(nil, .unreachable)
                        return
                    }
                    done(TranslationOutcome(text: TextCleanup.clean(translated), provider: "Google 翻译"), nil)
                }
            },
            TranslationProvider(id: "youdao") { [self] text, _, done in
                var components = URLComponents(string: "https://aidemo.youdao.com/trans")
                components?.queryItems = [
                    URLQueryItem(name: "q", value: text),
                    URLQueryItem(name: "from", value: "Auto"),
                    URLQueryItem(name: "to", value: "Auto")
                ]
                guard let url = components?.url else {
                    done(nil, .unreachable)
                    return
                }
                fetch(url, timeout: 5) { data, _ in
                    guard let data = data,
                          let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                        done(nil, .unreachable)
                        return
                    }
                    // aidemo answers {"code":401,"msg":"not login"} for proxy /
                    // foreign exit IPs: bench it instead of retrying every time.
                    if let authCode = json["code"] as? Int, authCode == 401 {
                        done(nil, .unreachable)
                        return
                    }
                    let code = (json["errorCode"] as? Int)
                        ?? (json["errorCode"] as? String).flatMap(Int.init)
                        ?? 0
                    if code == 411 {
                        done(nil, .rateLimited)
                        return
                    }
                    guard code == 0,
                          let list = json["translation"] as? [String],
                          let translated = list.first(where: { !$0.isEmpty }) else {
                        done(nil, .noResult)
                        return
                    }
                    done(TranslationOutcome(text: TextCleanup.clean(translated), provider: "有道翻译"), nil)
                }
            },
            TranslationProvider(id: "mymemory") { [self] text, toChinese, done in
                var components = URLComponents(string: "https://api.mymemory.translated.net/get")
                components?.queryItems = [
                    URLQueryItem(name: "q", value: text),
                    URLQueryItem(name: "langpair", value: toChinese ? "en|zh-CN" : "zh-CN|en")
                ]
                guard let url = components?.url else {
                    done(nil, .unreachable)
                    return
                }
                fetch(url, timeout: 6) { data, status in
                    if status == 429 {
                        done(nil, .rateLimited)
                        return
                    }
                    guard let data = data,
                          let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                          let payload = json["responseData"] as? [String: Any],
                          let translated = payload["translatedText"] as? String,
                          !translated.isEmpty else {
                        done(nil, .unreachable)
                        return
                    }
                    // Daily quota exhausted: HTTP 200 whose "translation" is a
                    // warning string - bench it, never show that to the user.
                    if translated.contains("MYMEMORY WARNING")
                        || translated.contains("USED ALL AVAILABLE FREE TRANSLATIONS") {
                        done(nil, .rateLimited)
                        return
                    }
                    // MyMemory echoes the input when it has no match at all.
                    guard translated.compare(text, options: .caseInsensitive) != .orderedSame else {
                        done(nil, .noResult)
                        return
                    }
                    done(TranslationOutcome(text: TextCleanup.clean(translated), provider: "MyMemory"), nil)
                }
            },
            TranslationProvider(id: "transmart") { [self] text, toChinese, done in
                let payload: [String: Any] = [
                    "header": [
                        "fn": "auto_translation", "session": "",
                        "client_key": "browser-glancetranslate", "user": ""
                    ],
                    "type": "plain",
                    "model_category": "normal",
                    "source": ["lang": "auto", "text_list": [text]],
                    "target": ["lang": toChinese ? "zh" : "en"]
                ]
                guard let url = URL(string: "https://transmart.qq.com/api/imt"),
                      let body = try? JSONSerialization.data(withJSONObject: payload) else {
                    done(nil, .unreachable)
                    return
                }
                fetch(url, method: "POST", body: body, timeout: 5) { data, status in
                    if status == 429 {
                        done(nil, .rateLimited)
                        return
                    }
                    guard let data = data,
                          let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                          let list = json["auto_translation"] as? [String],
                          let translated = list.first, !translated.isEmpty else {
                        done(nil, .unreachable)
                        return
                    }
                    done(TranslationOutcome(text: TextCleanup.clean(translated), provider: "腾讯 Transmart"), nil)
                }
            }
        ])
        return list
    }

    /// Google's client endpoint returns `[["译文","en"]]` for a single chunk,
    /// or one `[text, lang]` pair per chunk for longer input.
    private static func parseGoogleChunks(_ json: [Any]) -> String? {
        let parts: [String] = json.compactMap { item in
            if let pair = item as? [Any], let text = pair.first as? String { return text }
            if let text = item as? String { return text }
            return nil
        }
        let joined = parts.joined()
        return joined.isEmpty ? nil : joined
    }

    // MARK: Provider health

    private func providerOrder() -> [TranslationProvider] {
        let all = providers
        let now = Date()

        stateLock.lock()
        let cooldowns = cooldownUntil
        let latencies = averageLatency
        stateLock.unlock()

        let ready = all.enumerated()
            .filter { (cooldowns[$0.element.id] ?? .distantPast) <= now }
            .sorted { lhs, rhs in
                let left = latencies[lhs.element.id] ?? -1
                let right = latencies[rhs.element.id] ?? -1
                // Unknown providers keep their built-in rank, measured ones sort
                // by observed latency.
                if left == right { return lhs.offset < rhs.offset }
                if left < 0 { return false }
                if right < 0 { return true }
                return left < right
            }
            .map(\.element)

        // Everything is benched: try anyway rather than failing outright.
        guard ready.isEmpty else { return ready }

        return all
            .filter { (cooldowns[$0.id] ?? .distantPast) > now }
            .sorted { (cooldowns[$0.id] ?? now) < (cooldowns[$1.id] ?? now) }
    }

    private func recordSuccess(_ id: String, seconds: TimeInterval) {
        stateLock.lock()
        cooldownUntil[id] = nil
        if let previous = averageLatency[id] {
            averageLatency[id] = previous * 0.6 + seconds * 0.4
        } else {
            averageLatency[id] = seconds
        }
        stateLock.unlock()
    }

    private func bench(_ id: String, reason: ProviderFailure) {
        let seconds: TimeInterval
        switch reason {
        case .rateLimited: seconds = 25
        case .unreachable: seconds = 180
        case .noResult: return
        }
        stateLock.lock()
        cooldownUntil[id] = Date().addingTimeInterval(seconds)
        stateLock.unlock()
        Diagnostics.log("provider \(id) benched \(Int(seconds))s")
    }

    // MARK: Translation

    /// Races the providers instead of walking them one after another.
    ///
    /// The fastest provider starts immediately. If it has not answered within
    /// `hedgeDelay` the next one starts in parallel, and whichever returns a
    /// usable translation first wins - so a healthy network answers in ~150 ms
    /// and a broken endpoint costs a fraction of a second instead of a full
    /// ten-second timeout.
    func translate(
        _ text: String,
        toChinese: Bool,
        bypassCache: Bool = false,
        completion: @escaping (Result<TranslationOutcome, Error>) -> Void
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            completion(.failure(ServiceError.unavailable))
            return
        }

        let cacheKey = "\(toChinese ? "zh" : "en")\u{1}\(trimmed)" as NSString
        if !bypassCache, let hit = cache.object(forKey: cacheKey), let outcome = hit.outcome {
            Diagnostics.log("translate cache hit chars=\(trimmed.count)")
            completion(.success(outcome))
            return
        }

        let order = providerOrder()
        guard !order.isEmpty else {
            completion(.failure(ServiceError.unavailable))
            return
        }

        let started = Date()
        let lock = NSLock()
        var settled = false
        var nextIndex = 0
        var timers: [DispatchWorkItem] = []

        func settle(_ result: Result<TranslationOutcome, Error>, from provider: TranslationProvider?) {
            lock.lock()
            if settled {
                lock.unlock()
                return
            }
            settled = true
            let pending = timers
            timers = []
            lock.unlock()

            pending.forEach { $0.cancel() }

            if let provider = provider, case .success(let outcome) = result {
                let elapsed = Date().timeIntervalSince(started)
                cache.setObject(OutcomeBox(outcome: outcome), forKey: cacheKey)
                recordSuccess(provider.id, seconds: elapsed)
                Diagnostics.log(String(
                    format: "translate ok provider=%@ chars=%d %.0fms",
                    provider.id, trimmed.count, elapsed * 1000
                ))
            } else {
                Diagnostics.log(String(
                    format: "translate failed chars=%d %.0fms",
                    trimmed.count, Date().timeIntervalSince(started) * 1000
                ))
            }
            completion(result)
        }

        func launchNext() {
            lock.lock()
            guard !settled, nextIndex < order.count else {
                lock.unlock()
                return
            }
            let provider = order[nextIndex]
            nextIndex += 1
            let hasMore = nextIndex < order.count
            lock.unlock()

            var answered = false
            provider.call(trimmed, toChinese) { outcome, failure in
                lock.lock()
                let duplicate = answered
                answered = true
                lock.unlock()
                guard !duplicate else { return }

                if let outcome = outcome {
                    settle(.success(outcome), from: provider)
                    return
                }
                if let failure = failure {
                    self.bench(provider.id, reason: failure)
                }
                // A quick failure frees the slot immediately - no reason to sit
                // out the hedge delay before asking the next provider.
                lock.lock()
                let more = nextIndex < order.count && !settled
                lock.unlock()
                if more {
                    launchNext()
                }
            }

            if hasMore {
                let item = DispatchWorkItem { launchNext() }
                lock.lock()
                timers.append(item)
                lock.unlock()
                DispatchQueue.global(qos: .userInitiated)
                    .asyncAfter(deadline: .now() + hedgeDelay, execute: item)
            }
        }

        let deadline = DispatchWorkItem { settle(.failure(ServiceError.unavailable), from: nil) }
        lock.lock()
        timers.append(deadline)
        lock.unlock()
        DispatchQueue.global(qos: .userInitiated)
            .asyncAfter(deadline: .now() + overallDeadline, execute: deadline)

        launchNext()
    }

    /// Opens the TLS connection ahead of the first selection so the first result
    /// does not also pay for DNS + handshake.
    func warmUp() {
        for host in ["https://aidemo.youdao.com/", "https://api.mymemory.translated.net/"] {
            guard let url = URL(string: host) else { continue }
            fetch(url, method: "HEAD", timeout: 4) { _, _ in }
        }
    }

    // MARK: Word phonetics: Youdao -> dictionaryapi.dev

    func enhanceWord(_ word: String, completion: @escaping (WordEnhancement?) -> Void) {
        var components = URLComponents(string: "https://dict.youdao.com/jsonapi")
        components?.queryItems = [URLQueryItem(name: "q", value: word)]
        guard let url = components?.url else {
            completion(nil)
            return
        }
        fetch(url, timeout: 6) { [weak self] data, _ in
            if let parsed = Self.parseYoudao(data) {
                completion(parsed)
                return
            }
            guard let self = self else {
                completion(nil)
                return
            }
            self.viaDictionaryAPI(word, completion: completion)
        }
    }

    private static func parseYoudao(_ data: Data?) -> WordEnhancement? {
        guard let data = data,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        func wordBlock(_ root: [String: Any], key: String) -> [String: Any]? {
            guard let section = root[key] as? [String: Any],
                  let words = section["word"] as? [[String: Any]] else { return nil }
            return words.first
        }

        let block = wordBlock(json, key: "ec") ?? wordBlock(json, key: "simple")

        let uk = block?["ukphone"] as? String
        let us = block?["usphone"] as? String
        let speech = (block?["ukspeech"] as? String) ?? (block?["usspeech"] as? String)

        // Chinese definitions from the same response: ec.word[].trs[].tr[].l.i[]
        var definitions: [String] = []
        if let groups = block?["trs"] as? [[String: Any]] {
            for group in groups {
                guard let items = group["tr"] as? [[String: Any]] else { continue }
                for item in items {
                    guard let language = item["l"] as? [String: Any],
                          let lines = language["i"] as? [String] else { continue }
                    for line in lines {
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { definitions.append(trimmed) }
                    }
                }
            }
        }
        definitions = Array(definitions.prefix(4))

        // Bilingual example sentences: English (with <b> around the target
        // word) plus its Chinese translation, all from the same response.
        var examples: [ExampleSentence] = []
        if let part = json["blng_sents_part"] as? [String: Any],
           let pairs = part["sentence-pair"] as? [[String: Any]] {
            for pair in pairs.prefix(3) {
                let english = (pair["sentence"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let chinese = (pair["sentence-translation"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let marked = (pair["sentence-eng"] as? String) ?? english
                if !english.isEmpty && !chinese.isEmpty {
                    examples.append(ExampleSentence(english: english, chinese: chinese, marked: marked))
                }
            }
        }

        guard uk != nil || us != nil || speech != nil || !examples.isEmpty || !definitions.isEmpty else {
            return nil
        }
        Diagnostics.log("youdao examples=\(examples.count) definitions=\(definitions.count)")

        var audio: URL?
        if let speech = speech, !speech.isEmpty {
            audio = URL(string: "https://dict.youdao.com/dictvoice?audio=\(speech)")
        }
        return WordEnhancement(
            ukPhonetic: uk,
            usPhonetic: us,
            audioURL: audio,
            provider: "有道词典",
            examples: examples,
            definitions: definitions
        )
    }

    private func viaDictionaryAPI(_ word: String, completion: @escaping (WordEnhancement?) -> Void) {
        guard let encoded = word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://api.dictionaryapi.dev/api/v2/entries/en/\(encoded)") else {
            completion(nil)
            return
        }
        fetch(url, timeout: 5) { data, _ in
            guard let data = data,
                  let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
                  let first = list.first else {
                completion(nil)
                return
            }
            let phonetic = first["phonetic"] as? String
            var audio: URL?
            var fallbackPhonetic: String?
            if let phonetics = first["phonetics"] as? [[String: Any]] {
                fallbackPhonetic = phonetics
                    .compactMap { $0["text"] as? String }
                    .first { !$0.isEmpty }
                if let link = phonetics.compactMap({ $0["audio"] as? String }).first(where: { !$0.isEmpty }) {
                    audio = URL(string: link.hasPrefix("//") ? "https:" + link : link)
                }
            }
            let resolved = phonetic ?? fallbackPhonetic
            guard resolved != nil || audio != nil else {
                completion(nil)
                return
            }
            completion(WordEnhancement(
                ukPhonetic: resolved,
                usPhonetic: nil,
                audioURL: audio,
                provider: "Free Dictionary API"
            ))
        }
    }
}

// MARK: - Pronunciation: online audio with offline system TTS fallback

final class SpeechPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = SpeechPlayer()

    private var player: AVAudioPlayer?
    private let synthesizer = AVSpeechSynthesizer()

    func play(word: String, audioURL: URL?, chinese: Bool = false) {
        guard let audioURL = audioURL else {
            speak(word, chinese: chinese)
            return
        }
        URLSession.shared.dataTask(with: audioURL) { [weak self] data, _, error in
            guard let data = data, error == nil else {
                DispatchQueue.main.async { self?.speak(word, chinese: chinese) }
                return
            }
            DispatchQueue.main.async {
                do {
                    let audio = try AVAudioPlayer(data: data)
                    audio.delegate = self
                    self?.player = audio
                    audio.play()
                } catch {
                    self?.speak(word, chinese: chinese)
                }
            }
        }.resume()
    }

    func speak(_ text: String, chinese: Bool = false) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: chinese ? "zh-CN" : "en-US")
        // AVSpeechUtterance's default rate is ~0.5; slightly slower is clearer.
        utterance.rate = 0.45
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        synthesizer.speak(utterance)
    }
}
