import Foundation
@main struct CutoverPolicyTests {
    static func main() throws {
        typealias P = SpyderMessengerCutoverPolicy
        var count = 0
        func check(_ value: Bool) { precondition(value); count += 1 }
        func rejects(_ input: String, _ prefix: Bool = false) { do { _ = try P.name(input, prefix: prefix); preconditionFailure("invalid accepted") } catch { count += 1 } }
#if SPYDER_MESSENGER_V2
        check(P.nativeLinked)
#else
        check(!P.nativeLinked)
#endif
        check(P.candidate)
        do { try P.requireLegacy(); preconditionFailure("legacy allowed") } catch P.Failure.legacyDisabled { count += 1 }
        for (input, expected) in [(" ASIS.SPYDER ","asis"),("alex-1","alex-1"),("123","123")] { let result = try P.name(input, prefix: false); check(result == expected) }
        let prefix = try P.name("al", prefix: true); check(prefix == "al")
        for name in ["ab","a_b","-abc","abc-","abc.eth","аsis","@asis","root","xn--test","a/b","a b",String(repeating:"a",count:33)] { rejects(name) }
        rejects("a",true); rejects(".spyder",true)
        check(P.sameContext(epoch: 2,current: 2,owner:"A",active:"A",unlocked:true))
        check(!P.sameContext(epoch: 2,current: 3,owner:"A",active:"A",unlocked:true))
        check(!P.sameContext(epoch: 2,current: 2,owner:"A",active:"B",unlocked:true))
        check(!P.sameContext(epoch: 2,current: 2,owner:"A",active:"A",unlocked:false))
        check(!P.sameContext(epoch: 2,current: 2,owner:nil,active:nil,unlocked:true))
        print("PASS \(count) cutover/name/context checks (candidate=\(P.candidate))")
    }
}
