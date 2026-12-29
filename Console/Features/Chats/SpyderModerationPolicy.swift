import Foundation

/// A report can refer only to the verified target selected on this device.
/// Raw handles, contact notes, message excerpts and attachments are never inputs.
struct SpyderReportSubject: Equatable {
    let target: SpyderIdentityInvite
    let owner: String
    let epoch: Int

    init?(name: String, identity: String, owner: String, epoch: Int) {
        guard owner.utf8.count == 64, owner.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              !owner.allSatisfy({ $0 == "0" }), identity != owner, !identity.allSatisfy({ $0 == "0" }),
              let target = SpyderIdentityInvite(name: name, identity: identity) else { return nil }
        self.target = target
        self.owner = owner
        self.epoch = epoch
    }

    func matches(owner: String?, epoch: Int?, name: String, identity: String) -> Bool {
        self.owner == owner && self.epoch == epoch && target == SpyderIdentityInvite(name: name, identity: identity)
    }
}

/// A hidden request has no excerpt to expose to accessibility or screenshots.
/// Only a fresh user action can authorize a read for this specific request.
/// Normalize line breaks and direction overrides for this local preview alone.
enum SpyderRequestPreview {
    static func text(_ source: String) -> String {
        var result = ""
        var gap = false
        var marks = 0
        for scalar in source.unicodeScalars.prefix(1024) {
            if scalar.properties.isBidiControl || scalar.properties.isWhitespace ||
               scalar.properties.generalCategory == .control ||
               (scalar.properties.generalCategory == .format && scalar.value != 0x200C && scalar.value != 0x200D) {
                gap = !result.isEmpty
                continue
            }
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .enclosingMark, .spacingMark:
                marks += 1
                if gap || result.isEmpty || marks > 6 { continue }
            default: marks = 0
            }
            if gap { result.append(" "); gap = false }
            result.unicodeScalars.append(scalar)
        }
        return String(result.prefix(500))
    }
}
