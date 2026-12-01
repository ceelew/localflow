import Foundation

/// Cases for `LocalFlow --test-corrections`: what was pasted, what the user left in the field,
/// and the suggestions expected (empty when none should be offered).
enum CorrectionTests {
    static let cases: [(pasted: String, edited: String, expected: [String])] = [
        ("We should deploy it on cooper netties next week.", "We should deploy it on Kubernetes next week.", ["cooper netties -> Kubernetes"]),
        ("Ask base 44 about the pricing.", "Ask Base44 about the pricing.", ["base 44 -> Base44"]),
        ("I talked to Sarah about the launch.", "I talked to Sara about the launch.", ["sarah -> Sara"]),
        ("The local flow app works.", "The LocalFlow app works.", ["local flow -> LocalFlow"]),
        ("Let's open a jera ticket for it.", "Let's open a Jira ticket for it.", ["jera -> Jira"]),
        // Typing more after the paste is not a correction.
        ("Thanks for the update.", "Thanks for the update. See you tomorrow at the standup.", []),
        // Ordinary rewording is not a dictionary word.
        ("Let's have a meeting on Friday.", "Let's have a call on Friday.", []),
        ("I think it's fine.", "I think it is fine.", []),
        ("their going to the store", "they're going to the store", []),
        // Only capitalization or punctuation changed.
        ("see you soon", "See you soon!", []),
        // Rewrote the whole thing.
        ("Can you send me the doc?", "Never mind, I found the document in Drive already.", []),
        // Deleted words.
        ("This is really very important.", "This is important.", []),
        // Capitalizing the first word of a sentence isn't a signal on its own.
        ("Okay. sync later.", "Okay. Sink later.", []),
    ]

    static func run() -> Bool {
        var failures = 0
        for c in cases {
            let got = CorrectionDiff.suggestions(original: c.pasted, edited: c.edited, isKnownWord: CorrectionWatcher.isKnownWord)
                .map { "\($0.heard) -> \($0.term)" }
            let ok = got == c.expected
            if !ok { failures += 1 }
            print("\(ok ? "ok  " : "FAIL") \(c.pasted)  =>  \(c.edited)\n     got \(got)\(ok ? "" : ", expected \(c.expected)")")
        }
        // Dictionary replacements apply to the raw transcript.
        let replaced = RuleCleaner.applyReplacements("We use Cooper, netties and base 44.", [("cooper netties", "Kubernetes"), ("base 44", "Base44")])
        let replaceOK = replaced == "We use Kubernetes and Base44."
        if !replaceOK { failures += 1 }
        print("\(replaceOK ? "ok  " : "FAIL") replacements: \(replaced)")
        print("\(cases.count + 1 - failures)/\(cases.count + 1) passed")
        return failures == 0
    }
}
