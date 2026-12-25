import Foundation
import CryptoKit
import Security
import LocalAuthentication

enum SpyderSignatureCrypto {
    typealias P=SpyderSignaturePolicy
    static func commitment(_ bytes:Data,signature:String,local:Bool)throws->String{
        guard let sig=P.unhex(signature,count:64) else{throw P.Failure.invalid}
        var hash=SHA256()
        hash.update(data:Data((local ? "spyder-local-signature-anchor-v1\0":"spyder-signature-anchor-v1\0").utf8))
        hash.update(data:bytes);hash.update(data:sig)
        return P.hex(Data(hash.finalize()))
    }
    static func verifies(_ evidence:P.Evidence)->Bool{
        do{
            let bytes:Data,signature:String,commit:String,local:Bool
            switch evidence{
            case .local(let receipt):
                guard receipt.valid else{return false}
                bytes=try receipt.proof.canonical();signature=receipt.signature;commit=receipt.commitment;local=true
            case .web(let receipt):
                guard receipt.valid else{return false}
                bytes=try receipt.proof.canonical();signature=receipt.signature;commit=receipt.commitment;local=false
            }
            guard let pub=P.unhex(evidence.publicKey,count:65),let sig=P.unhex(signature,count:64),
                  try commitment(bytes,signature:signature,local:local)==commit else{return false}
            return try P256.Signing.PublicKey(x963Representation:pub).isValidSignature(P256.Signing.ECDSASignature(rawRepresentation:sig),for:bytes)
        }catch{return false}
    }
    static func randomID()throws->String{
        var data=Data(count:16)
        let status=data.withUnsafeMutableBytes{raw->OSStatus in
            guard let base=raw.baseAddress else{return errSecParam}
            return SecRandomCopyBytes(kSecRandomDefault,raw.count,base)
        }
        guard status==errSecSuccess else{throw P.Failure.unavailable}
        return P.hex(data)
    }
    static func keyFingerprint(_ key:String)->String?{
        P.unhex(key,count:65).map{P.hex(Data(SHA256.hash(data:$0)))}
    }
    /// Stream the user-selected file; never retain or upload its bytes.
    /// Coordinated read of Files/provider document, capped at 50 MiB.
    static func fingerprint(_ url:URL)throws->P.Fingerprint{
        try coordinated(url){ file in
            let info=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard info.isRegularFile==true,info.isSymbolicLink != true,
                  let initial=info.fileSize,(1...P.maxDocumentBytes).contains(Int64(initial)) else{throw P.Failure.limit}
            let reader=try FileHandle(forReadingFrom:file);defer{try? reader.close()}
            var hash=SHA256(),count:Int64=0
            while true{
                try Task.checkCancellation()
                guard let chunk=try reader.read(upToCount:256*1024),!chunk.isEmpty else{break}
                count += Int64(chunk.count)
                guard count<=P.maxDocumentBytes else{throw P.Failure.limit}
                hash.update(data:chunk)
            }
            guard count==Int64(initial),count>0 else{throw P.Failure.changed}
            try Task.checkCancellation()
            return P.Fingerprint(digest:P.hex(Data(hash.finalize())),bytes:count)
        }
    }
    static func readReceipt(_ url:URL)throws->P.Evidence{
        try coordinated(url){file in
            let info=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard info.isRegularFile==true,info.isSymbolicLink != true,let size=info.fileSize,(1...P.maxReceiptBytes).contains(size) else{throw P.Failure.limit}
            let handle=try FileHandle(forReadingFrom:file);defer{try? handle.close()}
            let data=try handle.read(upToCount:P.maxReceiptBytes+1) ?? Data()
            guard data.count==size,data.count<=P.maxReceiptBytes else{throw P.Failure.changed}
            try Task.checkCancellation()
            let value=try P.decodeEvidence(data)
            guard verifies(value) else{throw P.Failure.invalid}
            return value
        }
    }
    private static func coordinated<T>(_ url:URL,read:(URL)throws->T)throws->T{
        guard url.isFileURL else{throw P.Failure.invalid}
        let scoped=url.startAccessingSecurityScopedResource()
        defer{if scoped{url.stopAccessingSecurityScopedResource()}}
        var coordinationError:NSError?,result:Result<T,Error>?
        NSFileCoordinator().coordinate(readingItemAt:url,options:[],error:&coordinationError){ file in
            result=Result{try read(file)}
        }
        if let coordinationError{throw coordinationError}
        guard let result else{throw P.Failure.unavailable}
        return try result.get()
    }
}

/// Document-signing key is separate from root, Pass, passkey, chat and device
/// login keys. Persistent Secure Enclave SecKey; no software-key fallback or
/// raw private bytes exported, uploaded, logged or backed up. User presence
/// (biometrics OR device passcode) is required for each explicit signature.
actor SpyderSignatureKeyStore {
    static let shared=SpyderSignatureKeyStore()
    typealias P=SpyderSignaturePolicy
    enum Realm:String{case local,web}
    private func tag(_ identity:String,realm:Realm)throws->Data{
        guard identity.utf8.count==64,P.digest(identity),identity.contains(where:{$0 != "0"}) else{throw P.Failure.denied}
        return Data(("ac.spyder.document-signature.v1."+realm.rawValue+"."+identity).utf8)
    }
    private func key(_ identity:String,realm:Realm,context:LAContext,create:Bool)throws->SecKey{
        let applicationTag=try tag(identity,realm:realm)
        let query:[String:Any]=[
            kSecClass as String:kSecClassKey,kSecAttrKeyType as String:kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrApplicationTag as String:applicationTag,kSecAttrKeyClass as String:kSecAttrKeyClassPrivate,
            kSecAttrTokenID as String:kSecAttrTokenIDSecureEnclave,
            kSecReturnRef as String:true,kSecUseAuthenticationContext as String:context
        ]
        var item:CFTypeRef?
        let status=SecItemCopyMatching(query as CFDictionary,&item)
        if status==errSecSuccess,let item,CFGetTypeID(item)==SecKeyGetTypeID(){
            let existing=item as! SecKey
            guard let attrs=SecKeyCopyAttributes(existing) as? [String:Any],
                  attrs[kSecAttrTokenID as String] as? String == (kSecAttrTokenIDSecureEnclave as String) else{throw P.Failure.denied}
            return existing
        }
        guard status==errSecItemNotFound,create else{throw P.Failure.denied}
        var error:Unmanaged<CFError>?
        guard let control=SecAccessControlCreateWithFlags(nil,kSecAttrAccessibleWhenUnlockedThisDeviceOnly,[.privateKeyUsage,.userPresence],&error) else{throw P.Failure.unavailable}
        let attrs:[String:Any]=[
            kSecAttrKeyType as String:kSecAttrKeyTypeECSECPrimeRandom,kSecAttrKeySizeInBits as String:256,
            kSecAttrTokenID as String:kSecAttrTokenIDSecureEnclave,
            kSecPrivateKeyAttrs as String:[kSecAttrIsPermanent as String:true,kSecAttrApplicationTag as String:applicationTag,kSecAttrAccessControl as String:control]
        ]
        guard let key=SecKeyCreateRandomKey(attrs as CFDictionary,&error) else{throw P.Failure.unavailable}
        return key
    }
    private func publicBytes(_ key:SecKey)throws->String{
        guard let publicKey=SecKeyCopyPublicKey(key) else{throw P.Failure.unavailable}
        var error:Unmanaged<CFError>?
        guard let data=SecKeyCopyExternalRepresentation(publicKey,&error) as Data?,data.count==65,data.first==4,
              (try? P256.Signing.PublicKey(x963Representation:data)) != nil else{throw P.Failure.invalid}
        return P.hex(data)
    }
    private func context(_ reason:String)->LAContext{
        let c=LAContext();c.localizedReason=reason;c.touchIDAuthenticationAllowableReuseDuration=0;return c
    }
    func publicKey(identity:String,realm:Realm,reason:String)throws->String{
        try Task.checkCancellation()
        let auth=context(reason);defer{auth.invalidate()}
        return try publicBytes(key(identity,realm:realm,context:auth,create:true))
    }
    func sign(identity:String,realm:Realm,expectedPublicKey:String,body:Data,reason:String)throws->String{
        try Task.checkCancellation()
        guard !body.isEmpty,body.count<=8192 else{throw P.Failure.invalid}
        let auth=context(reason);defer{auth.invalidate()}
        let key=try key(identity,realm:realm,context:auth,create:false)
        guard try publicBytes(key)==expectedPublicKey,SecKeyIsAlgorithmSupported(key,.sign,.ecdsaSignatureMessageX962SHA256) else{throw P.Failure.changed}
        var error:Unmanaged<CFError>?
        guard let der=SecKeyCreateSignature(key,.ecdsaSignatureMessageX962SHA256,body as CFData,&error) as Data? else{throw P.Failure.denied}
        try Task.checkCancellation()
        let sig=try P256.Signing.ECDSASignature(derRepresentation:der)
        return P.hex(sig.rawRepresentation)
    }
}
