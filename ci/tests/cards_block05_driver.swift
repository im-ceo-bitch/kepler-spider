import Foundation

@main struct CardsBlock05Driver {
    typealias C=SpyderCardPolicy
    typealias P=SpyderSpacePolicy
    static func main() throws {
        let value=try JSONDecoder().decode(P.Content.self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])))
        let unpublished=C.Publication(handle:"aziz",space:"auto",content:value)
        precondition(!unpublished.valid && C.Target.profile(unpublished)==nil)
        let publication=C.Publication(handle:"aziz",space:"auto",content:value.publicProjection)
        precondition(publication.valid && publication.cardAssets.count==2)
        let site=C.Target.profile(publication)!
        precondition(site.url.absoluteString=="https://id.spyder.ac/@aziz/auto" && !site.physical)
        let valid=C.Link(id:String(repeating:"a",count:32),label:"Office",createdAt:1,revoked:false)
        let revoked=C.Link(id:valid.id,label:valid.label,createdAt:1,revoked:true)
        precondition(valid.valid && C.validLinks([valid]) && !C.validLinks([valid,revoked]))
        precondition(C.Target.card(publication,link:revoked)==nil)
        let physical=C.Target.card(publication,link:valid)!
        precondition(physical.url.absoluteString=="https://id.spyder.ac/c/"+valid.id && physical.physical)
        let ndef=try C.ndef(physical)
        let uri=Array(("id.spyder.ac/c/"+valid.id).utf8)
        precondition(ndef==Data([0xd1,0x01,UInt8(uri.count+1),0x55,0x04]+uri))
        do{_=try C.ndef(site);fatalError("profile encoded as physical")}catch{precondition((error as? C.Failure) == .invalid)}
        let ten=(0..<10).map{C.Link(id:String(format:"%032x",$0),label:"Card",createdAt:1,revoked:false)}
        precondition(C.validLinks(ten) && !C.mayIssue(ten) && C.mayIssue(Array(ten.dropFirst())))
        precondition(C.label(" Office ")=="Office" && C.label("line\nattack")==nil && C.label(String(repeating:"x",count:61))==nil)
        var options=C.Options()
        let company=try C.person(value,options:options)
        precondition(company.phone==nil && company.email==nil)
        options.personIndex=1
        let employee=try C.person(value,options:options)
        precondition(employee.name=="Demo Manager" && employee.phone=="+998901111111" && employee.organization==value.title)
        options.contacts=false
        let hidden=try C.person(value,options:options)
        precondition(hidden.phone==nil && hidden.email==nil)
        let contact=C.Person(name:String(repeating:"Aziz;А,",count:10),role:"Sales",organization:"Umar, Auto",phone:"+998901111111",email:"sales@example.com",photo:nil)
        let raw=try C.vcard(contact,target:nil)
        let vcard=String(decoding:raw,as:UTF8.self)
        precondition(vcard.hasPrefix("BEGIN:VCARD\r\nVERSION:3.0\r\n") && vcard.hasSuffix("END:VCARD\r\n") && !vcard.contains("URL:"))
        precondition(vcard.contains("ORG:Umar\\, Auto") && vcard.contains("\\;"))
        for line in vcard.components(separatedBy:"\r\n"){precondition(line.utf8.count<=75)}
        let linked=try C.vcard(employee,target:site)
        precondition(String(decoding:linked,as:UTF8.self).contains("URL:https://id.spyder.ac/@aziz/auto"))
        precondition(C.Paper.nfc.pixelWidth==1082 && C.Paper.nfc.pixelHeight==708)
        precondition(C.Paper.classic.pixelWidth==1134 && C.Paper.classic.pixelHeight==661)
        precondition(C.Paper.euro.pixelWidth==1075 && C.Paper.euro.pixelHeight==720)
        let jpeg=Data([0xff,0xd8,0xff,0xd9])
        let pdf=try C.printPDF(paper:.classic,front:jpeg,back:jpeg)
        let string=String(decoding:pdf,as:UTF8.self)
        precondition(string.hasPrefix("%PDF-1.4") && string.contains("/Count 2") && string.contains("/TrimBox") && string.contains("/BleedBox") && string.contains("startxref"))
        print("PASS Card policy, published target, NFC, visible roles, vCard, dimensions and PDF structure")
    }
}
