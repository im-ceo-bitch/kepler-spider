import Foundation
@main struct ConnectionChecks {
    static func main() throws {
        let token = String(repeating: "a", count: 64); let id = UUID().uuidString
        let good = try PassChatGPTConnection(origin: "https://mac.example.com", workspace: id, token: token)
        precondition(tryEndpoint(good) == "https://mac.example.com/v1/spider-pass/chatgpt")
        for url in ["http://mac.example.com", "https://user@mac.example.com", "https://mac.example.com/path", "https://mac.example.com?token=x", "https://mac.example.com/#x"] {
            precondition((try? PassChatGPTConnection(origin: url, workspace: id, token: token)) == nil)
        }
        precondition((try? PassChatGPTConnection(origin: good.origin, workspace: id, token: "bad")) == nil)
        let setup = "SPIDERPASS1." + (try JSONEncoder().encode(good)).base64EncodedString()
        let decoded = try PassChatGPTConnection.fromSetupCode(setup)
        precondition(decoded == good)
        for invalid in ["", "SPIDERPASS1.bad", "wrong." + setup, "SPIDERPASS1." + String(repeating: "a", count: 4097)] {
            precondition((try? PassChatGPTConnection.fromSetupCode(invalid)) == nil)
        }
        let badSetup = "SPIDERPASS1." + Data("{\"origin\":\"http://example.com\",\"workspace\":\"\(id)\",\"token\":\"\(token)\"}".utf8).base64EncodedString()
        precondition((try? PassChatGPTConnection.fromSetupCode(badSetup)) == nil)
        let raw = Data(#"{"state":"awaiting","code":"DEVICE_AUTH_REQUIRED","models":[],"deviceCode":"ABCD-EFGH","url":"https://auth.openai.com/codex/device"}"#.utf8)
        let value = try JSONDecoder().decode(PassChatGPTStatus.self, from: raw)
        precondition(value.valid && value.officialDeviceCode == "ABCD-EFGH" && !value.verified)
        var unsafe = value; unsafe.url = "https://evil.example.com"; precondition(unsafe.officialDeviceCode == nil)
        precondition(!PassChatGPTStatus.validModel("openai/../../test"))
        precondition(value.confirmedModel == nil)
        let verified = PassChatGPTStatus(state: "connected", code: "VERIFIED", models: ["openai/gpt-fixture"], model: "openai/gpt-fixture")
        precondition(verified.confirmedModel == "openai/gpt-fixture")
        precondition(PassChatGPTStatus(state: "unverified", code: "TEST_REQUIRED", models: ["openai/gpt-fixture"], model: "openai/gpt-fixture").confirmedModel == nil)
        precondition(PassChatGPTStatus(state: "connected", code: "VERIFIED", models: [], model: "openai/gpt-fixture").confirmedModel == nil)
        precondition(PassChatGPTStatus(state: "connected", code: "VERIFIED", models: ["anthropic/claude"], model: "anthropic/claude").confirmedModel == nil)
        print("Swift connection checks passed")
    }
    static func tryEndpoint(_ connection: PassChatGPTConnection) -> String? { try? connection.endpoint().absoluteString }
}
