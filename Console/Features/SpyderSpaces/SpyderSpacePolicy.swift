import Foundation

/// Web Studio v05/v07 wire vocabulary. Local drafts never imply remote ownership.
enum SpyderSpacePolicy {
    enum Failure: Error, Equatable { case invalid, conflict, limit, corrupt, unavailable, denied }
    static let maxSpaces = 32
    static let maxSections = 16
    static let maxImageBytes = 2 * 1024 * 1024
    static let spaceBytes = 16 * 1024 * 1024
    static let accountBytes = 64 * 1024 * 1024
    static let maxAssets = 64
    static let maxVersion: Int64 = 9_007_199_254_740_991
    static func text(_ s: String, max: Int) -> Bool {
        s.unicodeScalars.count <= max && s.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0) || $0.value == 10 || $0.value == 9
        }
    }
    static func present(_ s: String, max: Int) -> Bool {
        text(s, max: max) && !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    static func asciiAlphaNum(_ b: UInt8) -> Bool {
        (48...57).contains(b) || (97...122).contains(b) || (65...90).contains(b)
    }
    static func label(_ s: String) -> Bool {
        let b = Array(s.utf8)
        guard (1...63).contains(b.count), let first = b.first, let last = b.last else { return false }
        return asciiAlphaNum(first) && asciiAlphaNum(last) && !s.hasPrefix("xn--") &&
            b.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || $0 == 45 }
    }
    static func slug(_ s: String) -> Bool {
        label(s) && !["api","app","v1","oauth","admin","internal","assets"].contains(s)
    }
    static func handle(_ s: String) -> Bool {
        label(s) && !["id","ceo","www","api","app","root","network","wallet","admin","accounts","auth","login","verify","signature","cdn","assets","static","media","mail","support","help","docs","developers","store","status","go","link","card","cards","spaces","pass","messenger","rpc","chain","devnet","mainnet","explorer","dev","test","staging","preview","spyder"].contains(s)
    }
    static func objectID(_ s: String) -> Bool {
        (1...128).contains(s.utf8.count) && s.utf8.allSatisfy { asciiAlphaNum($0) || $0 == 95 || $0 == 45 }
    }
    static func assetID(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func color(_ s: String) -> Bool {
        s.utf8.count == 7 && s.hasPrefix("#") && s.utf8.dropFirst().allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }
    static func phone(_ s: String) -> Bool {
        let digits = s.utf8.dropFirst()
        return s.hasPrefix("+") && (7...15).contains(digits.count) && digits.first != 48 &&
            digits.allSatisfy { (48...57).contains($0) }
    }
    static func email(_ s: String) -> Bool {
        let parts = s.split(separator: "@", omittingEmptySubsequences: false)
        guard s.utf8.count <= 254, parts.count == 2 else { return false }
        let local = parts[0], host = parts[1]
        return (1...64).contains(local.utf8.count) && !local.hasPrefix(".") && !local.hasSuffix(".") &&
            !local.contains("..") && local.utf8.allSatisfy { asciiAlphaNum($0) || [95,43,46,45].contains($0) } &&
            host.contains(".") && host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
                (1...63).contains($0.utf8.count) && !$0.hasPrefix("-") && !$0.hasSuffix("-") &&
                    $0.utf8.allSatisfy { asciiAlphaNum($0) || $0 == 45 }
            }
    }
    static func https(_ s: String) -> Bool {
        guard s.hasPrefix("https://"), s.utf8.count <= 500, !s.contains("\\"),
              s.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0) }),
              let host = s.dropFirst(8).split(whereSeparator: { "/?#".contains($0) }).first,
              !s.dropFirst(8).hasPrefix("/"), !s.dropFirst(8).hasPrefix("?"), !s.dropFirst(8).hasPrefix("#"),
              host.contains(".") else { return false }
        return host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label($0.lowercased()) }
    }
    static func version(_ v: Int64) -> Bool { (1...maxVersion).contains(v) }
    static func next(_ v: Int64) throws -> Int64 {
        guard version(v), v < maxVersion else { throw Failure.limit }; return v + 1
    }
    static func optional(_ s: String) -> String? { s.isEmpty ? nil : s }

    /// Refuse future/unknown document fields rather than editing a reduced
    /// representation and silently deleting content created in the Web Studio.
    static func acceptsWireContent(_ raw: Any) -> Bool {
        guard let content = raw as? [String:Any],
              Set(content.keys).isSubset(of: ["title","template","bio","design","kind","role","phone","email","studio"]),
              content["title"] is String, content["template"] is String,
              !content.values.contains(where: { $0 is NSNull }) else { return false }
        if let raw = content["design"] {
            guard let design = raw as? [String:Any],
                  Set(design.keys) == Set(["profileTheme","accent","cover","corners","surface"]),
                  design.values.allSatisfy({ $0 is String }) else { return false }
        }
        if let raw = content["studio"] {
            guard let studio = raw as? [String:Any],
                  Set(studio.keys).isSubset(of: ["avatar","coverImage","backgroundImage","primaryColor","accentColor","blur","showContacts","showBio","sections"]),
                  !studio.values.contains(where: { $0 is NSNull }) else { return false }
            if let raw = studio["sections"] {
                guard let sections = raw as? [[String:Any]], sections.count <= maxSections,
                      sections.allSatisfy({ item in
                          Set(item.keys).isSubset(of: ["kind","title","description","role","url","phone","email","image"]) &&
                          item["kind"] is String && item["title"] is String && item.values.allSatisfy { $0 is String }
                      }) else { return false }
            }
        }
        return true
    }
    static func acceptsRemoteRows(_ raw: Any) -> Bool {
        guard let rows = raw as? [[String:Any]], rows.count <= 128 else { return false }
        return rows.allSatisfy { acceptsRemoteRow($0) }
    }
    static func acceptsRemoteRow(_ raw: Any) -> Bool {
        guard let row = raw as? [String:Any], let content = row["content"],
              Set(row.keys).isSubset(of: ["spaceId","title","permissions","handle","slug","isDefault","owner","version","visibility","content","publication","archived"]),
              row.keys.contains("publication"), acceptsWireContent(content) else { return false }
        if let pub = row["publication"], !(pub is NSNull) {
            guard let object = pub as? [String:Any], Set(object.keys) == Set(["version","visibility"]) else { return false }
        }
        if let archived = row["archived"], archived is NSNull { return false }
        return true
    }
    static func acceptsDraftPayload(_ raw: Any) -> Bool {
        guard let payload = raw as? [String:Any], Set(payload.keys) == Set(["version","draft"]),
              let draft = payload["draft"] as? [String:Any], Set(draft.keys) == Set(["content","visibility"]),
              let content = draft["content"] else { return false }
        return acceptsWireContent(content)
    }

    enum Kind: String, Codable, CaseIterable { case personal, business }
    enum Template: String, Codable, CaseIterable { case obsidian = "Obsidian", pure = "Pure", atmosphere = "Atmosphere", corporate = "Corporate", creator = "Creator", executive = "Executive" }
    enum Theme: String, Codable, CaseIterable { case template, light, dark, system }
    enum Accent: String, Codable, CaseIterable { case template, red, blue, violet, green, gold, mono }
    enum Cover: String, Codable, CaseIterable { case art, soft, none }
    enum Corners: String, Codable, CaseIterable { case rounded, square }
    enum Surface: String, Codable, CaseIterable { case solid, glass }
    enum Visibility: String, Codable, CaseIterable { case `private`, unlisted, `public` }
    enum SectionKind: String, Codable, CaseIterable { case text, link, person, photo, contact }
    struct Design: Codable, Equatable {
        var profileTheme: Theme = .template
        var accent: Accent = .template
        var cover: Cover = .art
        var corners: Corners = .rounded
        var surface: Surface = .solid
    }
    struct Section: Codable, Equatable {
        var kind: SectionKind = .text
        var title = ""
        var description: String? = nil
        var role: String? = nil
        var url: String? = nil
        var phone: String? = nil
        var email: String? = nil
        var image: String? = nil
        var valid: Bool {
            let contact = kind == .person || kind == .contact
            return SpyderSpacePolicy.present(title, max: 120) && SpyderSpacePolicy.text(description ?? "", max: 600) &&
                SpyderSpacePolicy.text(role ?? "", max: 80) && ((role ?? "").isEmpty || kind == .person) &&
                (kind == .link ? SpyderSpacePolicy.https(url ?? "") : (url ?? "").isEmpty) &&
                ((phone ?? "").isEmpty || (contact && SpyderSpacePolicy.phone(phone ?? ""))) &&
                ((email ?? "").isEmpty || (contact && SpyderSpacePolicy.email(email ?? ""))) &&
                (kind != .contact || !(phone ?? "").isEmpty || !(email ?? "").isEmpty) &&
                (kind != .photo || image != nil) &&
                (image.map { (kind == .photo || kind == .person) && SpyderSpacePolicy.assetID($0) } ?? true)
        }
    }
    struct Studio: Codable, Equatable {
        var avatar: String? = nil
        var coverImage: String? = nil
        var backgroundImage: String? = nil
        var primaryColor: String? = nil
        var accentColor: String? = nil
        var blur = 0
        var showContacts = true
        var showBio = true
        var sections: [Section] = []
        enum CodingKeys: String, CodingKey { case avatar, coverImage, backgroundImage, primaryColor, accentColor, blur, showContacts, showBio, sections }
        init() {}
        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            avatar = try box.decodeIfPresent(String.self, forKey: .avatar)
            coverImage = try box.decodeIfPresent(String.self, forKey: .coverImage)
            backgroundImage = try box.decodeIfPresent(String.self, forKey: .backgroundImage)
            primaryColor = try box.decodeIfPresent(String.self, forKey: .primaryColor)
            accentColor = try box.decodeIfPresent(String.self, forKey: .accentColor)
            blur = try box.decodeIfPresent(Int.self, forKey: .blur) ?? 0
            showContacts = try box.decodeIfPresent(Bool.self, forKey: .showContacts) ?? true
            showBio = try box.decodeIfPresent(Bool.self, forKey: .showBio) ?? true
            sections = try box.decodeIfPresent([Section].self, forKey: .sections) ?? []
        }
        var assets: Set<String> {
            Set(([avatar,coverImage,backgroundImage] + sections.map(\.image)).compactMap { $0 })
        }
        var valid: Bool {
            (0...24).contains(blur) && sections.count <= SpyderSpacePolicy.maxSections && sections.allSatisfy(\.valid) &&
                (primaryColor.map(SpyderSpacePolicy.color) ?? true) && (accentColor.map(SpyderSpacePolicy.color) ?? true) && assets.allSatisfy(SpyderSpacePolicy.assetID)
        }
        mutating func remap(_ map: [String:String]) throws {
            func replace(_ value: String?) throws -> String? {
                guard let value else { return nil }
                guard let new = map[value] else { throw SpyderSpacePolicy.Failure.invalid }; return new
            }
            avatar = try replace(avatar); coverImage = try replace(coverImage); backgroundImage = try replace(backgroundImage)
            for index in sections.indices { sections[index].image = try replace(sections[index].image) }
        }
    }
    struct Content: Codable, Equatable {
        var title = ""
        var template: Template = .pure
        var bio: String? = nil
        var design: Design? = nil
        var kind: Kind? = .personal
        var role: String? = nil
        var phone: String? = nil
        var email: String? = nil
        var studio: Studio? = nil
        var assets: Set<String> { studio?.assets ?? [] }
        var valid: Bool {
            SpyderSpacePolicy.present(title, max: 120) && SpyderSpacePolicy.text(bio ?? "", max: 1000) &&
                (role.map { SpyderSpacePolicy.present($0, max: 80) && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) &&
                    $0.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) } } ?? true) &&
                (phone.map(SpyderSpacePolicy.phone) ?? true) && (email.map(SpyderSpacePolicy.email) ?? true) &&
                (studio?.valid ?? true)
        }
        /// Same top-level privacy projection as Web; employee/contact sections
        /// are deliberate public sections and are NOT governed by showContacts.
        var publicProjection: Self {
            var result = self
            if design?.cover == Cover.none { result.studio?.coverImage = nil }
            if studio?.showContacts == false { result.phone = nil; result.email = nil }
            if studio?.showBio == false { result.bio = nil }
            return result
        }
        /// Initial private server draft; photos are separately uploaded under a
        /// real space ID and rewritten before saving the complete document.
        var uploadPlaceholder: Self {
            Content(title: title, template: template, kind: kind)
        }
    }
    struct Draft: Codable, Equatable {
        var content: Content
        var visibility: Visibility = .private
        var valid: Bool { content.valid }
    }
    struct Local: Codable, Equatable, Identifiable {
        var id: UUID = UUID()
        let slug: String
        var version: Int64 = 1
        var archived = false
        var draft: Draft
        var valid: Bool { SpyderSpacePolicy.slug(slug) && SpyderSpacePolicy.version(version) && draft.valid }
    }
    struct Publication: Codable, Equatable {
        let version: Int64
        let visibility: Visibility
        var valid: Bool { SpyderSpacePolicy.version(version) }
    }
    struct Remote: Codable, Equatable, Identifiable {
        let spaceId: String
        let title: String
        let permissions: [String]
        let handle: String
        let slug: String
        let isDefault: Bool
        let owner: Bool
        let version: Int64
        let visibility: Visibility
        let content: Content
        let publication: Publication?
        let archived: Bool?
        var id: String { spaceId }
        var draft: Draft { Draft(content: content, visibility: visibility) }
        var canEdit: Bool { archived != true && permissions.contains("edit") }
        var canPublish: Bool { archived != true && permissions.contains("publish") }
        var valid: Bool {
            SpyderSpacePolicy.objectID(spaceId) && SpyderSpacePolicy.handle(handle) && SpyderSpacePolicy.slug(slug) &&
                SpyderSpacePolicy.version(version) && title == content.title && content.valid &&
                (owner == (archived != nil)) && !(isDefault && archived == true) &&
                Set(permissions).count == permissions.count && permissions.contains("readDraft") &&
                Set(permissions).isSubset(of: ["readDraft","edit","publish"]) &&
                (publication.map { $0.valid && $0.version <= version && archived != true } ?? true)
        }
        var publicURL: URL? {
            guard valid, let publication, publication.valid, publication.visibility != .private else { return nil }
            let path = "/@" + handle + (isDefault && publication.visibility == .public ? "" : "/" + slug)
            return URL(string: "https://id.spyder.ac" + path)
        }
    }
    struct Member: Codable, Equatable, Identifiable {
        let handle: String
        let permissions: [String]
        var id: String { handle }
        var valid: Bool {
            SpyderSpacePolicy.handle(handle) && Set(permissions).count == permissions.count &&
                permissions.contains("readDraft") && Set(permissions).isSubset(of: ["readDraft","edit","publish"])
        }
    }
}
