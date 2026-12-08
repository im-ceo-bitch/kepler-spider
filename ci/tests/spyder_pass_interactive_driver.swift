import Foundation

@main struct InteractiveChecks {
    static func main() throws {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ name: String) {
            precondition(condition(), name); count += 1
        }
        let basic = #"{"version":1,"kind":"checklist","title":"Checklist","items":[{"label":"Back up","checked":false}]}"#
        let metrics = #"{"version":1,"kind":"metrics","title":"Metrics","items":[{"label":"One","value":3,"unit":"ms"}]}"#
        let table = #"{"version":1,"kind":"table","title":"Table","items":[{"label":"A","text":"B"}]}"#
        let chart = #"{"version":1,"kind":"line","title":"Chart","items":[{"label":"A","value":3},{"label":"B","value":4}]}"#
        for valid in [basic, metrics, table, chart, chart.replacingOccurrences(of: "line", with: "bar")] {
            let card = PassResponseCard.parse(valid)
            check(card != nil, "valid card")
            check(card?.isValid == true, "Codable roundtrip validation")
            let plan = try PassChatPlan.decode("{\"action\":\"chat\",\"reply\":\"Example\",\"card\":\(valid)}")
            check(plan.card == card, "model integration")
        }
        for invalid in [
            basic.replacingOccurrences(of: "\"version\":1", with: "\"version\":2"),
            basic.replacingOccurrences(of: "\"checked\":false", with: "\"checked\":false,\"url\":\"https://evil.test\""),
            basic.replacingOccurrences(of: "\"checked\":false", with: "\"value\":7"),
            basic.replacingOccurrences(of: "Checklist", with: ""),
            basic.replacingOccurrences(of: "Back up", with: String(repeating: "a", count: 121)),
            chart.replacingOccurrences(of: "\"label\":\"B\"", with: "\"label\":\"A\""),
            chart.replacingOccurrences(of: ", {", with: ", {" ).replacingOccurrences(of: ",{\"label\":\"B\",\"value\":4}", with: ""),
            chart.replacingOccurrences(of: "\"value\":4", with: "\"value\":4,\"unit\":\"USD\""),
            metrics.replacingOccurrences(of: "\"value\":3", with: "\"value\":10000000000001"),
            table.replacingOccurrences(of: "\"text\":\"B\"", with: "\"checked\":true"),
            table.replacingOccurrences(of: "\"text\":\"B\"", with: "\"text\":\"B\",\"action\":\"delete\""),
            "{}", "[]", "not-json"
        ] { check(PassResponseCard.parse(invalid) == nil, "reject invalid: \(invalid.prefix(120))") }
        for action in ["save", "search"] {
            check((try? PassChatPlan.decode("{\"action\":\"\(action)\",\"card\":\(basic)}")) == nil, "vault actions cannot use model-provided content cards")
        }
        let search = try PassChatPlan.decode(#"{"action":"search","presentation":"collection","query":"GitHub"}"#)
        check(search.presentation == .collection, "collection hint")
        check((try? PassChatPlan.decode(#"{"action":"chat","presentation":"cards"}"#)) == nil, "no fake record presentation")
        check((try? PassChatPlan.decode(#"{"action":"search","presentation":"webview"}"#)) == nil, "no arbitrary renderer")
        let prompt = try PassChatPlan.prompt(input: "Google", context: Array(repeating: String(repeating: "a", count: 1000), count: 4), capture: false)
        check(prompt.utf8.count <= PassChatGPTClient.maxPromptBytes && prompt.contains("presentation") && prompt.contains("table"), "bridge request bound")
        var thread = PassChatThread()
        thread.turns = [PassChatTurn(request: "test", reply: "example", card: PassResponseCard.parse(basic)), PassChatTurn(request: "search", reply: "results", records: [UUID()], presentation: .collection)]
        var archive = PassChatArchive(); try archive.put(thread)
        let decoded = try JSONDecoder().decode(PassChatArchive.self, from: JSONEncoder().encode(archive))
        check(decoded.threads == archive.threads, "persist interactive layout")
        let legacy = #"{"id":"00000000-0000-0000-0000-000000000001","request":"old","reply":"old","records":[]}"#
        let old = try JSONDecoder().decode(PassChatTurn.self, from: Data(legacy.utf8))
        check(old.presentation == nil && old.card == nil, "old history remains compatible")
        for brand in PassBrand.catalog {
            for host in brand.hosts { check(PassBrand.resolve(website: "https://\(host)/account?secret=local")?.id == brand.id, "exact host") }
            let url = URLComponents(string: brand.iconURL)!
            check(url.scheme == "https" && url.user == nil && url.password == nil && url.query == nil && url.fragment == nil, "public fixed resource")
        }
        for host in ["https://github.com.evil.test", "https://github.com@evil.test", "https://evil.test/github.com", "https://user:secret@github.com", "http://github.com:8080", "http://127.0.0.1", "http://192.168.1.1", "file:///etc/passwd", "https://private.company.local", "https://localhost", "", "https://[::1]"] {
            check(PassBrand.resolve(website: host) == nil, "deny \(host)")
        }
        check(PassBrand.resolve(website: "", category: "API key", title: "GitHub API key")?.id == "github", "known local API title")
        check(PassBrand.resolve(website: "", category: "Note", title: "GitHub API key") == nil, "no inference from arbitrary note")
        check(PassBrand.registered("https://evil.test") == nil, "no model URL")
        check(PassBrand.validCache(["google": Data([1])]), "bounded known icon")
        check(!PassBrand.validCache(["unknown": Data([1])]), "unknown cache key")
        check(!PassBrand.validCache(["google": Data()]), "empty icon")
        check(!PassBrand.validCache(["google": Data(repeating: 0, count: PassBrand.maxStoredIcon + 1)]), "oversized icon")
        print("PASS \(count) interactive response and logo policy scenarios")
    }
}
