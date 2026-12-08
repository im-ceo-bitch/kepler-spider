import Foundation
@main struct ChatChecks {
    static func main() throws {
        let ok = try PassChatPlan.decode(#"{"action":"save","category":"Account","reply":null,"query":null}"#)
        precondition(ok.action == .save && ok.category == .account)
        let fenced = try PassChatPlan.decode("```json\n{\"action\":\"search\",\"query\":\"GitHub\"}\n```")
        precondition(fenced.action == .search && fenced.query == "GitHub")
        for value in [#"{"action":"delete"}"#, #"{"action":"save","password":"secret"}"#, #"{"action":"save","category":"anything"}"#, #"{"action":"search","recordID":"abc"}"#, "not json", "[]"] {
            precondition((try? PassChatPlan.decode(value)) == nil)
        }
        let prompt = try PassChatPlan.prompt(input: "Capture an account for public service Google.", context: Array(repeating: String(repeating: "x", count: 2000), count: 4), capture: true)
        precondition(prompt.utf8.count <= PassChatGPTClient.maxPromptBytes && prompt.contains("Google"))
        precondition((try? PassChatPlan.prompt(input: String(repeating: "a", count: PassChatGPTClient.maxPromptBytes), capture: false)) == nil)
        var archive = PassChatArchive(); var thread = PassChatThread(); let id = thread.id
        let first = PassChatTurn(request: "Save protected item", reply: "Saved", records: [UUID()]); thread.turns.append(first); try archive.put(thread)
        var branch = thread; let second = PassChatTurn(request: "Hello", reply: "Hi", cloudInput: "Hello", cloudReply: "Hi"); branch.turns.append(second); try archive.put(branch)
        thread.turns.append(PassChatTurn(request: "Other", reply: "OK")); try archive.put(thread); try archive.put(thread)
        precondition(archive.threads.count == 1 && archive.threads[0].id == id && archive.threads[0].turns.count == 3)
        let decoded = try JSONDecoder().decode(PassChatArchive.self, from: JSONEncoder().encode(archive))
        precondition(decoded.threads == archive.threads)
        print("PASS Chat plan, bounds, archive merge, Codable")
    }
}
