import SwiftUI
import AppKit

// MARK: - Result view model

struct WordCardData {
    var word: String
    var baseWord: String? = nil
    var ukPhonetic: String? = nil
    var usPhonetic: String? = nil
    var localPhonetic: String? = nil
    var definitions: [String] = []
    var tags: String? = nil
    var audioURL: URL? = nil
    var providerNote = ""
    var enhanced = false
    var examples: [ExampleSentence] = []
    /// True while the automatic online fallback is still running.
    var isLookingUpOnline = false
}

struct SentenceCardData {
    let original: String
    let translation: String
    let provider: String
}

enum ResultState {
    case loading
    case word(WordCardData)
    case sentence(SentenceCardData)
    case failure(String)
}

final class ResultModel: ObservableObject {
    let sourceText: String
    let kind: SelectionKind
    let truncated: Bool

    @Published var state: ResultState = .loading
    @Published var copied = false

    init(text: String, kind: SelectionKind, truncated: Bool = false) {
        self.sourceText = text
        self.kind = kind
        self.truncated = truncated
    }

    func load(bypassCache: Bool = false) {
        switch kind {
        case .word:
            loadWord()
        case .sentence:
            loadSentence(bypassCache: bypassCache)
        }
    }

    func retry() {
        DispatchQueue.main.async {
            self.state = .loading
            // "重新翻译" must actually reach the network - a cached answer
            // would come back instantly and look like nothing happened.
            self.load(bypassCache: true)
        }
    }

    /// Local dictionary first. If it has no entry, the online dictionary
    /// fills the definitions AUTOMATICALLY using the already-running request
    /// for phonetics - no "retry" click, no extra network round trip.
    private func loadWord() {
        let key = TextClassifier.normalized(sourceText)
        var card = WordCardData(word: key)

        if let lookup = LocalDictionary.shared.lookup(key), !lookup.definitions.isEmpty {
            card.baseWord = lookup.baseWord
            card.localPhonetic = lookup.phonetic
            card.definitions = lookup.definitions
            card.tags = lookup.tags
            card.providerNote = "本地词库 · 离线可用"
            if let base = lookup.baseWord {
                card.providerNote += " · 词形还原自 \(base)"
            }
        } else {
            card.isLookingUpOnline = true
            card.providerNote = "正在查询在线词典…"
        }

        DispatchQueue.main.async { self.state = .word(card) }

        let hasLocalDefinitions = !card.definitions.isEmpty
        // A missing local entry ALWAYS triggers the online lookup, even if
        // the optional enhancements switch is off.
        guard hasLocalDefinitions ? AppSettings.shared.onlineEnhance : true else { return }

        OnlineServices.shared.enhanceWord(key) { [weak self] enhancement in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard case .word(var current) = self.state else { return }

                if current.isLookingUpOnline {
                    current.isLookingUpOnline = false
                    if let fresh = enhancement, !fresh.definitions.isEmpty {
                        current.definitions = fresh.definitions
                        current.providerNote = "在线词典 · " + fresh.provider
                    } else {
                        current.providerNote = "本地与在线词库均未收录该词"
                    }
                }

                if let enhancement = enhancement {
                    current.ukPhonetic = enhancement.ukPhonetic ?? current.ukPhonetic
                    current.usPhonetic = enhancement.usPhonetic ?? current.usPhonetic
                    current.audioURL = enhancement.audioURL ?? current.audioURL
                    current.examples = enhancement.examples
                    current.enhanced = true
                }
                self.state = .word(current)
            }
        }
    }

    private func loadSentence(bypassCache: Bool) {
        let toChinese = !TextClassifier.isChineseDominant(sourceText)
        OnlineServices.shared.translate(
            sourceText,
            toChinese: toChinese,
            bypassCache: bypassCache
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let outcome):
                    self.state = .sentence(SentenceCardData(
                        original: self.sourceText,
                        translation: outcome.text,
                        provider: outcome.provider
                    ))
                case .failure(let error):
                    self.state = .failure(error.localizedDescription)
                }
            }
        }
    }
}

// MARK: - Physically-inspired glass rim

/// Directional Fresnel highlight, lensing light band, inner bevel and three
/// chromatic-aberration rings layered over the system glass. Refraction is
/// strongest at the rim; BK7 crown glass bends blue more than red
/// (n_C 1.5143 / n_d 1.5168 / n_F 1.5224).
struct GlassRim: View {
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme

    private var highlight: CGFloat { scheme == .dark ? 0.85 : 0.95 }

    var body: some View {
        ZStack {
            // Lensing band: a real lens concentrates light just inside the
            // bezel. This wide directional glow gives the glass perceived
            // thickness without covering the transparent centre.
            RoundedRectangle(cornerRadius: radius)
                .inset(by: 2)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(highlight * 0.45),
                            Color.white.opacity(highlight * 0.05),
                            Color.white.opacity(highlight * 0.20),
                            Color.white.opacity(highlight * 0.52)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 4
                )
                .blur(radius: 2)

            // Depth: a soft inner bevel just inside the outer edge.
            RoundedRectangle(cornerRadius: radius)
                .strokeBorder(
                    Color.black.opacity(scheme == .dark ? 0.38 : 0.17),
                    lineWidth: 3.5
                )
                .blur(radius: 1.8)

            // Directional specular rim: key light top-left, weaker fill
            // bottom-right, nearly dark along the sides.
            RoundedRectangle(cornerRadius: radius)
                .strokeBorder(
                    AngularGradient(
                        gradient: Gradient(stops: [
                            .init(color: .white.opacity(highlight), location: 0.0),
                            .init(color: .white.opacity(highlight * 0.22), location: 0.24),
                            .init(color: .white.opacity(highlight * 0.06), location: 0.50),
                            .init(color: .white.opacity(highlight * 0.42), location: 0.78),
                            .init(color: .white.opacity(highlight), location: 1.0)
                        ]),
                        center: .center,
                        startAngle: .degrees(-135),
                        endAngle: .degrees(225)
                    ),
                    lineWidth: 1.8
                )

            // Thin-prism dispersion: warm (least refracted) outermost,
            // cool (most refracted) furthest in from the rim.
            dispersionRing(inset: 1.2, color: Color(red: 1.0, green: 0.76, blue: 0.44), alpha: 0.30)
            dispersionRing(inset: 2.0, color: Color(red: 0.60, green: 1.0, blue: 0.80), alpha: 0.24)
            dispersionRing(inset: 2.8, color: Color(red: 0.56, green: 0.80, blue: 1.0), alpha: 0.36)
        }
        .allowsHitTesting(false)
    }

    private func dispersionRing(inset: CGFloat, color: Color, alpha: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius)
            .inset(by: inset)
            .stroke(color.opacity(alpha), lineWidth: 1.0)
    }
}

// MARK: - View state
// CommandLineTools ships no SwiftUIMacros plugin, so @State cannot be used here.
// The entrance animation is driven by CASpringAnimation at the window layer.

final class ViewAppearance: ObservableObject {
    @Published var copied = false
}

// MARK: - Shared capsule button

struct CapsuleButton: View {
    var title: String? = nil
    var icon: String? = nil
    var primary = false
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme

    private var ink: Color {
        scheme == .dark
            ? Color.white.opacity(0.92)
            : Color(red: 0.122, green: 0.165, blue: 0.267)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: (title == nil || icon == nil) ? 0 : 6) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.system(size: title == nil ? 13 : 11, weight: .medium))
                }
                if let title = title {
                    Text(title).font(.system(size: 12, weight: .medium))
                }
            }
            .padding(.horizontal, title == nil ? 12 : 13)
            .padding(.vertical, 7)
            .foregroundColor(primary ? .white : ink)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background(
            Capsule().fill(
                primary
                    ? Color.accentColor.opacity(0.92)
                    : (scheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.86))
            )
        )
        .overlay(
            Capsule().strokeBorder(
                Color.white.opacity(scheme == .dark ? 0.22 : 0.75),
                lineWidth: 0.8
            )
        )
    }
}

// MARK: - Stage 1: compact action bar

struct ActionBarView: View {
    let onTranslate: () -> Void
    let onSpeak: () -> Void
    let onCopy: () -> Void

    var body: some View {
        // Icons only - the three glyphs are self-explanatory and keep the bar
        // small enough not to cover the selected text.
        HStack(spacing: 7) {
            CapsuleButton(
                icon: "arrow.left.arrow.right",
                primary: true,
                action: onTranslate
            )
            CapsuleButton(
                icon: "speaker.wave.2.fill",
                action: onSpeak
            )
            CapsuleButton(
                icon: "doc.on.doc",
                action: onCopy
            )
        }
        .padding(9)
        .frame(width: 150, height: 54)
        .background(Color.clear)
        .overlay(GlassRim(radius: 18))
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}

// MARK: - Stage 2: 16:9 result window

struct ResultView: View {
    @ObservedObject var model: ResultModel
    @ObservedObject var ui: ViewAppearance

    let onClose: () -> Void
    let onRetry: () -> Void
    let onCopy: () -> Void
    let onSpeak: (String, Bool, URL?) -> Void

    @Environment(\.colorScheme) private var scheme

    private var ink: Color {
        scheme == .dark
            ? Color.white.opacity(0.92)
            : Color(red: 0.122, green: 0.165, blue: 0.267)
    }

    private var sub: Color {
        scheme == .dark
            ? Color.white.opacity(0.58)
            : Color(red: 0.122, green: 0.165, blue: 0.267).opacity(0.58)
    }

    private var cardFill: Color {
        let alpha = AppSettings.shared.cardAlpha
        return scheme == .dark
            ? Color(white: 0.14).opacity(alpha)
            : Color.white.opacity(alpha)
    }

    /// Keep a minimum backing for the caption so it stays legible even at the
    /// most translucent card level.
    private var captionFill: Color {
        let alpha = max(AppSettings.shared.cardAlpha, 0.62)
        return scheme == .dark
            ? Color(white: 0.14).opacity(alpha)
            : Color.white.opacity(alpha)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            infoArea
            footer
        }
        .padding(18)
        .frame(width: 560, height: 315, alignment: .top)
        .background(Color.clear)
        .overlay(closeButton, alignment: .topTrailing)
        .overlay(GlassRim(radius: 24))
        .clipShape(RoundedRectangle(cornerRadius: 24))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(model.kind == .word ? "单词" : "整句")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(Color.accentColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
            Text(String(model.sourceText.prefix(34)))
                .font(.system(size: 12))
                .foregroundColor(sub)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                // Keep the caption readable even when the outer glass is very
                // transparent and the wallpaper behind it is bright.
                .background(Capsule().fill(captionFill))
            Spacer(minLength: 26)
        }
        .padding(.trailing, 22)
    }

    private var infoArea: some View {
        ScrollView(.vertical, showsIndicators: true) {
            Group {
                switch model.state {
                case .loading:
                    loadingView
                case .word(let card):
                    wordCard(card)
                case .sentence(let data):
                    sentenceCard(data)
                case .failure(let message):
                    failureView(message)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            ZStack {
                // The blur layer itself is graded - otherwise SwiftUI's
                // material stays opaque and swallows the transparency slider.
                RoundedRectangle(cornerRadius: 16)
                    .fill(.ultraThinMaterial)
                    .opacity(AppSettings.shared.cardAlpha)
                // A tint above it preserves text contrast on any wallpaper.
                RoundedRectangle(cornerRadius: 16)
                    .fill(cardFill)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.white.opacity(0.55), lineWidth: 0.6)
        )
    }

    private var footer: some View {
        HStack(spacing: 8) {
            CapsuleButton(title: "重新翻译", icon: "arrow.clockwise") { onRetry() }
            CapsuleButton(
                title: model.copied ? "已复制" : "复制译文",
                icon: model.copied ? "checkmark" : "doc.on.doc",
                primary: true
            ) { onCopy() }
            Spacer()
            if model.truncated {
                Text("内容过长已截断").font(.system(size: 11)).foregroundColor(sub)
            }
            Text("Esc 关闭").font(.system(size: 11)).foregroundColor(sub)
        }
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(sub)
                .frame(width: 20, height: 20)
                .background(
                    Circle().fill(Color.white.opacity(scheme == .dark ? 0.12 : 0.55))
                )
        }
        .buttonStyle(.plain)
        .padding(14)
    }

    private var loadingView: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(model.kind == .word ? "查询本地词库…" : "翻译中…")
                .font(.system(size: 13))
                .foregroundColor(sub)
        }
    }

    private func wordCard(_ card: WordCardData) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(card.word)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundColor(ink)
                if let base = card.baseWord {
                    Text("↳ \(base)")
                        .font(.system(size: 12))
                        .foregroundColor(sub)
                }
                Spacer()
                Button {
                    onSpeak(card.word, false, card.audioURL)
                } label: {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 14))
                }
                .buttonStyle(.plain)
                .foregroundColor(Color.accentColor)
                .help("朗读发音")
            }

            phoneticRow(card)

            if let tags = card.tags, !tags.isEmpty {
                Text(TextClassifier.tagLabel(tags))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color.accentColor)
            }

            Divider().background(sub.opacity(0.3))

            if card.definitions.isEmpty {
                Text(card.isLookingUpOnline
                     ? "正在查询在线词典…"
                     : "本地与在线词库均未收录该词，可用发音按钮听读。")
                    .font(.system(size: 13))
                    .foregroundColor(sub)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(Array(card.definitions.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 13))
                        .foregroundColor(ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !card.examples.isEmpty {
                Divider().background(sub.opacity(0.3))
                Text("例句")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(sub)
                ForEach(Array(card.examples.prefix(3).enumerated()), id: \.offset) { _, example in
                    VStack(alignment: .leading, spacing: 3) {
                        exampleLine(example)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(example.chinese)
                            .font(.system(size: 11))
                            .foregroundColor(sub)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 4)
                }
            }

            if !card.isLookingUpOnline {
                Text(card.providerNote + (card.enhanced ? " · 在线补全" : ""))
                    .font(.system(size: 11))
                    .foregroundColor(sub)
                    .padding(.top, 2)
            }
        }
    }

    /// Renders the example with the target word bolded. The <b> markers come
    /// from the dictionary, so inflected forms (ran, running) are covered too.
    private func exampleLine(_ example: ExampleSentence) -> Text {
        var attributed = AttributedString("")
        let marked = example.marked.isEmpty ? example.english : example.marked
        let segments = marked
            .replacingOccurrences(of: "</b>", with: "<b>")
            .components(separatedBy: "<b>")
        for (index, segment) in segments.enumerated() {
            guard !segment.isEmpty else { continue }
            var piece = AttributedString(segment)
            piece.font = index % 2 == 1
                ? .system(size: 13, weight: .semibold)
                : .system(size: 13)
            piece.foregroundColor = ink
            attributed += piece
        }
        return Text(attributed)
    }

    private func phoneticRow(_ card: WordCardData) -> some View {
        HStack(spacing: 16) {
            if let uk = card.ukPhonetic, !uk.isEmpty {
                phoneticBadge("英", uk)
            }
            if let us = card.usPhonetic, !us.isEmpty {
                phoneticBadge("美", us)
            }
            if card.ukPhonetic == nil && card.usPhonetic == nil,
               let local = card.localPhonetic {
                phoneticBadge("音标", local)
            }
            if card.ukPhonetic == nil && card.usPhonetic == nil && card.localPhonetic == nil {
                Text("音标暂不可用")
                    .font(.system(size: 12))
                    .foregroundColor(sub)
            }
        }
    }

    private func phoneticBadge(_ label: String, _ value: String) -> some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(sub)
            Text("/\(value)/")
                .font(.system(size: 13))
                .foregroundColor(ink)
        }
    }

    private func sentenceCard(_ data: SentenceCardData) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(data.original)
                .font(.system(size: 14))
                .foregroundColor(sub)
                .fixedSize(horizontal: false, vertical: true)
            Divider().background(sub.opacity(0.3))
            Text(data.translation)
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(ink)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("整句翻译 · 由 \(data.provider) 提供")
                    .font(.system(size: 11))
                    .foregroundColor(sub)
                Spacer()
                Button {
                    onSpeak(data.original, TextClassifier.isChineseDominant(data.original), nil)
                } label: {
                    Label("朗读原文", systemImage: "speaker.wave.2")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundColor(Color.accentColor)
            }
        }
    }

    private func failureView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 20))
                .foregroundColor(sub)
            Text(message)
                .font(.system(size: 13))
                .foregroundColor(ink)
            Text("离线状态下单词模式仍可使用本地词库。")
                .font(.system(size: 12))
                .foregroundColor(sub)
            CapsuleButton(title: "重试", icon: "arrow.clockwise") { onRetry() }
        }
    }
}
