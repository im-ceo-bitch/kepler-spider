#if SPYDER_MESSENGER_V2
import Foundation
import SwiftUI
import SpyderCore

private final class SpacesNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// Proposed native gateway: the same versioned Web Studio DTOs, with a
/// verified device bearer rather than legacy browser credentials/cookies.
@MainActor final class SpyderSpacesService: ObservableObject {
    typealias P = SpyderSpacePolicy
    static var enabled: Bool {
        SpyderUniversalAuthConfiguration.nativeDeviceEnabled &&
            Bundle.main.object(forInfoDictionaryKey: "SpyderReviewedNativeSpaces") as? Bool == true
    }
    @Published private(set) var connected = false
    @Published private(set) var connecting = false
    @Published private(set) var notice = ""
    private let coordinator = SpyderUniversalIdentityCoordinator()
    private var grant: SpyderNativeServiceGrant?
    private var authClient: SpyderUniversalAuthTransport?
    private var session: URLSession?
    private let redirects = SpacesNoRedirects()
    private var expiry: Task<Void,Never>?
    private var authJob: Task<Void,Never>?
    private var generation = UUID()
    private var currentTicket: SpyderIdentitySessionTicket?
    private weak var wallet: WalletAccess?
    private var foreground: ScenePhase = .inactive
    private var requests = 0

    func clear() {
        generation = UUID(); expiry?.cancel(); expiry = nil; authJob?.cancel(); authJob = nil
        authClient?.cancel(); authClient = nil; session?.invalidateAndCancel(); session = nil
        coordinator.cancel(); grant = nil; currentTicket = nil; wallet = nil
        requests = 0; connected = false; connecting = false
    }
    func updatePhase(_ value: ScenePhase) { foreground = value; if value == .background { clear() } }
    func connect(wallet: WalletAccess) {
        guard Self.enabled, !connecting, !connected, foreground == .active, let ticket = wallet.identityTicket else { return }
        clear(); notice = ""; connecting = true; currentTicket = ticket
        self.wallet = wallet
        let token = generation, auth = SpyderUniversalAuthTransport(); authClient = auth
        authJob = Task { @MainActor [weak self] in
            guard let self else { return }
            let current = { self.generation == token && !Task.isCancelled && self.foreground != .background && wallet.isCurrentIdentity(ticket,active:true) }
            do {
                let request = try await coordinator.begin(wallet: wallet, active: current)
                guard current() else { throw P.Failure.denied }
                let challenge = try await auth.challenge(request)
                let signed = try await coordinator.approve(challenge, wallet: wallet, active: current)
                guard current() else { throw P.Failure.denied }
                let response = try await auth.exchange(signed.proof)
                guard current() else { throw P.Failure.denied }
                try response.validateToken()
                try coordinator.acceptSession(response.session, wallet: wallet, active: current())
                guard coordinator.permitsServiceScope("spaces.read",wallet:wallet,active:current()) else { throw P.Failure.denied }
                let now = try UniversalDeviceLoginChallenge.nowMS()
                guard response.session.expires_ms > now else { throw P.Failure.denied }
                let config = URLSessionConfiguration.ephemeral
                config.httpCookieStorage = nil; config.httpShouldSetCookies = false
                config.urlCredentialStorage = nil; config.urlCache = nil; config.requestCachePolicy = .reloadIgnoringLocalCacheData
                config.timeoutIntervalForRequest = 15; config.timeoutIntervalForResource = 45
                session = URLSession(configuration:config)
                grant = response; connected = true; connecting = false; authJob = nil
                let delay = response.session.expires_ms - now
                expiry = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for:.milliseconds(Int64(delay))) } catch { return }
                    guard let self, self.generation == token else { return }
                    self.clear()
                    self.notice = sidText("Сеанс истёк. Подключись снова.", "Session expired. Reconnect.", "Seans tugadi. Qayta ulaning.")
                }
            } catch {
                guard generation == token else { return }
                clear()
                notice = sidText("Не удалось подтвердить сетевой сеанс.", "Could not verify the web session.", "Veb-seansni tasdiqlab bo‘lmadi.")
            }
        }
    }
    func disconnect() {
        let token = grant?.access_token
        clear()
        guard let token else { return }
        let attempt = generation, auth = SpyderUniversalAuthTransport(); authClient = auth
        connecting = true
        authJob = Task { @MainActor [weak self] in
            do {
                try await auth.logout(token:token)
                guard let self, self.generation == attempt else { return }
                self.clear(); self.notice = sidText("Сеанс завершён.", "Session ended.", "Seans yakunlandi.")
            } catch {
                guard let self, self.generation == attempt else { return }
                self.clear(); self.notice = sidText("Сеанс закрыт локально; отзыв на сервере не подтверждён.", "Session cleared locally; server revocation not confirmed.", "Seans mahalliy yopildi; serverda bekor qilish tasdiqlanmadi.")
            }
        }
    }
    private func permits(_ scope: String) -> Bool {
        guard Self.enabled, let wallet, let ticket = currentTicket,
              connected, foreground == .active, wallet.isCurrentIdentity(ticket,active:true) else { return false }
        return coordinator.permitsServiceScope(scope,wallet:wallet,active:true)
    }
    var writable: Bool { permits("spaces.write") }
    private func requireID(_ id: String) throws -> String {
        guard P.objectID(id) else { throw P.Failure.invalid }; return id
    }
    private func requireHandle(_ id: String) throws -> String {
        guard P.handle(id) else { throw P.Failure.invalid }; return id
    }
    private struct Payload: Decodable { let version: Int64; let draft: P.Draft }
    private struct VersionInput: Encodable { let expectedVersion: Int64 }
    private struct CreateInput: Encodable { let slug: String; let content: P.Content }
    private struct GrantInput: Encodable { let edit: Bool; let publish: Bool }
    private struct AssetIssue: Decodable { let id: String; let contentType: String; let stagedFor: Int }
    private struct Reply { let data: Data; let etag: String? }
    private func send(_ method: String, _ path: String, body: Data? = nil, type: String = "application/json",
                      accepted: Int = 200, match: Int64? = nil, image: Bool = false) async throws -> Reply {
        let scope = method == "GET" ? "spaces.read" : "spaces.write"
        guard permits(scope), let grant, let session,
              let url = URL(string:SpyderBrowserAuthPolicy.origin + "/api/v1/identity/spaces" + path),
              (body?.count ?? 0) <= (type == "application/octet-stream" ? P.maxImageBytes : 131_072),
              requests < 2 else { throw P.Failure.denied }
        let attempt = generation; requests += 1
        defer { if generation == attempt { requests -= 1 } }
        let current = { self.generation == attempt && !Task.isCancelled && self.permits(scope) }
        var request = URLRequest(url:url); request.httpMethod = method
        request.setValue("Bearer " + grant.access_token,forHTTPHeaderField:"Authorization")
        request.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        request.setValue(image ? "image/jpeg" : "application/json",forHTTPHeaderField:"Accept")
        request.setValue(grant.session.session_id,forHTTPHeaderField:"X-Spyder-Session-ID")
        if let match { guard P.version(match) else { throw P.Failure.invalid }; request.setValue("\"v\(match)\"",forHTTPHeaderField:"If-Match") }
        if let body { request.httpBody = body; request.setValue(type,forHTTPHeaderField:"Content-Type") }
        let (stream,raw) = try await session.bytes(for:request,delegate:redirects)
        guard current(), let response = raw as? HTTPURLResponse, response.url == url else { throw P.Failure.denied }
        if response.statusCode == 401 { clear(); throw P.Failure.denied }
        if response.statusCode == 403 { throw P.Failure.denied }
        if [409,412,428].contains(response.statusCode) { throw P.Failure.conflict }
        if [413,429].contains(response.statusCode) { throw P.Failure.limit }
        guard response.statusCode == accepted,
              response.value(forHTTPHeaderField:"X-Spyder-Session-ID") == grant.session.session_id,
              response.value(forHTTPHeaderField:"X-Spyder-Identity-ID") == grant.session.account.identity_id,
              response.value(forHTTPHeaderField:"Cache-Control")?.lowercased().split(separator:",").contains(where:{$0.trimmingCharacters(in:.whitespaces) == "no-store"}) == true else { throw P.Failure.unavailable }
        if accepted == 204 { return Reply(data:Data(),etag:nil) }
        let limit = image ? P.maxImageBytes : 4 * 1024 * 1024
        guard response.mimeType == (image ? "image/jpeg" : "application/json"), response.expectedContentLength <= Int64(limit) else { throw P.Failure.invalid }
        var data = Data()
        for try await byte in stream {
            try Task.checkCancellation()
            guard data.count < limit else { throw P.Failure.limit }
            data.append(byte)
        }
        guard current() else { throw P.Failure.denied }
        return Reply(data:data,etag:response.value(forHTTPHeaderField:"ETag"))
    }
    private func json<T:Decodable>(_ type:T.Type, _ reply:Reply) throws -> T { try JSONDecoder().decode(type,from:reply.data) }
    func list() async throws -> [P.Remote] {
        let data = try await send("GET","")
        guard P.acceptsRemoteRows(try JSONSerialization.jsonObject(with:data.data)) else { throw P.Failure.invalid }
        let rows = try json([P.Remote].self,data)
        guard rows.count <= 128, rows.allSatisfy(\.valid), Set(rows.map(\.spaceId)).count == rows.count else { throw P.Failure.invalid }
        return rows
    }
    func create(slug:String, content:P.Content) async throws -> P.Remote {
        guard P.slug(slug), content.valid, content.assets.isEmpty else { throw P.Failure.invalid }
        let reply = try await send("POST","",body:JSONEncoder().encode(CreateInput(slug:slug,content:content)),accepted:201)
        guard P.acceptsRemoteRow(try JSONSerialization.jsonObject(with:reply.data)) else { throw P.Failure.invalid }
        let row = try json(P.Remote.self,reply)
        guard row.valid, row.owner, row.canEdit, row.slug == slug, row.content == content,
              row.visibility == .private, row.publication == nil else { throw P.Failure.invalid }
        return row
    }
    func loadAssets(_ row:P.Remote) async throws -> [String:Data] {
        guard row.valid, row.archived != true else { throw P.Failure.denied }
        var assets:[String:Data] = [:]; var size = 0
        for token in row.content.assets.sorted() {
            guard P.assetID(token) else { throw P.Failure.invalid }
            let reply = try await send("GET","/\(requireID(row.spaceId))/assets/\(token)",image:true)
            guard SpyderSpaceImage.isJPEG(reply.data) else { throw P.Failure.invalid }
            size += reply.data.count; guard size <= P.spaceBytes else { throw P.Failure.limit }
            assets[token] = reply.data
        }
        return assets
    }
    func save(_ row:P.Remote, draft:P.Draft, staged:[String:Data]) async throws -> P.Remote {
        guard row.valid, row.canEdit, draft.valid, writable, row.canPublish || draft.visibility == row.visibility else { throw P.Failure.denied }
        // The final If-Match still protects against changes during uploads.
        // Check the actual draft first so a known stale edit uploads nothing.
        let baseline = try await send("GET","/\(requireID(row.spaceId))/draft")
        guard P.acceptsDraftPayload(try JSONSerialization.jsonObject(with:baseline.data)) else { throw P.Failure.invalid }
        let original = try json(Payload.self,baseline)
        guard original.version == row.version, original.draft == row.draft, baseline.etag == "\"v\(row.version)\"" else { throw P.Failure.conflict }
        var content = draft.content
        let needed = content.assets
        var mapping:[String:String] = [:]; var bytes = 0
        for asset in needed.sorted() {
            if let data = staged[asset] {
                guard SpyderSpaceImage.token(data) == asset, SpyderSpaceImage.isJPEG(data) else { throw P.Failure.invalid }
                bytes += data.count; guard bytes <= P.spaceBytes else { throw P.Failure.limit }
                let reply = try await send("POST","/\(requireID(row.spaceId))/assets",body:data,type:"application/octet-stream",accepted:201)
                let issue = try json(AssetIssue.self,reply)
                guard P.assetID(issue.id), issue.contentType == "image/jpeg", issue.stagedFor == 86400 else { throw P.Failure.invalid }
                mapping[asset] = issue.id
            } else {
                guard row.content.assets.contains(asset) else { throw P.Failure.invalid }
                mapping[asset] = asset
            }
        }
        try content.studio?.remap(mapping)
        let transformed = P.Draft(content:content,visibility:draft.visibility)
        let reply = try await send("PUT","/\(requireID(row.spaceId))/draft",body:JSONEncoder().encode(transformed),match:row.version)
        guard P.acceptsDraftPayload(try JSONSerialization.jsonObject(with:reply.data)) else { throw P.Failure.invalid }
        let result = try json(Payload.self,reply)
        let nextVersion = try P.next(row.version)
        guard result.draft == transformed, P.version(result.version),
              result.version == row.version || result.version == nextVersion,
              reply.etag == "\"v\(result.version)\"" else { throw P.Failure.invalid }
        // Refresh follows the successful write. Never manufacture publication metadata.
        let rows = try await list()
        guard let saved = rows.first(where:{$0.id == row.id}), saved.version == result.version, saved.draft == result.draft else { throw P.Failure.conflict }
        return saved
    }
    /// Explicit user-initiated new private space, not an implicit overwrite or publish.
    func importDraft(_ local:P.Local, assets:[String:Data]) async throws -> P.Remote {
        guard local.valid, !local.archived, Set(assets.keys) == local.draft.content.assets else { throw P.Failure.invalid }
        let created = try await create(slug:local.slug,content:local.draft.content.uploadPlaceholder)
        return try await save(created,draft:.init(content:local.draft.content,visibility:.private),staged:assets)
    }
    enum Operation: String { case publish, unpublish, archive, restore }
    func mutate(_ row:P.Remote, operation:Operation) async throws {
        guard row.valid, writable else { throw P.Failure.denied }
        switch operation {
        case .publish,.unpublish: guard row.canPublish else { throw P.Failure.denied }
        case .archive: guard row.owner,!row.isDefault,row.archived == false else { throw P.Failure.denied }
        case .restore: guard row.owner,!row.isDefault,row.archived == true else { throw P.Failure.denied }
        }
        let result = try await send("POST","/\(requireID(row.spaceId))/\(operation.rawValue)",body:JSONEncoder().encode(VersionInput(expectedVersion:row.version)),accepted:operation == .publish ? 200 : 204)
        if operation == .publish {
            let publication = try json(P.Publication.self,result)
            guard publication.valid, publication.version == row.version, publication.visibility == row.visibility else { throw P.Failure.invalid }
        }
    }
    func members(_ row:P.Remote) async throws -> [P.Member] {
        guard row.valid,row.owner,row.archived != true else { throw P.Failure.denied }
        let reply = try await send("GET","/\(requireID(row.spaceId))/members")
        let members = try json([P.Member].self,reply)
        guard members.count <= 64, members.allSatisfy(\.valid), Set(members.map(\.handle)).count == members.count else { throw P.Failure.invalid }
        return members
    }
    func grantMember(_ row:P.Remote, handle:String, edit:Bool, publish:Bool) async throws {
        guard row.valid,row.owner,row.archived != true,handle != row.handle else { throw P.Failure.denied }
        let reply = try await send("PUT","/\(requireID(row.spaceId))/members/\(requireHandle(handle))",body:JSONEncoder().encode(GrantInput(edit:edit,publish:publish)))
        let member = try json(P.Member.self,reply)
        guard member.valid,member.handle == handle,member.permissions.contains("edit") == edit,member.permissions.contains("publish") == publish else { throw P.Failure.invalid }
    }
    func revokeMember(_ row:P.Remote, handle:String) async throws {
        guard row.valid,row.owner,row.archived != true,handle != row.handle else { throw P.Failure.denied }
        _ = try await send("DELETE","/\(requireID(row.spaceId))/members/\(requireHandle(handle))",accepted:204)
    }
    // Card operations extend the existing reviewed native gateway. They use
    // spaces scopes AND server-side owner ACL, never legacy Web cookies.
    static var cardsEnabled: Bool {
        enabled && Bundle.main.object(forInfoDictionaryKey:"SpyderReviewedNativeCards") as? Bool == true
    }
    private struct CardCreateInput: Encodable { let label: String }
    func cardLinks(_ row:P.Remote) async throws -> [SpyderCardPolicy.Link] {
        guard Self.cardsEnabled,row.valid,row.owner else { throw P.Failure.denied }
        let reply=try await send("GET","/\(requireID(row.spaceId))/cards")
        guard let raw=try JSONSerialization.jsonObject(with:reply.data) as? [Any],
              raw.allSatisfy(SpyderCardPolicy.acceptsWireLink) else{throw P.Failure.invalid}
        let links=try json([SpyderCardPolicy.Link].self,reply)
        guard SpyderCardPolicy.validLinks(links) else { throw P.Failure.invalid }
        return links
    }
    func issueCard(_ row:P.Remote,label:String) async throws -> SpyderCardPolicy.Link {
        guard Self.cardsEnabled,row.valid,row.owner,writable,row.archived != true,
              let publication=row.publication,publication.visibility != .private,
              let label=SpyderCardPolicy.label(label) else { throw P.Failure.denied }
        let previous=try await cardLinks(row)
        guard SpyderCardPolicy.mayIssue(previous) else { throw P.Failure.limit }
        let reply=try await send("POST","/\(requireID(row.spaceId))/cards",body:JSONEncoder().encode(CardCreateInput(label:label)),accepted:201)
        guard SpyderCardPolicy.acceptsWireLink(try JSONSerialization.jsonObject(with:reply.data)) else{throw P.Failure.invalid}
        let link=try json(SpyderCardPolicy.Link.self,reply)
        guard link.valid,!link.revoked,link.label==label,!previous.contains(where:{$0.id==link.id}) else { throw P.Failure.invalid }
        return link
    }
    func revokeCard(_ row:P.Remote,link:SpyderCardPolicy.Link) async throws {
        guard Self.cardsEnabled,row.valid,row.owner,writable,link.valid,!link.revoked else { throw P.Failure.denied }
        let links=try await cardLinks(row)
        guard links.contains(link) else { throw P.Failure.conflict }
        _ = try await send("DELETE","/\(requireID(row.spaceId))/cards/\(link.id)",accepted:204)
    }

}
#endif
