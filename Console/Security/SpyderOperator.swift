import Foundation
import CoreFoundation
#if canImport(SpyderCore)
import SpyderCore
#endif

/// One complete, build-time operator profile. Info.plist takes precedence.
/// An invalid or partial distribution profile cannot fall back to a pilot.
/// The latter is allowed only in a signed bundle with the current devnet pin.
enum SpyderOperator {
    struct Profile: Sendable {
        let links: [String: URL]
        let days: Int
    }
    private static let addresses: Set<String> = ["SpyderSupportURL", "SpyderPrivacyURL", "SpyderTermsURL", "SpyderCaseOrigin"]
    private static let required = addresses.union(["SpyderDeletionDays"])
    private static let profile: Profile? = {
        let info = Bundle.main.infoDictionary ?? [:]
        if !required.isDisjoint(with: info.keys) {
            return parse(info.filter { required.contains($0.key) })
        }
        #if SPYDER_MESSENGER_V2
        guard let file = Bundle.main.url(forResource: "SpyderMessengerNetwork", withExtension: "json"),
              let data = try? Data(contentsOf: file), data.count <= 128 * 1024,
              let config = try? SpyderMessengerNetworkConfig.decode(data),
              config.anchor.chain_id == "spider-names-devnet-1",
              let values = try? JSONSerialization.jsonObject(with: data) as? [String:Any],
              let pilot = values["pilot_services"] as? [String:Any] else { return nil }
        return parse(pilot)
        #else
        return nil
        #endif
    }()
    static func parse(_ fields: [String: Any]) -> Profile? {
        guard Set(fields.keys) == required, let number = fields["SpyderDeletionDays"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              let days = Int(number.stringValue), (1...30).contains(days) else { return nil }
        var links = [String: URL]()
        for key in addresses {
            guard let raw = fields[key] as? String,
                  SpyderCaseRequest.validWebAddress(raw, originOnly: key == "SpyderCaseOrigin"),
                  let url = URL(string: raw), url.absoluteString == raw else { return nil }
            links[key] = url
        }
        return Profile(links: links, days: days)
    }
    static func link(_ key: String) -> URL? { profile?.links[key] }
    static var origin: String? { link("SpyderCaseOrigin")?.absoluteString }
    static var deadline: Int? { profile?.days }
}
