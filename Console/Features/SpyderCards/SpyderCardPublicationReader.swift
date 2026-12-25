#if SPYDER_MESSENGER_V2
import Foundation

private final class CardNoRedirects:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void){completionHandler(nil)}
}

/// Uses the actual public Web routes, not private Studio draft or asset data.
/// Even a valid owner session does not authorize using an unpublished draft for
/// a QR/NFC export. No bearer, cookies, credentials or redirects are used here.
@MainActor final class SpyderCardPublicationReader {
    typealias C = SpyderCardPolicy
    typealias S = SpyderSpacePolicy
    private let session:URLSession
    private let redirects=CardNoRedirects()
    init(){
        let config=URLSessionConfiguration.ephemeral
        config.httpCookieStorage=nil;config.httpShouldSetCookies=false
        config.urlCredentialStorage=nil;config.urlCache=nil;config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest=12;config.timeoutIntervalForResource=30
        session=URLSession(configuration:config)
    }
    deinit{session.invalidateAndCancel()}
    func cancel(){session.invalidateAndCancel()}
    private func read(_ path:String,image:Bool=false,current:()->Bool) async throws -> Data {
        guard current(),let url=URL(string:C.origin+path) else{throw C.Failure.unavailable}
        var request=URLRequest(url:url)
        request.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        request.setValue(image ? "image/jpeg" : "application/json",forHTTPHeaderField:"Accept")
        let (stream,raw)=try await session.bytes(for:request,delegate:redirects)
        let limit=image ? S.maxImageBytes : 131_072
        guard current(),let response=raw as? HTTPURLResponse,response.url==url,response.statusCode==200,
              response.mimeType==(image ? "image/jpeg" : "application/json"),response.expectedContentLength<=Int64(limit),
              response.value(forHTTPHeaderField:"Cache-Control")?.lowercased().split(separator:",").contains(where:{$0.trimmingCharacters(in:.whitespaces)=="no-store"}) == true else{throw C.Failure.unpublished}
        var bytes=Data()
        for try await byte in stream{
            try Task.checkCancellation()
            guard bytes.count<limit else{throw C.Failure.limit}
            bytes.append(byte)
        }
        guard current(),!Task.isCancelled else{throw C.Failure.unavailable}
        return bytes
    }
    private func decode(_ bytes:Data,handle:String,slug:String) throws -> C.Publication {
        guard let raw=try JSONSerialization.jsonObject(with:bytes) as? [String:Any],
              Set(raw.keys)==Set(["handle","space","content"]),let content=raw["content"],
              S.acceptsWireContent(content) else{throw C.Failure.invalid}
        let value=try JSONDecoder().decode(C.Publication.self,from:bytes)
        guard value.valid,value.handle==handle,value.space==slug else{throw C.Failure.invalid}
        return value
    }
    func publication(_ row:S.Remote,current:()->Bool) async throws -> C.Publication {
        guard row.valid,row.archived != true,let pub=row.publication,pub.visibility != .private,
              S.handle(row.handle),S.slug(row.slug) else{throw C.Failure.unpublished}
        let bytes=try await read("/v1/public/"+row.handle+"?space="+row.slug,current:current)
        return try decode(bytes,handle:row.handle,slug:row.slug)
    }
    func resolve(_ link:C.Link,expected:C.Publication,current:()->Bool) async throws {
        guard expected.valid,link.valid,!link.revoked else{throw C.Failure.invalid}
        let bytes=try await read("/v1/public/cards/"+link.id,current:current)
        let snapshot=try decode(bytes,handle:expected.handle,slug:expected.space)
        guard snapshot==expected else{throw C.Failure.changed}
    }
    func photos(_ snapshot:C.Publication,current:()->Bool) async throws -> [String:Data] {
        guard snapshot.valid else{throw C.Failure.invalid}
        var result:[String:Data]=[:],total=0
        for id in snapshot.cardAssets.sorted(){
            guard S.assetID(id) else{throw C.Failure.invalid}
            let data=try await read("/v1/public/"+snapshot.handle+"/"+snapshot.space+"/assets/"+id,image:true,current:current)
            guard SpyderSpaceImage.isJPEG(data) else{throw C.Failure.invalid}
            total += data.count
            guard total<=S.spaceBytes else{throw C.Failure.limit}
            result[id]=data
        }
        return result
    }
}
#endif
