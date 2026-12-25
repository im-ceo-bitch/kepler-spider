#if SPYDER_MESSENGER_V2
import Foundation
import AVFoundation
import CoreVideo
import UIKit

/// Silent 4-second H.264 MP4. The artwork enters once, then remains still so
/// a viewer can scan the undistorted QR. No audio track or external service.
enum SpyderCardMovie {
    static func write(poster:UIImage,to url:URL) async throws {
        guard let image=poster.cgImage else{throw SpyderCardPolicy.Failure.encoding}
        let width=image.width,height=image.height
        guard SpyderCardPolicy.Social.allCases.contains(where:{$0.width==width && $0.height==height}),
              url.isFileURL else{throw SpyderCardPolicy.Failure.invalid}
        let writer=try AVAssetWriter(outputURL:url,fileType:.mp4)
        let input=AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264,
            AVVideoWidthKey:width,AVVideoHeightKey:height,
            AVVideoCompressionPropertiesKey:[
                AVVideoAverageBitRateKey:5_000_000,
                AVVideoExpectedSourceFrameRateKey:24,
                AVVideoMaxKeyFrameIntervalKey:24
            ]
        ])
        input.expectsMediaDataInRealTime=false
        let adaptor=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String:width,kCVPixelBufferHeightKey as String:height,
            kCVPixelBufferCGImageCompatibilityKey as String:true,kCVPixelBufferCGBitmapContextCompatibilityKey as String:true
        ])
        guard writer.canAdd(input) else{throw SpyderCardPolicy.Failure.unavailable}
        writer.add(input)
        guard writer.startWriting() else{throw writer.error ?? SpyderCardPolicy.Failure.encoding}
        writer.startSession(atSourceTime:.zero)
        var finished=false
        defer{
            if !finished {writer.cancelWriting();try? FileManager.default.removeItem(at:url)}
        }
        let deadline=Date().addingTimeInterval(60)
        guard let colorSpace=CGColorSpace(name:CGColorSpace.sRGB) else{throw SpyderCardPolicy.Failure.encoding}
        let frames=96,fps:Int32=24
        for index in 0..<frames{
            while !input.isReadyForMoreMediaData{
                try Task.checkCancellation()
                guard writer.status == .writing,Date()<deadline else{throw writer.error ?? SpyderCardPolicy.Failure.encoding}
                try await Task.sleep(for:.milliseconds(12))
            }
            try Task.checkCancellation()
            guard Date()<deadline,let pool=adaptor.pixelBufferPool else{throw SpyderCardPolicy.Failure.encoding}
            var buffer:CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault,pool,&buffer)==kCVReturnSuccess,let buffer else{throw SpyderCardPolicy.Failure.encoding}
            let rendered:Bool=autoreleasepool{
                guard CVPixelBufferLockBaseAddress(buffer,[])==kCVReturnSuccess else{return false}
                defer{CVPixelBufferUnlockBaseAddress(buffer,[])}
                guard let base=CVPixelBufferGetBaseAddress(buffer),
                      let context=CGContext(data:base,width:width,height:height,bitsPerComponent:8,bytesPerRow:CVPixelBufferGetBytesPerRow(buffer),
                        space:colorSpace,bitmapInfo:CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else{return false}
                let bounds=CGRect(x:0,y:0,width:width,height:height)
                context.setFillColor(CGColor(srgbRed:0.065,green:0.065,blue:0.065,alpha:1))
                context.fill(bounds)
                let t=min(1,Double(index)/18)
                let ease=1-pow(1-t,3)
                let scale=CGFloat(0.94+0.06*ease)
                let rect=CGRect(x:(bounds.width-bounds.width*scale)/2,y:(bounds.height-bounds.height*scale)/2-24*CGFloat(1-ease),width:bounds.width*scale,height:bounds.height*scale)
                context.interpolationQuality=t>=1 ? .none:.high
                context.draw(image,in:rect)
                return true
            }
            guard rendered,adaptor.append(buffer,withPresentationTime:CMTime(value:Int64(index),timescale:fps)) else{throw writer.error ?? SpyderCardPolicy.Failure.encoding}
        }
        try Task.checkCancellation()
        writer.endSession(atSourceTime:CMTime(value:Int64(frames),timescale:fps))
        input.markAsFinished()
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else{throw writer.error ?? SpyderCardPolicy.Failure.encoding}
        let attrs=try FileManager.default.attributesOfItem(atPath:url.path)
        guard let size=attrs[.size] as? NSNumber,size.int64Value>0,size.int64Value<=50*1024*1024 else{throw SpyderCardPolicy.Failure.limit}
        try FileManager.default.setAttributes([.protectionKey:FileProtectionType.complete],ofItemAtPath:url.path)
        finished=true
    }
}
#endif
