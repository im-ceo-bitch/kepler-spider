import Foundation
@main struct Driver {
    static func main() {
        let cases: [(String, String?, String?, Bool, PassSyncDecision)] = [
            ("a",nil,nil,false,.upload), ("a",nil,"a",false,.conflict),
            ("a","a",nil,false,.equal), ("a","b",nil,false,.conflict),
            ("a","b",nil,true,.download), ("a","b","a",false,.download),
            ("a","b","b",false,.upload), ("a","b","c",false,.conflict),
            ("a","a","c",false,.equal), ("a",nil,"b",true,.conflict)
        ]
        for (l,r,b,e,want) in cases { precondition(PassSyncPolicy.decide(local:l,remote:r,baseline:b,localEmpty:e) == want) }
        print("PASS \(cases.count) sync scenarios")
    }
}
