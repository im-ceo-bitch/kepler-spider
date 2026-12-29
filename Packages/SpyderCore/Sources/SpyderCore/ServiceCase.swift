import Foundation

/// Domain-separated, closed vocabulary. Neither a service response nor a deep
/// link can provide a string for an identity key to sign.
public struct SpyderCaseRequest: Sendable {
    public enum Failure: Error { case invalid }
    public static let latestDeletion = String(repeating: "0", count: 32)
    public let action: String
    public let owner: String
    public let id: String
    public let origin: String
    public let target: String
    public let reason: String

    public static func validWebAddress(_ value: String, originOnly: Bool) -> Bool {
        guard value.hasPrefix("https://"), value.utf8.count <= 1024,
              value.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else { return false }
        let address = value.dropFirst(8)
        let host = String(address.prefix { $0 != "/" })
        let path = String(address.dropFirst(host.count))
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.count <= 253, labels.count >= 2,
              let last = labels.last, last.count >= 2, last.utf8.allSatisfy({ (97...122).contains($0) }),
              labels.allSatisfy({ (1...63).contains($0.count) && $0.first != "-" && $0.last != "-" &&
                  $0.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 } }),
              !["localhost","local","test","invalid","example","example.org","example.net","example.com","internal","onion","workers.dev"]
                 .contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return false }
        return originOnly ? path.isEmpty :
            path.range(of: #"^(?:/[A-Za-z0-9_~-][A-Za-z0-9_.~-]*)*/?$"#, options: .regularExpression) != nil
    }

    static func hex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.contains(where: { $0 != "0" }) &&
        value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public init(origin: String, action: String, owner: String, id: String,
                target: String = "-", reason: String = "-") throws {
        guard Self.validWebAddress(origin, originOnly: true), Self.hex(owner, count: 64),
              Self.hex(id, count: 32) || (action == "status" && id == Self.latestDeletion) else { throw Failure.invalid }
        switch action {
        case "report":
            guard Self.hex(target, count: 64), target != owner,
                  ["spam","impersonation","harassment","other"].contains(reason) else { throw Failure.invalid }
        case "delete", "status":
            guard target == "-", reason == "-" else { throw Failure.invalid }
        default: throw Failure.invalid
        }
        self.origin = origin
        self.action = action
        self.owner = owner
        self.id = id
        self.target = target
        self.reason = reason
    }

    func fields(device: String, certificate: String, seconds: Int64) throws -> (Data, [String:String]) {
        guard seconds > 0, action == "delete"
            ? (device == "-" && certificate == "-")
            : (Self.hex(device, count: 64) && Self.hex(certificate, count: 128)) else { throw Failure.invalid }
        let time = String(seconds)
        let bytes = ["spyder.cases.v1", origin, action, owner, device, id, target, reason, time].joined(separator: "\n")
        return (Data(bytes.utf8), ["origin": origin, "action": action, "owner": owner, "device": device,
            "id": id, "target": target, "reason": reason, "time": time, "certificate": certificate])
    }
}
