import Foundation

@main struct SpacesBlock04Driver {
    typealias P = SpyderSpacePolicy
    static func main() throws {
        let fixture = try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
        let source = try JSONSerialization.jsonObject(with:fixture)
        precondition(P.acceptsWireContent(source))
        let value = try JSONDecoder().decode(P.Content.self,from:fixture)
        precondition(value.valid && value.assets.count == 5 && value.kind == .business)
        let encoded = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(P.Content.self,from:encoded)
        precondition(decoded == value)
        let projected = value.publicProjection
        precondition(projected.bio == nil && projected.phone == nil && projected.email == nil)
        precondition(projected.studio?.coverImage == nil && projected.assets.count == 4)
        precondition(projected.studio?.sections[1].phone == "+998901111111")
        precondition(value.phone == "+998901234567" && value.studio?.coverImage != nil)
        precondition(value.uploadPlaceholder.assets.isEmpty && value.uploadPlaceholder.valid)
        var mapping:[String:String] = [:]
        for (index,key) in value.assets.sorted().enumerated() { mapping[key] = String(repeating:String(index+1),count:64) }
        var studio = value.studio!
        try studio.remap(mapping)
        precondition(studio.assets == Set(mapping.values))
        do { var failed = value.studio!; try failed.remap([:]); fatalError("missing asset map accepted") }
        catch { precondition((error as? P.Failure) == .invalid) }
        for invalid in ["","/auto","../auto","xn--abc","Auto","api","a-","-x","a_b"] { precondition(!P.slug(invalid)) }
        for valid in ["auto","personal","friends","a","car-showroom"] { precondition(P.slug(valid)) }
        for invalid in ["id","root","spyder","api","www","wallet","a_b"] { precondition(!P.handle(invalid)) }
        for invalid in ["http://example.com","https://user@example.com","https://example.com:443","https:///example.com","https://example.com\\foo","https://xn--abc.example","https://a..b","https://example.com/x y"] { precondition(!P.https(invalid)) }
        precondition(P.https("https://example.com/abc?x=1"))
        for invalid in ["998901234567","+01234567","+1234","+1234567a"] { precondition(!P.phone(invalid)) }
        for invalid in ["a@example","a..b@example.com","a@-example.com","a@example.com\n","@example.com"] { precondition(!P.email(invalid)) }
        precondition(P.phone("+998901234567") && P.email("a.b+demo@example.com"))
        var broken = value; broken.title = String(repeating:"a",count:121); precondition(!broken.valid)
        broken = value; broken.studio?.blur = 25; precondition(!broken.valid)
        broken = value; broken.studio?.sections = Array(repeating:.init(kind:.text,title:"ok"),count:17); precondition(!broken.valid)
        broken = value; broken.studio?.sections[1].kind = .link; precondition(!broken.valid)
        var unknown = source as! [String:Any]; unknown["futureField"] = true
        precondition(!P.acceptsWireContent(unknown))
        unknown = source as! [String:Any]; var futureStudio = unknown["studio"] as! [String:Any]; futureStudio["newWidget"] = true; unknown["studio"] = futureStudio
        precondition(!P.acceptsWireContent(unknown))
        let minimal = Data("{\"title\":\"Legacy\",\"template\":\"Pure\",\"studio\":{}}".utf8)
        let legacy = try JSONDecoder().decode(P.Content.self,from:minimal)
        precondition(legacy.valid && legacy.studio?.showBio == true && legacy.studio?.sections.isEmpty == true)
        let next = try P.next(1); precondition(next == 2)
        do { _ = try P.next(P.maxVersion); fatalError("overflow was accepted") } catch { precondition((error as? P.Failure) == .limit) }
        let privatePub = P.Publication(version:1,visibility:.private)
        let publicPub = P.Publication(version:1,visibility:.public)
        let unlistedPub = P.Publication(version:1,visibility:.unlisted)
        func row(_ pub:P.Publication?,_ isDefault:Bool=true,_ archived:Bool=false)->P.Remote {
            .init(spaceId:"abc",title:value.title,permissions:["readDraft","edit","publish"],handle:"aziz",slug:"auto",isDefault:isDefault,owner:true,version:2,visibility:.private,content:value,publication:pub,archived:archived)
        }
        precondition(row(nil).valid && row(nil).publicURL == nil)
        precondition(row(privatePub).valid && row(privatePub).publicURL == nil)
        precondition(row(publicPub).publicURL?.absoluteString == "https://id.spyder.ac/@aziz")
        precondition(row(unlistedPub).publicURL?.absoluteString == "https://id.spyder.ac/@aziz/auto")
        precondition(row(publicPub,false).publicURL?.absoluteString == "https://id.spyder.ac/@aziz/auto")
        precondition(row(nil,false,true).canEdit == false && row(nil,false,true).canPublish == false)
        precondition(!row(publicPub,false,true).valid)
        print("PASS: Spaces wire compatibility, validation, privacy, assets, legacy, version and publication URLs")
    }
}
