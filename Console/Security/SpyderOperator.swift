import Foundation
import CoreFoundation
#if canImport(SpyderCore)
import SpyderCore
#endif

/// The signed build supplies one complete case-service profile. An invalid
/// distribution profile cannot fall back to a pilot or a website host.
enum SpyderOperator {
    struct Profile: Sendable {
        let links: [String: URL]
        let days: Int
    }
    enum Source { case distribution, signedPilot }
    private static let pages = ["SpyderSupportURL": "support", "SpyderPrivacyURL": "privacy", "SpyderTermsURL": "terms"]
    private static let addresses = Set(pages.keys).union(["SpyderCaseOrigin"])
    private static let required = addresses.union(["SpyderDeletionDays"])
    private static let website = "https://messenger.spyder.ac"
    private static let languages = ["ru", "en", "uz"]

    private static let profile: Profile? = {
        let info = Bundle.main.infoDictionary ?? [:]
        if !required.isDisjoint(with: info.keys) {
            return parse(info.filter { required.contains($0.key) }, source: .distribution)
        }
        #if SPYDER_MESSENGER_V2
        guard let file = Bundle.main.url(forResource: "SpyderMessengerNetwork", withExtension: "json"),
              let data = try? Data(contentsOf: file), data.count <= 128 * 1024,
              let config = try? SpyderMessengerNetworkConfig.decode(data),
              config.anchor.chain_id == "spider-names-devnet-1",
              let values = try? JSONSerialization.jsonObject(with: data) as? [String:Any],
              let pilot = values["pilot_services"] as? [String:Any] else { return nil }
        return parse(pilot, source: .signedPilot)
        #else
        return nil
        #endif
    }()

    static func parse(_ fields: [String: Any], source: Source = .distribution) -> Profile? {
        guard Set(fields.keys) == required, let number = fields["SpyderDeletionDays"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              !["d", "f"].contains(String(cString: number.objCType)),
              let days = Int(number.stringValue),
              days == 0 || (source == .signedPilot && (1...30).contains(days)) else { return nil }
        var links = [String: URL]()
        for key in addresses {
            guard let raw = fields[key] as? String,
                  SpyderCaseRequest.validWebAddress(raw, originOnly: key == "SpyderCaseOrigin"),
                  let url = URL(string: raw), url.absoluteString == raw else { return nil }
            links[key] = url
        }
        return Profile(links: links, days: days)
    }

    /// Only canonical operator pages have locale variants. Custom signed URLs
    /// remain exact. Public help is available without enabling case submission.
    static func resolve(_ key: String, language: String, profile: Profile?) -> URL? {
        let signed = profile?.links[key]
        guard let page = pages[key] else { return signed }
        let base = website + "/" + page
        let localized = languages.map { website + "/" + $0 + "/" + page }
        if let signed, signed.absoluteString != base, !localized.contains(signed.absoluteString) { return signed }
        let locale = languages.contains(language) ? language : "en"
        return URL(string: website + "/" + locale + "/" + page)
    }

    static func link(_ key: String, language: String = "en") -> URL? {
        resolve(key, language: language, profile: profile)
    }
    static var origin: String? { profile?.links["SpyderCaseOrigin"]?.absoluteString }
    static var deadline: Int? { profile?.days }
    static var immediate: Bool { deadline == 0 }
}
