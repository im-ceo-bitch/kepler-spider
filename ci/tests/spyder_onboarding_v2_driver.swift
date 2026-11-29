import Foundation

@main struct OnboardingV2Driver {
    static func main() {
        var model = RecoveryInputModel()
        let sample = (0..<12).map { _ in "alpha" }
        let long = (0..<24).map { _ in "bravo" }
        precondition(model.filled == 0 && model.completePhrase == nil)
        precondition(model.paste("  " + sample.joined(separator: "\n\t").uppercased() + "  "))
        precondition(model.count == 12 && model.fields == sample)
        precondition(model.edit(long.joined(separator: " "), at: 7))
        precondition(model.count == 24 && model.fields == long)
        precondition(!model.paste("alpha beta gamma"))
        precondition(!model.paste(long.joined(separator: " ") + " extra"))
        precondition(model.fields == long)
        precondition(!model.edit("a1", at: 0) && !model.edit("alpha", at: 99))
        precondition(model.edit(" ", at: 0) && model.completePhrase == nil)
        precondition(model.edit("BRAVO", at: 0) && model.completePhrase != nil)
        model.reset(count: 12)
        precondition(model.count == 12 && model.filled == 0)
        for length in [12, 24] {
            for _ in 0..<100 {
                let words = Array(repeating: "alpha", count: length)
                let c = RecoveryChallenge(words: words, decoys: ["beta", "gamma", "delta"])!
                precondition(c.positions.count == 3 && Set(c.positions).count == 3)
                precondition(c.positions.allSatisfy(words.indices.contains))
                precondition(c.choices.allSatisfy { $0.count == 3 && Set($0).count == 3 && $0.contains("alpha") })
                precondition(c.verifies(Array(repeating: "alpha", count: 3), words: words))
                precondition(!c.verifies(["alpha", "alpha", "beta"], words: words))
                precondition(!c.verifies([], words: words))
            }
        }
        precondition(RecoveryChallenge(words: sample, decoys: ["alpha"]) == nil)
        precondition(RecoveryChallenge(words: [], decoys: ["beta", "gamma"]) == nil)
        precondition(!WalletAppLockPreference.initiallyUnlocked(hasWallet: false, enabled: false))
        precondition(WalletAppLockPreference.initiallyUnlocked(hasWallet: true, enabled: false))
        precondition(!WalletAppLockPreference.initiallyUnlocked(hasWallet: true, enabled: true))
        precondition(WalletAppLockPreference.canResumeWithoutPrompt(wasUnlocked: true, enabled: false))
        precondition(!WalletAppLockPreference.canResumeWithoutPrompt(wasUnlocked: true, enabled: true))
        precondition(!WalletAppLockPreference.canResumeWithoutPrompt(wasUnlocked: false, enabled: false))
        print("PASS onboarding 2.0 recovery input, challenge and presentation lock policy")
    }
}
