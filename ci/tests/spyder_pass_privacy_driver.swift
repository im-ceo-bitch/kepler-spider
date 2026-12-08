import Foundation
@main struct PrivacyChecks {
    static func main() {
        let secret = "local-fixture-!password"
        let privateNote = "alpha beta gamma delta fixture"
        let secrets = [secret, privateNote, "abc", "x"]
        var checked = 0
        func check(_ text: String, _ allowed: Bool, _ saved: [String] = []) {
            precondition(PassCloudPrivacy.permits(text, secrets: saved) == allowed, "Privacy fixture \(checked) failed")
            checked += 1
        }
        for input in ["Find my GitHub account", "Найди пароль от Google", "Google parolini topib ber", "Capture an API credential. Category: API key.", "Capture a private note. Category: Note.", "Capture an account for public service Google. Category: Account.", "Search my local vault for items related to the public service Google.", "Show me my projects", "a longer word abcdef", "extra"] { check(input, true, secrets) }
        for input in ["", " \n ", "hello\u{0000}world", String(repeating: "a", count: 2501), "Email: fixture@example.com", "Пароль: test!123", "Password = example", "API key: example", "token: example", "seed phrase: sample", "-----BEGIN PRIVATE KEY-----", "ghp_12345678901234567890", "sk-fixture0000000000", "Bearer abcdefghijklmnop", "eyJabcdef.abcdefgh.ijklmnop", String(repeating: "a", count: 64), "https://user:fixture@example.com", "show " + secret, privateNote, "value abc", "x", "show x"] { check(input, false, secrets) }
        check("a.b", false, ["a.b"]); check("search about a.b please", false, ["a.b"]); check("search about axb please", true, ["a.b"])
        let context = PassCloudPrivacy.priorInputs(["old", "Find GitHub", "Send " + secret, "hello", "fixture@example.com"], secrets: secrets)
        precondition(context == ["Find GitHub", "hello"]); checked += 1
        precondition(PassCloudPrivacy.priorInputs([String(repeating: "a", count: 501)], secrets: []).isEmpty); checked += 1
        print("PASS \(checked) cloud privacy scenarios")
    }
}
