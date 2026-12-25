import Foundation

/// Shared Web v07 Card vocabulary. URL payloads can only be formed from a
/// validated published space or a server-issued physical link; never a draft.
enum SpyderCardPolicy {
    typealias Space = SpyderSpacePolicy
    enum Failure: Error, Equatable { case invalid, unpublished, changed, unavailable, limit, encoding }
    static let origin = "https://id.spyder.ac"
    static let maxActive = 10
    static let maxTotal = 64
    static func cardID(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func label(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.unicodeScalars.count <= 60,
              value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return trimmed
    }
    struct Link: Codable, Equatable, Identifiable {
        let id: String
        let label: String
        let createdAt: Int64
        let revoked: Bool
        var valid: Bool { SpyderCardPolicy.cardID(id) && SpyderCardPolicy.label(label) == label && createdAt > 0 && createdAt <= Space.maxVersion }
    }
    static func acceptsWireLink(_ raw:Any)->Bool {
        guard let object=raw as? [String:Any] else{return false}
        return Set(object.keys)==Set(["id","label","createdAt","revoked"])
    }
    static func validLinks(_ rows: [Link]) -> Bool {
        rows.count <= maxTotal && rows.allSatisfy(\.valid) && Set(rows.map(\.id)).count == rows.count &&
            rows.filter { !$0.revoked }.count <= maxActive
    }
    static func mayIssue(_ rows: [Link]) -> Bool {
        validLinks(rows) && rows.count < maxTotal && rows.filter { !$0.revoked }.count < maxActive
    }
    struct Publication: Codable, Equatable {
        let handle: String
        let space: String
        let content: Space.Content
        var valid: Bool {
            Space.handle(handle) && Space.slug(space) && content.valid && content.publicProjection == content
        }
        var cardAssets: Set<String> {
            let studio = content.studio
            return Set(([studio?.avatar] + (studio?.sections.filter { $0.kind == .person }.map(\.image) ?? [])).compactMap { $0 })
        }
    }
    /// Output cannot contain an arbitrary URL, credential, query or fragment.
    struct Target: Equatable {
        let url: URL
        let physical: Bool
        private init(_ url: URL, physical: Bool) { self.url = url; self.physical = physical }
        static func profile(_ publication: Publication) -> Self? {
            guard publication.valid,
                  let url = URL(string:SpyderCardPolicy.origin + "/@" + publication.handle + "/" + publication.space) else { return nil }
            return Self(url,physical:false)
        }
        static func card(_ publication: Publication, link: Link) -> Self? {
            guard publication.valid,link.valid,!link.revoked,let url = URL(string:SpyderCardPolicy.origin + "/c/" + link.id) else { return nil }
            return Self(url,physical:true)
        }
    }
    /// Standard NFC Forum well-known URI record, a single short record. File
    /// is an NDEF message, not a raw tag-memory dump and not chip authentication.
    static func ndef(_ target: Target) throws -> Data {
        guard target.physical else { throw Failure.invalid }
        let absolute = target.url.absoluteString
        guard absolute.hasPrefix("https://"), absolute.utf8.allSatisfy({$0 < 128}) else { throw Failure.invalid }
        let body = Array(absolute.dropFirst(8).utf8)
        guard body.count + 1 <= 255 else { throw Failure.limit }
        return Data([0xd1,0x01,UInt8(body.count+1),0x55,0x04] + body)
    }

    enum Theme: String, CaseIterable, Codable {
        case site = "site", obsidian = "Obsidian", pure = "Pure", atmosphere = "Atmosphere", corporate = "Corporate", creator = "Creator", executive = "Executive"
        func template(for content: Space.Content) -> Space.Template { Space.Template(rawValue:rawValue) ?? content.template }
    }
    enum Paper: String, CaseIterable, Codable {
        case nfc, classic, euro
        var widthMM: Double { switch self { case .nfc:return 85.60;case .classic:return 90;case .euro:return 85 } }
        var heightMM: Double { switch self { case .nfc:return 53.98;case .classic:return 50;case .euro:return 55 } }
        var bleedMM: Double { 3 }
        var dpi: Double { 300 }
        var pixelWidth: Int { Int(((widthMM+2*bleedMM)*dpi/25.4).rounded()) }
        var pixelHeight: Int { Int(((heightMM+2*bleedMM)*dpi/25.4).rounded()) }
    }
    enum Social: String, CaseIterable, Codable {
        case story, portrait, square, wide
        var width: Int { self == .wide ? 1200 : 1080 }
        var height: Int {
            switch self { case .story:return 1920;case .portrait:return 1350;case .square:return 1080;case .wide:return 630 }
        }
    }
    struct Person: Equatable {
        let name: String
        let role: String?
        let organization: String?
        let phone: String?
        let email: String?
        let photo: String?
    }
    struct Options: Equatable {
        var theme: Theme = .site
        var paper: Paper = .nfc
        var social: Social = .story
        var personIndex: Int? = nil
        var contacts = true
        var systemDark = false
    }
    /// Index points to the real person section, not a guessed identity.
    static func person(_ source: Space.Content, options: Options) throws -> Person {
        let content = source.publicProjection
        guard content.valid else { throw Failure.invalid }
        if let index = options.personIndex {
            let sections = content.studio?.sections ?? []
            guard content.kind == .business, sections.indices.contains(index), sections[index].kind == .person else { throw Failure.invalid }
            let employee = sections[index]
            return Person(name:employee.title,role:Space.optional(employee.role ?? ""),organization:content.title,
                          phone:options.contacts ? Space.optional(employee.phone ?? "") : nil,
                          email:options.contacts ? Space.optional(employee.email ?? "") : nil,photo:employee.image)
        }
        return Person(name:content.title,role:content.role,organization:nil,
                      phone:options.contacts ? content.phone : nil,email:options.contacts ? content.email : nil,photo:content.studio?.avatar)
    }
    /// vCard 3.0 TEXT escaping, CRLF and UTF-8 safe 75-octet line folding.
    /// No contact permission, Keychain or address-book enumeration.
    static func vcard(_ person: Person, target: Target?) throws -> Data {
        guard Space.present(person.name,max:120),
              (person.role.map { Space.text($0,max:80) } ?? true),
              (person.organization.map { Space.present($0,max:120) } ?? true),
              (person.phone.map(Space.phone) ?? true),(person.email.map(Space.email) ?? true) else { throw Failure.invalid }
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of:"\\",with:"\\\\")
                .replacingOccurrences(of:"\t",with:" ")
                .replacingOccurrences(of:"\r\n",with:"\n")
                .replacingOccurrences(of:"\r",with:"\n")
                .replacingOccurrences(of:"\n",with:"\\n")
                .replacingOccurrences(of:";",with:"\\;")
                .replacingOccurrences(of:",",with:"\\,")
        }
        func fold(_ line: String) -> String {
            var chunks:[String] = [], current = "", length = 0
            for scalar in line.unicodeScalars {
                let text = String(scalar), count = text.utf8.count
                if length + count > 75 { chunks.append(current);current = " ";length = 1 }
                current += text;length += count
            }
            chunks.append(current)
            return chunks.joined(separator:"\r\n")
        }
        var lines = ["BEGIN:VCARD","VERSION:3.0","FN:"+escape(person.name),"N:"+escape(person.name)+";;;;"]
        if let role=person.role { lines.append("TITLE:"+escape(role)) }
        if let org=person.organization { lines.append("ORG:"+escape(org)) }
        if let phone=person.phone { lines.append("TEL;TYPE=VOICE:"+phone) }
        if let email=person.email { lines.append("EMAIL;TYPE=INTERNET:"+escape(email)) }
        if let target { lines.append("URL:"+target.url.absoluteString) }
        lines.append("END:VCARD")
        return Data((lines.map(fold).joined(separator:"\r\n")+"\r\n").utf8)
    }

    /// Exact two-page RGB raster PDF. The caller renders JPEG at the given
    /// dimensions. Explicit bleed and trim boxes follow Web Card 06.
    static func printPDF(paper: Paper, front: Data, back: Data) throws -> Data {
        for jpeg in [front,back] {
            guard (4...8_000_000).contains(jpeg.count), jpeg.starts(with:[0xff,0xd8]),
                  jpeg.suffix(2).elementsEqual([0xff,0xd9]) else { throw Failure.invalid }
        }
        func pts(_ mm:Double)->String { String(format:"%.4f",locale:Locale(identifier:"en_US_POSIX"),mm*72/25.4) }
        let width = pts(paper.widthMM+6),height=pts(paper.heightMM+6)
        let media="[0 0 "+width+" "+height+"]"
        let trim="["+pts(3)+" "+pts(3)+" "+pts(paper.widthMM+3)+" "+pts(paper.heightMM+3)+"]"
        var data=Data("%PDF-1.4\n".utf8);data.append(contentsOf:[37,226,227,207,211,10])
        var offsets=Array(repeating:0,count:9)
        func append(_ text:String) { data.append(contentsOf:text.utf8) }
        func object(_ number:Int,_ body:String,_ raw:Data?=nil) {
            offsets[number]=data.count;append("\(number) 0 obj\n"+body)
            if let raw { append("\nstream\n");data.append(raw);append("\nendstream") }
            append("\nendobj\n")
        }
        object(1,"<< /Type /Catalog /Pages 2 0 R >>")
        object(2,"<< /Type /Pages /Count 2 /Kids [3 0 R 6 0 R] >>")
        for (page,jpeg) in [(3,front),(6,back)] {
            object(page,"<< /Type /Page /Parent 2 0 R /MediaBox "+media+" /BleedBox "+media+" /TrimBox "+trim+" /Resources << /XObject << /Im0 \(page+1) 0 R >> >> /Contents \(page+2) 0 R >>")
            object(page+1,"<< /Type /XObject /Subtype /Image /Width \(paper.pixelWidth) /Height \(paper.pixelHeight) /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length \(jpeg.count) >>",jpeg)
            let commands=Data(("q\n"+width+" 0 0 "+height+" 0 0 cm\n/Im0 Do\nQ\n").utf8)
            object(page+2,"<< /Length \(commands.count) >>",commands)
        }
        let xref=data.count
        append("xref\n0 9\n0000000000 65535 f \n")
        for offset in offsets.dropFirst() { append(String(format:"%010d",offset)+" 00000 n \n") }
        append("trailer\n<< /Size 9 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n")
        return data
    }
}
