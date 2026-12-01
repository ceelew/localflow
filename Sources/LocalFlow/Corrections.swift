import AppKit
import ApplicationServices
import Carbon

/// A word LocalFlow got wrong that the user fixed by hand, offered in the menu for the dictionary.
struct WordSuggestion: Equatable {
    /// What LocalFlow typed, lowercased ("cooper netties").
    let heard: String
    /// What the user changed it to ("Kubernetes").
    let term: String
}

/// Learn from corrections: after a paste, remember the pasted text and the text field it went into.
/// A little later, read that field once more and compare. If the user replaced a word that looks like
/// a name or jargon, offer it as a dictionary entry.
///
/// Privacy: it reads only the focused field LocalFlow just pasted into, never a password field, and
/// keeps at most 60 characters on either side of the paste in memory. Nothing is written to disk or the
/// log unless the user picks a suggestion, which adds one line to the dictionary.
/// Used only from the main thread.
final class CorrectionWatcher {
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "learnCorrections") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "learnCorrections") }
    }

    /// Called when a new suggestion arrives.
    var onSuggestion: (() -> Void)?
    private(set) var suggestions: [WordSuggestion] = []
    private var dismissed: [WordSuggestion] = []

    private struct Watch {
        let element: AXUIElement
        let pasted: String
        let before: String
        let after: String
    }
    private var watch: Watch?
    private var timer: Timer?
    private var appObserver: NSObjectProtocol?

    /// How long after a paste to look at the field again, unless the user dictates or switches apps first.
    private static let checkDelay = 30.0
    private static let anchorLength = 60
    /// Skip very large fields (long documents): reading them is slow and the paste is hard to locate.
    private static let maxFieldLength = 200_000

    init() {
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.check()
        }
    }

    /// Call right after pasting. Waits for the paste to land, then records where it went.
    func pasted(_ text: String) {
        check()
        guard Self.enabled, AXIsProcessTrusted() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.start(text)
        }
    }

    /// Compare now and stop watching. Called before the next dictation, on app switch, or by the timer.
    func check() {
        timer?.invalidate()
        timer = nil
        guard let w = watch else { return }
        watch = nil
        guard let value = Self.readValue(w.element), let edited = Self.locate(in: value, before: w.before, after: w.after) else { return }
        let found = CorrectionDiff.suggestions(original: w.pasted, edited: edited, isKnownWord: Self.isKnownWord)
        let terms = Set(Config.dictionaryTerms().map { $0.lowercased() })
        var added = 0
        for s in found where !terms.contains(s.term.lowercased()) && !suggestions.contains(s) && !dismissed.contains(s) {
            suggestions.append(s)
            added += 1
        }
        if suggestions.count > 10 { suggestions.removeFirst(suggestions.count - 10) }
        if added > 0 {
            Log.info("corrections: \(added) new word suggestion(s)")
            onSuggestion?()
        }
    }

    /// Forget the current paste and all suggestions without reading the field again.
    func stop() {
        timer?.invalidate()
        timer = nil
        watch = nil
        dismissAll()
    }

    func accept(_ s: WordSuggestion) {
        Config.addDictionaryEntry(heard: s.heard, term: s.term)
        suggestions.removeAll { $0 == s }
    }

    func dismiss(_ s: WordSuggestion) {
        suggestions.removeAll { $0 == s }
        dismissed.append(s)
    }

    func dismissAll() {
        dismissed += suggestions
        suggestions.removeAll()
    }

    private func start(_ text: String) {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.25)
        guard !Self.isSecure(element), let value = Self.readValue(element),
              let range = value.range(of: text, options: .backwards) else { return }
        let before = String(value[..<range.lowerBound].suffix(Self.anchorLength))
        let after = String(value[range.upperBound...].prefix(Self.anchorLength))
        watch = Watch(element: element, pasted: text, before: before, after: after)
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkDelay, repeats: false) { [weak self] _ in
            self?.check()
        }
    }

    private static func isSecure(_ element: AXUIElement) -> Bool {
        for attribute in [kAXRoleAttribute, kAXSubroleAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
               (value as? String) == (kAXSecureTextFieldSubrole as String) { return true }
        }
        return IsSecureEventInputEnabled()
    }

    private static func readValue(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
              let text = value as? String, text.count <= maxFieldLength else { return nil }
        return text
    }

    /// Finds the pasted region again by the text around it. Returns nil if the surroundings changed.
    static func locate(in value: String, before: String, after: String) -> String? {
        var start = value.startIndex
        if !before.isEmpty {
            guard let r = value.range(of: before, options: .backwards) else { return nil }
            start = r.upperBound
        }
        var end = value.endIndex
        if !after.isEmpty {
            guard let r = value.range(of: after, range: start..<value.endIndex) else { return nil }
            end = r.lowerBound
        }
        return String(value[start..<end])
    }

    static func isKnownWord(_ word: String) -> Bool {
        NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0).location == NSNotFound
    }
}

/// Word-level comparison of what was pasted with what the field holds now.
enum CorrectionDiff {
    static func suggestions(original: String, edited: String, isKnownWord: (String) -> Bool) -> [WordSuggestion] {
        let a = original.split(whereSeparator: \.isWhitespace).map(String.init)
        let b = edited.split(whereSeparator: \.isWhitespace).map(String.init)
        let na = a.map(normalize), nb = b.map(normalize)
        guard !a.isEmpty, !b.isEmpty, a.count <= 400, b.count <= 600 else { return [] }

        // Longest common subsequence of normalized words.
        var lcs = Array(repeating: Array(repeating: 0, count: nb.count + 1), count: na.count + 1)
        for i in stride(from: na.count - 1, through: 0, by: -1) {
            for j in stride(from: nb.count - 1, through: 0, by: -1) {
                lcs[i][j] = na[i] == nb[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        // If most of the text changed, the user rewrote it rather than fixing a word.
        guard Double(lcs[0][0]) >= Double(a.count) * 0.5 else { return [] }

        var results: [WordSuggestion] = []
        var i = 0, j = 0
        while i < na.count || j < nb.count {
            if i < na.count, j < nb.count, na[i] == nb[j] { i += 1; j += 1; continue }
            // Collect one changed stretch: words removed from the paste and words typed in their place.
            let i0 = i, j0 = j
            while i < na.count || j < nb.count {
                if i < na.count, j < nb.count, na[i] == nb[j] { break }
                if j < nb.count, i == na.count || lcs[i][j + 1] >= lcs[i + 1][j] { j += 1 } else { i += 1 }
            }
            let removed = Array(a[i0..<i]), typed = Array(b[j0..<j])
            let atSentenceStart = i0 == 0 || a[i0 - 1].last.map { ".!?:".contains($0) } == true
            if let s = candidate(removed: removed, typed: typed, atSentenceStart: atSentenceStart, isKnownWord: isKnownWord) {
                results.append(s)
            }
        }
        return results
    }

    private static func candidate(removed: [String], typed: [String], atSentenceStart: Bool,
                                  isKnownWord: (String) -> Bool) -> WordSuggestion? {
        guard (1...4).contains(removed.count), (1...3).contains(typed.count) else { return nil }
        let heard = removed.map(normalize).joined(separator: " ")
        let words = typed.map { $0.trimmingCharacters(in: edgePunctuation) }.filter { !$0.isEmpty }
        guard !words.isEmpty, !heard.isEmpty else { return nil }
        let term = words.joined(separator: " ")
        guard heard != term.lowercased() else { return nil } // only capitalization or punctuation changed

        // Only names and jargon belong in the dictionary, not ordinary rewording ("meeting" -> "call").
        let looksLikeName = words.contains { word in
            let letters = word.filter(\.isLetter)
            let innerCaps = letters.dropFirst().contains(where: \.isUppercase)       // iPhone, Base44, LocalFlow
            let digits = word.contains(where: \.isNumber) && !letters.isEmpty
            let capitalized = letters.first?.isUppercase == true && !atSentenceStart
            return innerCaps || digits || capitalized || !isKnownWord(word)
        }
        guard looksLikeName else { return nil }

        // The fix should sound roughly like what was heard; otherwise it's a different word, not a mishearing.
        guard similarity(heard.filter(\.isLetter), term.lowercased().filter(\.isLetter)) >= 0.4 else { return nil }
        return WordSuggestion(heard: heard, term: term)
    }

    /// Sentence punctuation and quotes around a word. Leaves characters that belong to names, like C# or C++.
    private static let edgePunctuation = CharacterSet(charactersIn: ".,;:!?\"'()[]{}“”‘’…")

    static func normalize(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.symbols))
    }

    /// 1 minus the edit distance divided by the longer length.
    static func similarity(_ x: String, _ y: String) -> Double {
        let s = Array(x), t = Array(y)
        guard !s.isEmpty, !t.isEmpty else { return s.isEmpty && t.isEmpty ? 1 : 0 }
        var row = Array(0...t.count)
        for i in 1...s.count {
            var prev = row[0]
            row[0] = i
            for j in 1...t.count {
                let cur = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (s[i - 1] == t[j - 1] ? 0 : 1))
                prev = cur
            }
        }
        return 1 - Double(row[t.count]) / Double(max(s.count, t.count))
    }
}
