import Foundation
@main struct Test {
    static func main() {
        var count = 0
        func check(_ ok: Bool, _ label: String) { guard ok else { fatalError(label) }; count += 1 }
        let evidence = "Email: demo@example.com\nPassword: AbC+42!"
        let account = PassIntelligencePolicy.credential(caption: "Google аккаунт", evidence: evidence)
        check(account?.secret == "AbC+42!", "exact OCR password")
        check(account?.username == "demo@example.com", "OCR email")
        check(account?.host == "accounts.google.com", "Google host")
        check(PassIntelligencePolicy.credential(caption: "Google", evidence: "Пароль\nAbC!42")?.secret == "AbC!42", "next line")
        check(PassIntelligencePolicy.credential(caption: "Google", evidence: "Password: ••••••••") == nil, "masked")
        check(PassIntelligencePolicy.credential(caption: "Google", evidence: "Password: ********") == nil, "asterisks")
        check(PassIntelligencePolicy.credential(caption: "Google GitHub", evidence: evidence) == nil, "ambiguous service")
        check(PassIntelligencePolicy.credential(caption: "Google", evidence: evidence + "\nPassword: second") == nil, "ambiguous password")
        check(PassIntelligencePolicy.credential(caption: "Google seed phrase", evidence: evidence) == nil, "recovery blocked")
        check(PassIntelligencePolicy.key(caption: "Cloudflare", evidence: "API key: Example_42!")?.value == "Example_42!", "key evidence")
        check(PassIntelligencePolicy.key(caption: "private key", evidence: "API key: Example_42!") == nil, "private key blocked")
        check(PassIntelligencePolicy.category(caption: "договор", evidence: "", media: "Document") == "Agreement", "contract")
        check(PassIntelligencePolicy.category(caption: "паспорт", evidence: "", media: "Media") == "Identity", "identity")
        check(PassIntelligencePolicy.category(caption: "счёт", evidence: "", media: "Document") == "Receipt", "receipt")
        check(PassIntelligencePolicy.category(caption: "seed phrase", evidence: "", media: "Media") == "Protected media", "restricted media")
        check(PassIntelligencePolicy.projectHint("аккаунт для проекта iUmrah") == "Project iUmrah", "project")
        check(PassIntelligencePolicy.metadataCaption("Аккаунт Google") == "Аккаунт Google", "safe caption")
        check(PassIntelligencePolicy.metadataCaption("пароль: Example") == nil, "secret caption")
        check(PassIntelligencePolicy.metadataCaption("test@example.com") == nil, "email caption")
        check(PassIntelligencePolicy.isRetrieval("Можешь найти договор?") , "natural search")
        print("PASS \(count) intelligence scenarios")
    }
}
