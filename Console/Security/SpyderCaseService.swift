import Foundation

/// Shared by presentation and submission. A failed attempt stays attached to
/// its original operation ID. A closed deletion can never be resubmitted.
enum SpyderDeletionPolicy {
    static func canSubmit(_ latest: SpyderCaseLedger.Entry?, immediate: Bool) -> Bool {
        guard let latest else { return true }
        guard latest.kind == "delete" else { return false }
        guard let receipt = latest.receipt else { return true }
        return receipt.state == "declined" || (immediate && receipt.state == "reviewing")
    }

    static func validate(_ reply: SpyderCaseReceipt, action: String, immediate: Bool) throws {
        // Status may be reviewing after an interrupted request. Only a final
        // receipt is valid for the synchronous delete endpoint itself.
        if immediate && action == "delete" && (reply.kind != "delete" || reply.state != "deleted") {
            throw SpyderCaseError.invalidReceipt
        }
    }
}

#if SPYDER_MESSENGER_V2
import CryptoKit
import SpyderCore
import LocalAuthentication
import UIKit

private final class SpyderCaseTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func send(_ packet: [String:String], origin: String, kind: String, id: String?) async throws -> SpyderCaseReceipt {
        guard let url = URL(string: origin + "/v1/cases"), origin == SpyderOperator.origin,
              packet["origin"] == origin else { throw SpyderCaseError.unavailable }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(packet)
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.urlCredentialStorage = nil
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 38
        c.timeoutIntervalForResource = 42
        let session = URLSession(configuration: c, delegate: SpyderCaseTransport(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == url else { throw SpyderCaseError.failed }
        switch http.statusCode {
        case 404 where packet["action"] == "status": throw SpyderCaseError.missing
        case 409: throw SpyderCaseError.conflict
        case 429: throw SpyderCaseError.busy
        case 503: throw SpyderCaseError.unavailable
        case 200: break
        default: throw SpyderCaseError.failed
        }
        guard http.mimeType == "application/json", http.expectedContentLength <= 1024 else { throw SpyderCaseError.invalidReceipt }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 1024 else { throw SpyderCaseError.invalidReceipt }
            data.append(byte)
        }
        let receipt = try SpyderCaseReceipt.decode(data, expectedID: id, kind: kind)
        try SpyderDeletionPolicy.validate(receipt, action: packet["action"] ?? "", immediate: SpyderOperator.immediate)
        return receipt
    }
}

@MainActor enum SpyderCaseService {
    static var configured: Bool { SpyderOperator.origin != nil }
    static var host: String? { SpyderOperator.link("SpyderCaseOrigin")?.host }
    private static var inProgress = Set<String>()
    private static var now: Int64 { Int64(Date().timeIntervalSince1970) }
    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func location(_ ticket: SpyderIdentitySessionTicket) throws -> URL {
        guard let origin = SpyderOperator.origin else { throw SpyderCaseError.unavailable }
        let manager = FileManager.default
        var root = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil,
                                   create: true).appendingPathComponent("ServiceCases", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try root.setResourceValues(flags)
        return root.appendingPathComponent(hash(origin + "/" + ticket.identityID) + ".json")
    }
    private static func save(_ ledger: SpyderCaseLedger, at url: URL) throws {
        let data = try JSONEncoder().encode(ledger.validated())
        guard data.count <= 512 * 1024 else { throw SpyderCaseError.full }
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }
    static func history(_ ticket: SpyderIdentitySessionTicket) throws -> SpyderCaseLedger {
        let url = try location(ticket)
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return SpyderCaseLedger() }
        guard data.count <= 512 * 1024 else { throw SpyderCaseError.full }
        var result = try JSONDecoder().decode(SpyderCaseLedger.self, from: data).validated()
        let size = result.entries.count
        result.trim(now: now)
        if size != result.entries.count { try save(result, at: url) }
        return result
    }

    typealias Active = @MainActor () -> Bool
    static func report(ticket: SpyderIdentitySessionTicket, target: String, reason: String,
                       access: WalletAccess, active: @escaping Active) async throws -> SpyderCaseReceipt {
        try await perform(ticket, access, active, kind: "report", target: target, reason: reason)
    }
    static func delete(ticket: SpyderIdentitySessionTicket, access: WalletAccess,
                       active: @escaping Active) async throws -> SpyderCaseReceipt {
        guard SpyderOperator.deadline != nil else { throw SpyderCaseError.unavailable }
        return try await perform(ticket, access, active, kind: "delete")
    }
    static func status(_ entry: SpyderCaseLedger.Entry?, ticket: SpyderIdentitySessionTicket, access: WalletAccess,
                       active: @escaping Active) async throws -> SpyderCaseReceipt {
        try await perform(ticket, access, active, kind: entry?.kind ?? "delete",
                          lookup: entry?.id ?? SpyderCaseRequest.latestDeletion)
    }

    private static func perform(_ ticket: SpyderIdentitySessionTicket, _ access: WalletAccess,
                                _ active: @escaping Active, kind: String, target: String = "-",
                                reason: String = "-", lookup: String? = nil) async throws -> SpyderCaseReceipt {
        func valid() -> Bool {
            !Task.isCancelled && UIApplication.shared.applicationState == .active &&
                !UIScreen.main.isCaptured && access.isCurrentIdentity(ticket, active: active())
        }
        guard valid(), let origin = SpyderOperator.origin else { throw SpyderCaseError.unavailable }
        guard inProgress.insert(ticket.identityID).inserted else { throw SpyderCaseError.busy }
        defer { inProgress.remove(ticket.identityID) }
        let match = kind == "delete" ? "delete" : hash(origin + "/" + ticket.identityID + "/" + target + "/" + reason)
        let previous = try history(ticket)
        if kind == "delete", lookup == nil {
            let latest = previous.entries.first { $0.kind == "delete" }
            guard SpyderDeletionPolicy.canSubmit(latest, immediate: SpyderOperator.immediate) else {
                throw SpyderCaseError.conflict
            }
        }
        let reuse = previous.openID(kind: kind, match: match)
        let id = lookup ?? reuse ?? UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let action = lookup == nil ? kind : "status"
        let request = try SpyderCaseRequest(origin: origin, action: action, owner: ticket.identityID,
                                            id: id, target: target, reason: reason)
        let prompt: String
        switch action {
        case "delete":
            prompt = SpyderOperator.immediate
                ? sidText("Подтверди безвозвратное удаление аккаунта", "Confirm permanent account deletion", "Akkauntni butunlay o‘chirishni tasdiqlang")
                : sidText("Подтверди запрос на удаление аккаунта", "Confirm account deletion request", "Akkauntni o‘chirish so‘rovini tasdiqlang")
        case "report": prompt = sidText("Подтверди отправку жалобы", "Confirm report", "Shikoyatni tasdiqlang")
        default: prompt = sidText("Проверь статус обращения", "Check request status", "Murojaat holatini tekshiring")
        }

        // Always ask the device owner again, regardless of the app unlock
        // preference. iOS offers Face ID or Touch ID first when available.
        let context = LAContext()
        defer { context.invalidate() }
        guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: prompt) else { throw CancellationError() }
        // System authentication may transiently put the scene in .inactive.
        // Every caller cancels on background or departure from the screen.
        for _ in 0..<20 where !valid() {
            guard access.identityTicket == ticket, !UIScreen.main.isCaptured else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard valid() else { throw CancellationError() }
        let packet: [String:String]
        if action == "delete" {
            let words = try WalletVault.revealForSigning(id: ticket.rootAccountID, reason: prompt, context: context)
            packet = try PersonalIdentityStore.signAccountDeletion(request, phrase: words.joined(separator: " "))
        } else {
            packet = try PersonalIdentityStore.signDeviceCase(request, context: context)
        }
        guard valid() else { throw CancellationError() }
        if lookup == nil && reuse == nil {
            var ledger = try history(ticket)
            try ledger.reserve(kind: kind, match: match, id: id, now: now)
            try save(ledger, at: location(ticket))
        }
        guard valid() else { throw CancellationError() }
        let restoring = lookup == SpyderCaseRequest.latestDeletion
        let reply: SpyderCaseReceipt
        do {
            reply = try await SpyderCaseTransport.send(packet, origin: origin, kind: kind, id: restoring ? nil : id)
        } catch SpyderCaseError.missing {
            if let lookup, !restoring, valid() {
                var ledger = try history(ticket)
                ledger.retireMissing(id: lookup, now: now)
                try save(ledger, at: location(ticket))
            }
            throw SpyderCaseError.missing
        }
        guard valid() else { throw CancellationError() }
        var ledger = try history(ticket)
        try ledger.record(reply, restoring: restoring)
        try save(ledger, at: location(ticket))
        return reply
    }
}
#endif
