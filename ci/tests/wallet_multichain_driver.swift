import Foundation

private let sender = "0x1111111111111111111111111111111111111111"
private let recipient = "0x2222222222222222222222222222222222222222"
private let token = "0x3333333333333333333333333333333333333333"
private let blockHash = "0x" + String(repeating:"a",count:64)
private func check(_ x: Bool) { precondition(x) }
private func eq(_ a: String,_ b: String) { precondition(a == b,"\(a) != \(b)") }
@MainActor private func reject(_ action: @MainActor () async throws -> Void) async { do { try await action(); fatalError("expected rejection") } catch {} }
private func word(_ value: String) -> String { "0x" + (try! WalletMultiRLP.word(value)) }
private func mock(network: WalletEVMNetwork, wrongChain: Bool = false, wrongSymbol: Bool = false, lowBalance: Bool = false, failOracle: Bool = false, falseTransfer: Bool = false, receipt: [String:String]? = nil, mismatchHash: Bool = false) -> WalletMultiRPC {
    WalletMultiRPC { endpoint,method,data in
        let params = try JSONSerialization.jsonObject(with:data) as! [Any]
        let result: Any
        switch method {
        case "eth_chainId": result = wrongChain ? "0x1" : "0x" + String(network.id,radix:16)
        case "eth_getCode": result = "0x6000"
        case "eth_getBalance": result = lowBalance ? "0x1" : "0x10000000000000000000"
        case "eth_getTransactionCount": result = "0x9"
        case "eth_gasPrice": result = "0x3b9aca00"
        case "eth_estimateGas": result = "0x5208"
        case "eth_call":
            let tx = params[0] as! [String:String]; let call = tx["data"] ?? ""
            if call == "0x313ce567" { result = word("6") }
            else if call == "0x95d89b41" { result = "0x" + (wrongSymbol && endpoint == network.endpoints.last ? "424144" : "54455354") + String(repeating:"0",count:wrongSymbol && endpoint == network.endpoints.last ? 58 : 56) }
            else if call.hasPrefix("0x70a08231") { result = word("100000000") }
            else if call.hasPrefix(WalletMultiRLP.selector("getL1FeeUpperBound(uint256)")) { if failOracle { throw WalletExpansionError.unavailable }; result = word("10000") }
            else if call.hasPrefix(WalletMultiRLP.selector("getOperatorFee(uint256)")) { result = word("2000") }
            else if call.hasPrefix("0xa9059cbb") { result = word(falseTransfer ? "0" : "1") }
            else { result = "0x" }
        case "eth_sendRawTransaction":
            let raw = try WalletEVMSigningBytes.hex(params[0] as! String,maxBytes:512)
            result = mismatchHash ? blockHash : WalletEVMKeccak256.hex(raw)
        case "eth_getTransactionReceipt": result = receipt ?? [:]
        case "eth_getBlockByNumber": result = ["number":params[0] as? String == "finalized" ? "0x20" : "0x10","hash":blockHash]
        default: throw WalletExpansionError.invalid
        }
        return try JSONSerialization.data(withJSONObject:result,options:.fragmentsAllowed)
    }
}
@main struct Main {
    static func main() async throws {
        // Official EIP-155 unsigned RLP and hash vector (Ethereum; serialization only).
        let eip = WalletMultiQuote(asset:.native(.ethereum),sender:sender,recipient:"0x3535353535353535353535353535353535353535",units:"1000000000000000000",nonce:9,gas:21000,price:20000000000,l1Fee:"0",operatorFee:"0",endpoint:WalletEVMNetwork.ethereum.endpoints[0],checkedAt:Date())
        eq(WalletMultiRLP.hex(try WalletMultiRLP.unsigned(eip)),"0xec098504a817c800825208943535353535353535353535353535353535353535880de0b6b3a764000080018080")
        await reject { try eip.fresh() }
        var ids = Set<String>()
        for network in WalletEVMNetwork.allCases where network != .ethereum {
            let rpc = mock(network:network)
            let q = try await rpc.prepare(asset:.native(network),sender:sender,recipient:recipient,amount:"0.01")
            try await rpc.revalidate(q)
            eq(q.value,"10000000000000000"); precondition(q.nonce == 9 && q.gas == 25200)
            let expected = network == .base || network == .optimism ? "25200000024000" : "25200000000000"
            eq(try q.fee,expected)
            ids.insert(WalletEVMKeccak256.hex(try WalletMultiRLP.unsigned(q)))
            let imported = try await rpc.readToken(network,contract:token)
            eq(imported.ticker,"TEST"); precondition(imported.decimals == 6)
            let tq = try await rpc.prepare(asset:imported,sender:sender,recipient:recipient,amount:"1.234567")
            eq(tq.value,"0"); eq(tq.target,token); eq(tq.units,"1234567"); eq(try tq.calldata,"0xa9059cbb"+String(repeating:"0",count:24)+recipient.dropFirst(2)+String(repeating:"0",count:58)+"12d687")
            await reject { _ = try await mock(network:network,wrongChain:true).prepare(asset:.native(network),sender:sender,recipient:recipient,amount:"1") }
            await reject { _ = try await mock(network:network,lowBalance:true).prepare(asset:.native(network),sender:sender,recipient:recipient,amount:"1") }
            await reject { _ = try await mock(network:network,wrongSymbol:true).readToken(network,contract:token) }
            await reject { _ = try await mock(network:network,falseTransfer:true).prepare(asset:imported,sender:sender,recipient:recipient,amount:"1") }
            if network == .base || network == .optimism { await reject { _ = try await mock(network:network,failOracle:true).prepare(asset:.native(network),sender:sender,recipient:recipient,amount:"1") } }
        }
        precondition(ids.count == 5)
        let rpc = mock(network:.bnb), q = try await rpc.prepare(asset:.native(.bnb),sender:sender,recipient:recipient,amount:"1")
        // Structural fixture signature only, not a valid cryptographic signature. No real network.
        let sig = Data(repeating:0,count:31)+Data([1])+Data(repeating:0,count:31)+Data([2,1])
        let raw = try WalletMultiRLP.signed(q,signature:sig)
        let signed = WalletMultiSigned(raw:raw,hash:WalletEVMKeccak256.hex(raw))
        await reject { _ = try WalletMultiRLP.signed(q,signature:Data(repeating:255,count:65)) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let journal = WalletMultiJournal(directory:dir), record = try journal.reserve(q,signed:signed)
        check(try journal.read(.bnb,sender).first?.state == .unknown)
        await reject { _ = try journal.reserve(q,signed:signed) }
        check(try journal.read(.polygon,sender).isEmpty)
        await reject { try await mock(network:.bnb,mismatchHash:true).publish(signed,record:record,endpoint:q.endpoint) }
        check(try journal.read(.bnb,sender).first?.state == .unknown)
        try await rpc.publish(signed,record:record,endpoint:q.endpoint); try journal.update(record,state:.submitted)
        let mined = ["transactionHash":record.id,"from":sender,"to":recipient,"blockNumber":"0x10","blockHash":blockHash,"status":"0x1"]
        check(try await mock(network:.bnb,receipt:mined).status(record) == .confirmed)
        try journal.update(record,state:.confirmed)
        await reject { _ = try journal.reserve(q,signed:signed) }
        try FileManager.default.removeItem(at: dir.appendingPathComponent("56-" + sender + ".json"))
        await reject { _ = try WalletMultiJournal(directory: dir).read(.bnb,sender) }
        check(try WalletMultiJournal(directory: dir).read(.polygon,sender).isEmpty)
        print("PASS multichain RLP, five networks, fees, custom metadata, simulation, publication and journal")
    }
}
