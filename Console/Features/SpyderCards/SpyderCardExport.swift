#if SPYDER_MESSENGER_V2
import Foundation
import SwiftUI
import UIKit

/// Ephemeral protected directory, no persistent marketing cache. File names
/// never contain a person's name, address, access token or recovery material.
struct SpyderCardExport: Identifiable {
    let id=UUID()
    let directory:URL
    let files:[URL]
    static func directory() throws -> URL {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("SpyderCardExports-v1",isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.complete])
        let info=try root.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard info.isDirectory==true,info.isSymbolicLink != true else{throw SpyderCardPolicy.Failure.invalid}
        // Crash leftovers expire; avoid touching currently shared files.
        let now=Date()
        for old in (try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:[.creationDateKey,.isDirectoryKey,.isSymbolicLinkKey])) ?? [] {
            guard UUID(uuidString:old.lastPathComponent) != nil,
                  let flags=try? old.resourceValues(forKeys:[.creationDateKey,.isDirectoryKey,.isSymbolicLinkKey]),
                  flags.isDirectory==true,flags.isSymbolicLink != true,
                  let date=flags.creationDate,now.timeIntervalSince(date)>3600 else{continue}
            try? FileManager.default.removeItem(at:old)
        }
        var directory=root.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.protectionKey:FileProtectionType.complete])
        var flags=URLResourceValues();flags.isExcludedFromBackup=true;try directory.setResourceValues(flags)
        return directory
    }
    static func write(_ data:Data,name:String,in directory:URL)throws->URL{
        guard !data.isEmpty,data.count<=50*1024*1024,
              !name.contains("/"),!name.contains("\\"),!name.contains("..") else{throw SpyderCardPolicy.Failure.invalid}
        let url=directory.appendingPathComponent(name)
        try data.write(to:url,options:[.atomic,.completeFileProtection])
        return url
    }
    func remove(){try? FileManager.default.removeItem(at:directory)}
}

/// System sharing (Files, AirPrint, Messages, installed social apps). An
/// activity completion is not a server-side publish or a guaranteed social post.
struct SpyderCardShareSheet:UIViewControllerRepresentable{
    let export:SpyderCardExport
    let completed:()->Void
    func makeUIViewController(context:Context)->UIActivityViewController{
        let controller=UIActivityViewController(activityItems:export.files,applicationActivities:nil)
        controller.completionWithItemsHandler={_,_,_,_ in DispatchQueue.main.async{completed()}}
        return controller
    }
    func updateUIViewController(_ uiViewController:UIActivityViewController,context:Context){}
}
#endif
