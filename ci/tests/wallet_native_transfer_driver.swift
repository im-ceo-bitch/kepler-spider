import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
enum SpyderChain { case ethereum, solana, bitcoin }
@main struct NativeDriver {
    static let btcSender = "bc1qpsp72plnsqe6e2dvtsetxtww2cz36ztmfxghpd"
    static let btcRecipient = "bc1qqgpqyqszqgpqyqszqgpqyqszqgpqyqsz4desz8"
    static let sender = WalletNativeBytes.base58(Data(repeating: 1, count: 32))
    static let recipient = WalletNativeBytes.base58(Data(repeating: 2, count: 32))
    static let hash = WalletNativeBytes.base58(Data(repeating: 3, count: 32))
    static let mint = WalletNativeBytes.base58(Data(repeating: 4, count: 32))
    static let sourceToken = WalletNativeBytes.base58(Data(repeating: 5, count: 32))
    static let destToken = WalletNativeBytes.base58(Data(repeating: 6, count: 32))
    static let txid = String(repeating: "11", count: 32)
    static func check(_ condition: Bool, _ name: String) { if !condition { fatalError(name) } }
    static func reject(_ f: () throws -> Void) { do { try f(); fatalError("expected failure") } catch {} }
    @MainActor static func rejectAsync(_ f: @MainActor () async throws -> Void) async { do { try await f(); fatalError("expected failure") } catch {} }
    static func json(_ any: Any) throws -> Data { try JSONSerialization.data(withJSONObject: any) }
    static func mock(wrong: Bool = false, altered: Bool = false, low: Bool = false, failedSimulation: Bool = false, conflict: Bool = false) -> WalletNativeRPC {
        .init { req in
            let url = req.url!, host = url.host!, second = host == "solana-rpc.publicnode.com" || host == "mempool.space"
            if host == "blockstream.info" || host == "mempool.space" {
                let path = url.path
                if path.hasSuffix("/block-height/0") { return Data((wrong && second ? "testnet" : WalletNativeRPC.bitcoinGenesis).utf8) }
                if path.hasSuffix("/utxo") { return try json([["txid":txid,"vout":1,"value":altered && second ? 199999 : 200000,"status":["confirmed":true,"block_height":100,"block_hash":String(repeating:"a",count:64)]]]) }
                if path.hasSuffix("/fee-estimates") { return try json(["6":2]) }
                if path.hasSuffix("/tx/"+txid) { return try json(["txid":txid,"vout":[[:], ["value":200000,"scriptpubkey":try WalletTronBytes.hex(WalletNativeBytes.btcScript(btcSender))]]]) }
                if path.hasSuffix("/status") { return try json(["confirmed":true,"block_height":100,"block_hash":String(repeating:conflict && second ? "b":"a",count:64)]) }
                if path.hasSuffix("/blocks/tip/height") { return Data("105".utf8) }
                fatalError(path)
            }
            let body = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String:Any], method = body["method"] as! String, params = body["params"] as! [Any]
            var result: Any
            switch method {
            case "getGenesisHash": result = wrong && second ? "devnet" : WalletNativeRPC.solanaGenesis
            case "getAccountInfo": result = ["value":["owner":WalletSolPlan.system,"executable":false,"data":["","base64"]]]
            case "getBalance": result = ["value": low ? 10 : 1_000_000_000]
            case "getLatestBlockhash": result = ["value":["blockhash":hash,"lastValidBlockHeight":500]]
            case "isBlockhashValid": result = ["value":true]
            case "getBlockHeight": result = 400
            case "getFeeForMessage": result = ["value": altered && second ? 6000:5000]
            case "simulateTransaction":
                let raw = Data(base64Encoded: params[0] as! String)!
                check(raw.first == 1 && raw.dropFirst().prefix(64).allSatisfy{$0 == 0}, "no signed simulation")
                result = ["value":["err":failedSimulation ? "failed" as Any : NSNull()]]
            case "getTokenAccountsByOwner":
                let owner = params[0] as! String
                let info: [String:Any] = ["owner":owner,"mint":altered && second ? hash : mint,"state":"initialized","tokenAmount":["amount":"10000000","decimals":6]]
                result = ["value":[["pubkey":owner == sender ? sourceToken : destToken,"account":["owner":WalletSolPlan.token,"executable":false,"data":["parsed":["type":"account","info":info]]]]]]
            case "getSignatureStatuses": result = ["value":[["confirmationStatus":"finalized","err":conflict && second ? "failed" as Any : NSNull()]]]
            default: fatalError(method)
            }
            return try json(["jsonrpc":"2.0","id":body["id"]!,"result":result])
        }
    }
    static func main() async throws {
        check(try WalletNativeBytes.amount("0.00000001", decimals: 8) == 1, "exact satoshi")
        reject { _ = try WalletNativeBytes.amount("0.000000001", decimals: 8) }
        reject { _ = try WalletNativeBytes.amount("18446744073709551616", decimals: 0) }
        check(WalletNativeBytes.display(1, decimals: 9) == "0.000000001", "exact display")
        check(try WalletNativeBytes.solKey(sender) == Data(repeating:1,count:32), "base58 roundtrip")
        check(try WalletTronBytes.hex(WalletNativeBytes.btcScript("1BoatSLRHtKNngkdXEeobR76b53LETtpyT")) == "76a9147680adec8eabcabac676be9e83854ade0bd22cdb88ac", "legacy P2PKH")
        check(try WalletNativeBytes.btcScript("3J98t1WpEZ73CNmQviecrnyiWrnqRhWNLy").count == 23, "legacy P2SH")
        reject { _ = try WalletNativeBytes.btcScript("1BoatSLRHtKNngkdXEeobR76b53LETtpyU") }
        let plan = try WalletBTCPlan.prepare(sender:btcSender,recipient:btcRecipient,amount:100000,available:[.init(txid:txid,vout:1,value:200000)],rate:2)
        check(plan.fee == 286 && plan.change == 99714, "fee and change")
        check(try plan.txID() == "45f58354ed48a29760686b8bcc2abcc836d4b523a548e09c125db92535545905", "independent txid fixture")
        check(try WalletTronBytes.hex(plan.digest(index:0)) == "c6bd1dc0d92dcb255ae71f0740209b7d53e62880720dbe14c65830921a0ef63e", "independent BIP143 fixture")
        let same = WalletBTCInput(txid:txid,vout:1,value:200000)
        reject { _ = try WalletBTCPlan.prepare(sender:btcSender,recipient:btcRecipient,amount:100000,available:[same,same],rate:2) }
        reject { _ = try WalletBTCPlan.prepare(sender:btcSender,recipient:btcSender,amount:100000,available:[same],rate:2) }
        reject { _ = try WalletBTCPlan.prepare(sender:btcSender,recipient:btcRecipient,amount:200000,available:[same],rate:2) }
        let q = try await mock().quote(kind:.btc,sender:btcSender,recipient:btcRecipient,entered:"0.001")
        check(q.fee == 286, "BTC mock quote"); try await mock().revalidate(q)
        await rejectAsync { _ = try await mock(wrong:true).quote(kind:.btc,sender:btcSender,recipient:btcRecipient,entered:"0.001") }
        await rejectAsync { _ = try await mock(altered:true).quote(kind:.btc,sender:btcSender,recipient:btcRecipient,entered:"0.001") }
        let sol = try await mock().quote(kind:.sol,sender:sender,recipient:recipient,entered:"0.1")
        check(sol.amount == 100000000 && sol.fee == 5000, "SOL quote")
        check(try sol.sol!.message().suffix(12) == Data([2,0,0,0,0,225,245,5,0,0,0,0]), "SOL system instruction")
        try await mock().revalidate(sol)
        let spl = try await mock().quote(kind:.spl,sender:sender,recipient:recipient,entered:"1.2",mint:mint)
        check(spl.amount == 1200000 && spl.decimals == 6, "SPL quote")
        check(try spl.sol!.message().suffix(10) == Data([12,128,79,18,0,0,0,0,0,6]), "SPL checked instruction")
        try await mock().revalidate(spl)
        await rejectAsync { _ = try await mock(wrong:true).quote(kind:.sol,sender:sender,recipient:recipient,entered:"0.1") }
        await rejectAsync { _ = try await mock(low:true).quote(kind:.sol,sender:sender,recipient:recipient,entered:"0.1") }
        await rejectAsync { _ = try await mock(altered:true).quote(kind:.spl,sender:sender,recipient:recipient,entered:"1.2",mint:mint) }
        await rejectAsync { _ = try await mock(failedSimulation:true).quote(kind:.sol,sender:sender,recipient:recipient,entered:"0.1") }
        reject { try sol.fresh(now:sol.created.addingTimeInterval(46)) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); defer { try? FileManager.default.removeItem(at:dir) }
        let journal = WalletNativeJournal(directory:dir)
        let sig = Data(repeating:9,count:64), signed = WalletNativeSigned(raw:try sol.sol!.transaction(signature:sig),id:WalletNativeBytes.base58(sig))
        let rec = try journal.reserve(sol,signed:signed)
        check(try journal.read(sender,kind:.spl).count == 1,"shared SOL SPL lock")
        reject { _ = try journal.reserve(spl,signed:signed) }
        check(try await mock(conflict:true).status(rec) == .unknown,"conflicting final status")
        check(try await mock().status(rec) == .confirmed,"finalized")
        try journal.update(rec,state:.confirmed)
        check(try journal.read(sender,kind:.sol).first?.state == .confirmed,"durable status")
        let file = dir.appendingPathComponent(WalletNativeKind.sol.network + "-" + sender + ".json")
        try FileManager.default.removeItem(at: file)
        reject { _ = try WalletNativeJournal(directory: dir).read(sender, kind: .spl) }
        print("PASS Bitcoin and Solana protocol, mock RPC and journal")
    }
}
