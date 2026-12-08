import Foundation
@main struct PassContextSearchDriver {
    static func main() throws {
        var count = 0
        func check(_ value: @autoclosure () -> Bool, _ label: String) { precondition(value(), label); count += 1 }
        let now = Date(timeIntervalSince1970: 1796428800)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let yesterday = cal.date(byAdding: .day, value: -1, to: now)!
        let weekAgo = cal.date(byAdding: .day, value: -7, to: now)!
        func record(_ title: String, kind: SpyderIDKind = .passwords, category: String = "Account", detail: String = "", date: Date? = nil) -> SpyderIDRecord {
            var r = SpyderIDRecord(kind: kind); r.title = title; r.categoryLabel = category; r.searchDescription = detail; r.modified = date ?? now; return r
        }
        var work = record("GitHub", detail: "Project Spider Work", date: yesterday); work.password = "TEST_PASSWORD_SENTINEL"
        let personal = record("GitHub", detail: "Project iumrah Personal")
        let google = record("Google", detail: "Project Spider Work")
        let seed = record("Recovery key", kind: .notes, category: "Crypto recovery")
        let quote = record("Idea", kind: .notes, category: "Quote", detail: "Project Spider")
        var note = record("Protected note", kind: .notes, category: "Note"); note.note = "TEST_PRIVATE_NOTE_SENTINEL"; note.privateNote = true
        var document = record("Protected scan", kind: .documents, category: "Protected media"); document.recognizedText = "TEST_OCR_SECRET_SENTINEL"
        var publicDoc = record("Contract", kind: .documents, category: "Agreement"); publicDoc.recognizedText = "Invoice reference ABCD"
        var publicNote = record("Public note", kind: .notes, category: "Note"); publicNote.note = "public phrase"; publicNote.privateNote = false
        let records = [work, personal, google, seed, quote, note, document, publicDoc, publicNote]
        func search(_ q: String, rewrite: String? = nil, reviewed: Bool = false) -> PassContextSearch.Result {
            PassContextSearch.search(records, original: q, rewrite: rewrite, allowRewrite: reviewed, now: now, calendar: cal)
        }
        check(Set(search("Найди пароль от гитхаба").ids) == Set([work.id, personal.id]), "RU inflected alias")
        check(Set(search("Find Githab passwords").ids) == Set([work.id, personal.id]), "known typo")
        check(search("GitHub parol Spider").ids == [work.id], "UZ search")
        check(search("Найди рабочий Google").ids == [google.id], "work filter")
        check(search("Найди личный GitHub").ids == [personal.id], "personal filter")
        check(search("Покажи все по проекту Spider").total == 3, "project group")
        check(search("Где мои 24 слова от кошелька").ids == [seed.id], "recovery label, not secret")
        check(search("Найди цитату").ids == [quote.id], "quote category")
        check(search("Что я сохранял вчера?").ids == [work.id], "date-only")
        check(search("Найди GitHub вчера").ids == [work.id], "date and service")
        check(search("Найди GitHub сегодня").ids == [personal.id], "today and service")
        check(search("Найди GitHub неделю назад", rewrite: "GitHub", reviewed: false).ids.isEmpty, "no broadened auto rewrite")
        let oldDocument = record("Contract", kind: .documents, category: "Agreement", date: weekAgo)
        let dated = PassContextSearch.search(records + [oldDocument], original: "Найди документ который я отправлял неделю назад", now: now, calendar: cal)
        check(dated.ids == [oldDocument.id] && dated.dateFiltered, "week ago and explicit modified date")
        check(search(String(repeating: "GitHub ", count: 100)).ids.isEmpty, "overlong query does not broaden")
        check(search("Найди пароль Google по проекту Other", rewrite: "Google", reviewed: true).ids.isEmpty, "explicit project cannot disappear")
        check(search("Найди рабочий GitHub вчера xyz", rewrite: "GitHub", reviewed: true).ids == [work.id], "rewrite retains time and work")
        check(search("Найди рабочий GitHub вчера xyz", rewrite: "Google", reviewed: true).ids.isEmpty, "rewrite retains original service")
        check(search("TEST_PASSWORD_SENTINEL").ids.isEmpty, "password not searchable")
        check(search("TEST_PRIVATE_NOTE_SENTINEL").ids.isEmpty, "secret note not searchable")
        check(search("TEST_OCR_SECRET_SENTINEL").ids.isEmpty, "protected OCR not searchable")
        check(search("Invoice ABCD").ids == [publicDoc.id], "public document OCR")
        check(search("public phrase").ids == [publicNote.id], "public note")
        check(search("найди").ids.isEmpty, "empty search")
        check(PassContextSearch.followUp("Открой второй аккаунт") == .position(2), "RU ordinal")
        check(PassContextSearch.followUp("Show the first item") == .position(1), "EN ordinal")
        check(PassContextSearch.followUp("ikkinchi") == .position(2), "UZ ordinal")
        check(PassContextSearch.followUp("Покажи только рабочие") == .narrow("рабочие"), "scope")
        check(PassContextSearch.followUp("Найди второй GitHub") == nil, "new query not hijacked")
        check(PassContextSearch.followUp("Открой его") == .previous, "pronoun")
        let previous = [personal.id, work.id, google.id]
        check(PassContextSearch.resolve(.position(2), previous: previous, records: records) == .records([work.id]), "position retains order")
        check(PassContextSearch.resolve(.position(2), previous: previous, records: records.filter { $0.id != work.id }) == .unavailable, "deletion must not shift index")
        check(PassContextSearch.resolve(.position(4), previous: previous, records: records) == .unavailable, "out of range")
        check(PassContextSearch.resolve(.position(1), previous: [], records: records) == .noContext, "empty context")
        check(PassContextSearch.resolve(.previous, previous: previous, records: records) == .noContext, "ambiguous pronoun")
        check(PassContextSearch.resolve(.previous, previous: [work.id], records: records) == .records([work.id]), "single pronoun")
        check(PassContextSearch.resolve(.narrow("рабочие"), previous: previous, records: records) == .records([work.id, google.id]), "narrow within previous")
        check(PassContextSearch.resolve(.narrow("Google"), previous: [work.id], records: records) == .records([]), "no scope escape")
        check(PassContextSearch.scopedRecords(records, previous: [work.id]).map(\.id) == [work.id], "cloud scope")
        let semantic = PassContextSearch.search(records, original: "GitHub рабочий blah", rewrite: "deploy", allowRewrite: true, now: now, calendar: cal, semantic: { _,_ in [google, work] })
        check(semantic.ids == [work.id] && semantic.rewritten, "semantic cannot escape anchors")
        let many = (0..<25).map { record("GitHub \($0)") }
        let limited = PassContextSearch.search(many, original: "GitHub")
        check(limited.total == 25 && limited.ids.count == 20, "bounded response with honest count")
        check(PassContextSearch.search(many.reversed(), original: "GitHub").ids == limited.ids, "deterministic order")
        check(PassIntelligencePolicy.isRetrieval("Что я сохранял вчера?"), "natural question")
        check(!PassIntelligencePolicy.isRetrieval("Сохрани пароль GitHub"), "save stays save")
        let plan = try PassChatPlan.decode(#"{"action":"search","scope":"previous","position":2}"#)
        check(plan.scope == .previous && plan.position == 2, "validated context plan")
        for raw in [#"{"action":"search","scope":"previous","position":0}"#, #"{"action":"search","scope":"previous","position":21}"#, #"{"action":"search","scope":"vault","position":2}"#, #"{"action":"save","scope":"previous"}"#, #"{"action":"search","recordID":"fake"}"#] {
            check((try? PassChatPlan.decode(raw)) == nil, "reject invalid context plan")
        }
        let prompt = try PassChatPlan.prompt(input: "show it", capture: false, previousResults: true)
        check(prompt.contains("previous_local_results") && !prompt.contains(work.id.uuidString), "no record IDs in prompt")
        var thread = PassChatThread(); thread.turns = [.init(request: "Search", reply: "Found", records: previous)]
        let roundtrip = try JSONDecoder().decode(PassChatThread.self, from: JSONEncoder().encode(thread))
        check(roundtrip.turns.last?.records == previous, "context survives encrypted-history Codable roundtrip")
        print("PASS \(count) context search scenarios")
    }
}
