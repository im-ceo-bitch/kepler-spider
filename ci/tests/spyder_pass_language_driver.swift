import Foundation
@main struct PassLanguageDriver {
    static func main() {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ label: String) { precondition(condition(), label); count += 1 }
        let now = Date(timeIntervalSince1970: 1796428800)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(secondsFromGMT: 0)!
        func score(_ text: String, _ fields: [String], at date: Date = Date(timeIntervalSince1970: 1796428800)) -> Int? {
            PassLanguage.score(PassLanguage.query(text, now: now, calendar: cal), fields: fields, modified: date)
        }
        check(score("Найди мой пароль от GitHub", ["GitHub", "passwords"]) != nil, "RU account")
        check(score("Найди ключ, который я сохранял для деплоя бэкенда iUmrah", ["iUmrah", "API token", "backend deployment"]) != nil, "RU concepts")
        check(score("find passport", ["Паспорт", "документы"]) != nil, "cross-language")
        check(score("shartnoma topib ber", ["Contract"]) != nil, "UZ concept")
        check(score("parol GitHub", ["GitHub", "Пароли"]) != nil, "UZ password")
        check(score("договор Spyder", ["договор", "iUmrah"]) == nil, "no cross project match")
        check(score("найди", ["GitHub"]) == nil, "empty intent")
        check(score("найди паспорт для визы", ["Passport", "Visa"]) != nil, "multi token")
        check(score("найди паспорт для визы", ["Passport"]) == nil, "no fabricated match")
        check(score("github", ["GitHub"])! > score("пароль", ["password"])!, "exact ranking")
        check(score("сегодня", ["x"]) != nil, "today")
        check(score("вчера", ["x"]) == nil, "yesterday excludes today")
        let yesterday = cal.date(byAdding: .day, value: -1, to: now)!
        check(score("вчера", ["x"], at: yesterday) != nil, "yesterday includes yesterday")
        let lastMonth = cal.date(byAdding: .month, value: -1, to: now)!
        check(score("договор в прошлом месяце", ["contract"], at: lastMonth) != nil, "month range")
        check(score("договор в прошлом месяце", ["contract"]) == nil, "month excludes now")
        check(PassLanguage.capture("Сохрани API-ключ Cloudflare")?.kind == .secret, "secret capture")
        check(PassLanguage.capture("Сохрани пароль GitHub")?.kind == .account, "account capture")
        check(PassLanguage.capture("Сохрани паспорт для визы")?.kind == .document, "document capture")
        check(PassLanguage.capture("Сохрани идею проекта")?.kind == .note, "note capture")
        check(PassLanguage.capture("Сохрани seed-фразу") == nil, "block seed dictation")
        check(PassLanguage.capture("Сохрани приватный ключ") == nil, "block private key dictation")
        check(PassLanguage.capture("   ") == nil, "empty capture")
        check(PassLanguage.capture("Сохрани API-ключ Cloudflare")?.title == "API-ключ Cloudflare", "explicit title")
        check(PassLanguage.capture(String(repeating: "a", count: 10000))!.title.count <= 500, "bounded input")
        print("PASS \(count) language scenarios")
    }
}
