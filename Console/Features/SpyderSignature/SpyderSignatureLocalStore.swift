import Foundation

/// Stores detached receipts only. No original documents, filename paths,
/// secret keys, or web credentials. Per-identity, protected, bounded index.
@MainActor final class SpyderSignatureLocalStore {
    typealias P=SpyderSignaturePolicy
    struct Record:Codable,Equatable,Identifiable{
        let label:String
        let receipt:P.LocalReceipt
        var id:String{receipt.id}
        var valid:Bool{P.label(label)==label && receipt.valid && SpyderSignatureCrypto.verifies(.local(receipt))}
    }
    private struct Index:Codable{let schema:Int;let identity:String;var records:[Record]}
    private let identity:String
    private let root:URL
    private let fm=FileManager.default
    init(identity:String,storageRoot:URL?=nil)throws{
        guard SpyderIdentityProfilePolicy.validIdentity(identity),
              let support=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first else{throw P.Failure.invalid}
        self.identity=identity
        root=(storageRoot ?? support.appendingPathComponent("SpyderSignatureV1",isDirectory:true)).appendingPathComponent(identity,isDirectory:true)
    }
    private var file:URL{root.appendingPathComponent("receipts.json")}
    private func directory(_ url:URL,create:Bool)throws->Bool{
        if !fm.fileExists(atPath:url.path){
            guard create else{return false}
            try fm.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.protectionKey:FileProtectionType.complete])
        }
        let info=try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard info.isDirectory==true,info.isSymbolicLink != true else{throw P.Failure.corrupt}
        return true
    }
    private func index()throws->Index{
        guard try directory(root.deletingLastPathComponent(),create:false),try directory(root,create:false),fm.fileExists(atPath:file.path) else{return .init(schema:1,identity:identity,records:[])}
        let info=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard info.isRegularFile==true,info.isSymbolicLink != true,let size=info.fileSize,size<=512*1024 else{throw P.Failure.corrupt}
        let decoded=try JSONDecoder().decode(Index.self,from:Data(contentsOf:file))
        guard decoded.schema==1,decoded.identity==identity,decoded.records.count<=128,Set(decoded.records.map(\.id)).count==decoded.records.count,
              decoded.records.allSatisfy(\.valid) else{throw P.Failure.corrupt}
        return decoded
    }
    func list()throws->[Record]{try index().records}
    private func save(_ index:Index)throws{
        _=try directory(root.deletingLastPathComponent(),create:true)
        _=try directory(root,create:true)
        let data=try JSONEncoder().encode(index)
        guard data.count<=512*1024 else{throw P.Failure.limit}
        var folder=root;var flags=URLResourceValues();flags.isExcludedFromBackup=true;try folder.setResourceValues(flags)
        try data.write(to:file,options:[.atomic,.completeFileProtection])
    }
    func append(_ record:Record)throws{
        var value=try index()
        guard record.valid,value.records.count<128,!value.records.contains(where:{$0.id==record.id}) else{throw P.Failure.limit}
        value.records.insert(record,at:0);try save(value)
    }
    /// Deletes local history only; exported receipts cannot be revoked.
    func remove(_ expected:Record)throws{
        var value=try index()
        guard let at=value.records.firstIndex(of:expected) else{throw P.Failure.changed}
        value.records.remove(at:at);try save(value)
    }
}
