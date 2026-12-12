import Foundation

private let sender = "TUoHaVjx7n5xz8LwPRDckgFrDWhMhuSuJM"
private let recipient = "TVqTEPUPiTxhzaSnD9xXEvarUQooLibkXM"
private let genesis = "00000000000000001ebf88508a03865c71d452e25f4d51194196a1d22b6653dc"
private let block = WalletTronBytes.decode("000000000000d156d46d1188196e3ee500000000000000000000000000000000")!
private struct Failure: Error { let message: String }
private func check(_ value: Bool, _ label: String) throws { if !value { throw Failure(message: label) } }
private func rejects(_ label: String, _ test: () throws -> Void) throws {
    do { try test() } catch { return }; throw Failure(message: "Accepted: " + label)
}
@MainActor private func rejectsAsync(_ label: String, _ test: @MainActor () async throws -> Void) async throws {
    do { try await test() } catch { return }; throw Failure(message: "Accepted: " + label)
}
@MainActor private final class Mock {
    var wrongNetwork = false, inactiveRecipient = false, failSimulation = false, insufficient = false, badResources = false
    var badFee = false, staleBlock = false, invalidBalance = false, missingPrice = false
    var broadcast = "accepted", receipt = "pending"
    var calls = [String]()
    var rawHex = "", txID = ""
    func client() -> WalletTronRPC { WalletTronRPC(transport: { path, body in try self.response(path, body) }) }
    func response(_ path: String, _ body: [String: Any]) throws -> [String: Any] {
        calls.append(path)
        switch path {
        case "/wallet/getblockbynum": return ["blockID": wrongNetwork ? String(repeating: "0", count: 64) : genesis]
        case "/wallet/getaccount":
            let address = body["address"] as! String
            if address == recipient && inactiveRecipient { return [:] }
            return ["address": address, "balance": invalidBalance ? true as Any : (insufficient ? 10 : 250_000_000) as Any]
        case "/wallet/getaccountresource": return badResources ? [:] : ["EnergyLimit": 20_000, "EnergyUsed": 10_000, "NetLimit": 500, "NetUsed": 100, "freeNetLimit": 600, "freeNetUsed": 300]
        case "/wallet/getchainparameters":
            var params: [[String: Any]] = [["key":"getTransactionFee", "value":1000], ["key":"getEnergyFee", "value":badFee ? 100_001 : 100], ["key":"getCreateAccountFee","value":100_000], ["key":"getCreateNewAccountFeeInSystemContract", "value":1_000_000], ["key":"getCreateNewAccountBandwidthRate", "value":1]]
            if missingPrice { params.removeFirst() }
            return ["chainParameter": params]
        case "/wallet/triggerconstantcontract":
            try check(body["contract_address"] as? String == WalletTronAddress.usdt, "issuer contract")
            if body["function_selector"] as? String == "balanceOf(address)" {
                return ["result":["result":true],"constant_result":[WalletTronBytes.hex(WalletTronBytes.abiWord(2_000_000_000))]]
            }
            let expected = try WalletTronAddress.abiAddress(recipient) + WalletTronBytes.abiWord(1_500_000)
            try check(body["parameter"] as? String == WalletTronBytes.hex(expected), "exact simulation calldata")
            return ["result":["result":!failSimulation],"constant_result":[""], "energy_used":65_000]
        case "/wallet/getnowblock":
            let time = UInt64(Date().timeIntervalSince1970 * 1000) - (staleBlock ? 200_000 : 1000)
            return ["blockID":WalletTronBytes.hex(block),"block_header":["raw_data":["timestamp":time,"number":0xd156]]]
        case "/wallet/broadcasthex":
            if broadcast == "timeout" { throw WalletTronError.rpc }
            if broadcast == "rejected" { return ["result":false] }
            return ["result":true, "txid":broadcast == "accepted" ? txID : String(repeating:"a",count:64)]
        case "/walletsolidity/gettransactionbyid":
            if receipt == "pending" { return [:] }
            return ["txID":txID,"raw_data_hex":receipt == "badHash" ? "aa" : rawHex,"ret":[["contractRet":receipt == "failed" ? "REVERT" : "SUCCESS"]]]
        case "/walletsolidity/gettransactioninfobyid":
            let contract = WalletTronBytes.hex(Data(WalletTronAddress.payload(WalletTronAddress.usdt)!.dropFirst()))
            return ["id":txID,"blockNumber":100,"result":receipt == "failed" ? "FAILED" : "SUCESS","receipt":["result":receipt == "failed" ? "REVERT" : "SUCCESS"],"log":[["address":contract,"topics":["ddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef",WalletTronBytes.hex(try WalletTronAddress.abiAddress(sender)), WalletTronBytes.hex(try WalletTronAddress.abiAddress(recipient))],"data":WalletTronBytes.hex(WalletTronBytes.abiWord(receipt == "badLog" ? 7 : 1_500_000))]]]
        default: throw Failure(message: "unexpected endpoint \(path)")
        }
    }
}

@main struct Driver {
    @MainActor static func main() async throws {
        try check(WalletTronBytes.hex(WalletTronHash.sha256(Data("abc".utf8))) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "SHA-256 vector")
        try check(WalletTronAddress.payload(sender).map(WalletTronBytes.hex) == "41ce8a0cf0c16d48bcf22825f6053248df653c89ca", "Base58Check vector")
        try check(WalletTronAddress.payload(WalletTronAddress.usdt).map(WalletTronBytes.hex) == "41a614f803b6fd780986a42c78ec9c7f77e6ded13c", "official USDT contract")
        try check(WalletTronAddress.qr(sender) == sender && WalletTronAddress.qr(sender+"x") == nil && WalletTronAddress.qr("tron:"+sender) == nil, "QR strict")
        try check(!WalletTronAddress.validRecipient(String(sender.dropLast())+"N") && !WalletTronAddress.validRecipient("T9yD14Nj9j7xAB4dbGeiX9h8unkKHxuWwb") && !WalletTronAddress.validRecipient(WalletTronAddress.usdt), "reject checksum, zero, contract")
        try check(try WalletTronBytes.amount("1,000001") == 1_000_001, "exact amount")
        for x in ["0", "1e2", "-1", "1.0000001", "9999999999999", "NaN"] { try rejects(x) { _ = try WalletTronBytes.amount(x) } }
        try check(WalletTronBytes.display(1_000_001) == "1.000001" && WalletTronBytes.display(1_000_000) == "1", "display")
        let vector = try WalletTronWire.raw(asset: .trx, sender: sender, recipient: recipient, amount: 1, blockID: block, timestamp: 1793950715968, expiration: 1793950773000, feeLimit: 0)
        try check(WalletTronBytes.hex(vector) == "0a02d1562208d46d1188196e3ee54088deb1fe9a345a65080112610a2d747970652e676f6f676c65617069732e636f6d2f70726f746f636f6c2e5472616e73666572436f6e747261637412300a1541ce8a0cf0c16d48bcf22825f6053248df653c89ca121541d9eb1101ba37f55c436cc668ed1ac18d23d6c663180170c0a0aefe9a34", "official TRX raw_data_hex fixture")
        try rejects("wrong fee on native") { _ = try WalletTronWire.raw(asset: .trx, sender: sender, recipient: recipient, amount: 1, blockID: block, timestamp: 10, expiration: 20, feeLimit: 1) }
        let m = Mock(), rpc = m.client()
        let balance = try await rpc.balance(sender)
        try check(balance.trx == 250_000_000 && balance.usdt == 2_000_000_000 && balance.energy == 10_000 && balance.bandwidth == 400, "balance/resources")
        let q = try await rpc.quote(asset: .usdt, sender: sender, recipient: recipient, amount: 1_500_000)
        try check(q.feeLimit == 8_450_000 && q.energy == 65_000 && q.reserve >= q.feeLimit && q.estimatedFee >= 5_500_000, "fee and reserve")
        let qRaw = try q.raw
        try check(WalletTronBytes.hex(qRaw).contains("a9059cbb" + WalletTronBytes.hex(try WalletTronAddress.abiAddress(recipient)) + WalletTronBytes.hex(WalletTronBytes.abiWord(q.amount))), "TRC20 wire calldata")
        try rejects("expired") { try q.ensureFresh(now: Date(timeIntervalSince1970: Double(q.timestamp+46_000)/1000)) }
        m.inactiveRecipient = true
        let native = try await rpc.quote(asset: .trx, sender: sender, recipient: recipient, amount: 1_000_000)
        try check(native.activationFee == 1_000_000 && native.reserve >= 1_000_000 && native.energy == 0 && native.feeLimit == 0, "account activation")
        m.wrongNetwork = true; try await rejectsAsync("wrong genesis") { _ = try await rpc.balance(sender) }; m.wrongNetwork = false
        m.failSimulation = true; try await rejectsAsync("reverted simulation") { _ = try await rpc.quote(asset:.usdt,sender:sender,recipient:recipient,amount:1_500_000) }; m.failSimulation = false
        m.insufficient = true; try await rejectsAsync("insufficient fee funds") { _ = try await rpc.quote(asset:.trx,sender:sender,recipient:recipient,amount:1_000_000) }; m.insufficient = false
        m.badResources = true; try await rejectsAsync("empty resources") { _ = try await rpc.balance(sender) }; m.badResources = false
        m.badFee = true; try await rejectsAsync("absurd fee") { _ = try await rpc.quote(asset:.trx,sender:sender,recipient:recipient,amount:1_000_000) }; m.badFee = false
        m.missingPrice = true; try await rejectsAsync("missing price") { _ = try await rpc.quote(asset:.trx,sender:sender,recipient:recipient,amount:1_000_000) }; m.missingPrice = false
        m.invalidBalance = true; try await rejectsAsync("boolean balance") { _ = try await rpc.balance(sender) }; m.invalidBalance = false
        m.staleBlock = true; try await rejectsAsync("stale TAPOS") { _ = try await rpc.quote(asset:.trx,sender:sender,recipient:recipient,amount:1_000_000) }; m.staleBlock = false
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let j = WalletTronJournal(directory: dir)
        let record = try j.reserve(q)
        try check(try j.read(sender) == [record], "durable reservation")
        try rejects("duplicate across reopened journal") { _ = try WalletTronJournal(directory:dir).reserve(q) }
        m.txID = record.id; m.rawHex = WalletTronBytes.hex(qRaw)
        let envelope = try WalletTronWire.signed(raw:qRaw,signature:Data(repeating:0,count:65))
        try WalletTronWire.validateEnvelope(envelope, txID:record.id)
        try rejects("wrong envelope ID") { try WalletTronWire.validateEnvelope(envelope, txID:String(repeating:"0", count:64)) }
        try rejects("extra field") { try WalletTronWire.validateEnvelope(envelope + Data([0]), txID:record.id) }
        m.broadcast = "timeout"; try await rejectsAsync("transport timeout") { _ = try await rpc.publish(signed:envelope,txID:record.id) }
        try check(try j.read(sender).first?.state == .unknown, "timeout preserved")
        m.broadcast = "wrong"; try check(try await !rpc.publish(signed:envelope,txID:record.id), "wrong publication hash")
        m.broadcast = "rejected"; try check(try await !rpc.publish(signed:envelope,txID:record.id), "rejected publication")
        m.broadcast = "accepted"; try check(try await rpc.publish(signed:envelope,txID:record.id), "mock acceptance")
        try j.update(record,state:.submitted)
        let submitted = try j.read(sender)[0]
        try check(try await rpc.status(submitted) == .submitted, "empty receipt pending")
        m.receipt = "badHash"; try await rejectsAsync("wrong mined tx") { _ = try await rpc.status(submitted) }
        m.receipt = "badLog"; try await rejectsAsync("wrong event amount") { _ = try await rpc.status(submitted) }
        m.receipt = "failed"; try check(try await rpc.status(submitted) == .failed, "reverted receipt")
        m.receipt = "success"; try check(try await rpc.status(submitted) == .confirmed, "solidified USDT matching Transfer event")
        try j.update(record,state:.confirmed)
        try check(try j.read(sender).first?.state == .confirmed, "terminal persistence")
        try rejects("terminal downgrade") { try j.update(record,state:.unknown) }
        try Data("broken".utf8).write(to:dir.appendingPathComponent(sender+".json"))
        try rejects("corrupt journal fails closed") { _ = try j.read(sender) }
        try FileManager.default.removeItem(at: dir.appendingPathComponent(sender+".json"))
        try rejects("lost journal after restart") { _ = try WalletTronJournal(directory: dir).read(sender) }
        print("TRON protocol, mock RPC and journal tests passed")
    }
}
