#if SPYDER_MESSENGER_V2
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

struct SpyderCardRenderLabels {
    let local: String
    let contact: String
    let scan: String
    let nfc: String
    let site: String
}
struct SpyderCardArtwork {
    typealias C=SpyderCardPolicy
    let content:SpyderSpacePolicy.Content
    let person:C.Person
    let target:C.Target?
    let options:C.Options
    let photo:UIImage?
    let labels:SpyderCardRenderLabels
}
private struct CardPalette {
    let bg:UIColor
    let panel:UIColor
    let ink:UIColor
    let muted:UIColor
    let accent:UIColor
    let onAccent:UIColor
    static func color(_ hex:String)->UIColor{
        let v=UInt32(hex.dropFirst(),radix:16) ?? 0
        return UIColor(red:CGFloat((v>>16)&255)/255,green:CGFloat((v>>8)&255)/255,blue:CGFloat(v&255)/255,alpha:1)
    }
    static func luminance(_ hex:String)->Double{
        let v=UInt32(hex.dropFirst(),radix:16) ?? 0
        func channel(_ b:UInt32)->Double{let c=Double(b)/255;return c<=0.04045 ? c/12.92 : pow((c+0.055)/1.055,2.4)}
        return 0.2126*channel((v>>16)&255)+0.7152*channel((v>>8)&255)+0.0722*channel(v&255)
    }
    init(_ art:SpyderCardArtwork){
        let template=art.options.theme.template(for:art.content)
        let values:(String,String,String,String,String)
        switch template{
        case .obsidian:values=("#101114","#202125","#F6F6F6","#B9BAC0","#E2E5EA")
        case .pure:values=("#FAF9F7","#FFFFFF","#222222","#64605B","#2C2B2A")
        case .atmosphere:values=("#EAE5F5","#FAF7FF","#282239","#605573","#6545A6")
        case .corporate:values=("#EFF3F9","#FFFFFF","#142741","#536278","#234F8F")
        case .creator:values=("#FFF1E9","#FFFAF7","#2B2024","#6D5159","#A62B4D")
        case .executive:values=("#101012","#1D1D20","#FAF9FA","#BBBCC2","#D92D2B")
        }
        var b=values.0,p=values.1,i=values.2,m=values.3,a=values.4
        if art.options.theme == .site{
            let design=art.content.design ?? .init()
            let dark=design.profileTheme == .dark || (design.profileTheme == .system && art.options.systemDark)
            let light=design.profileTheme == .light || (design.profileTheme == .system && !art.options.systemDark)
            if dark{b="#111215";p="#202125";i="#FAFAFA";m="#BDBEC5"}
            if light{b="#F4F4F5";p="#FFFFFF";i="#17171A";m="#56575D";if template == .obsidian{a="#30323A"}}
            if let custom=art.content.studio?.primaryColor,SpyderSpacePolicy.color(custom){
                b=custom;let isDark=Self.luminance(custom)<0.179
                p=isDark ? "#202125":"#FFFFFF";i=isDark ? "#FFFFFF":"#17171A";m=isDark ? "#DFDFDF":"#444444"
            }
            switch design.accent{
            case .template:break
            case .red:a="#C3292A"
            case .blue:a="#275FBD"
            case .violet:a="#7050B7"
            case .green:a="#176C52"
            case .gold:a="#EAC480"
            case .mono:a="#35363A"
            }
            if let custom=art.content.studio?.accentColor,SpyderSpacePolicy.color(custom){a=custom}
        }
        // Enforce readable text against arbitrary primary color. The website
        // custom palette belongs only to the content, not to app chrome.
        let backgroundLuma=Self.luminance(b),inkLuma=Self.luminance(i)
        if (max(backgroundLuma,inkLuma)+0.05)/(min(backgroundLuma,inkLuma)+0.05)<4.5 {
            i=backgroundLuma<0.179 ? "#FFFFFF":"#000000";m=i
        }
        bg=Self.color(b);panel=Self.color(p);ink=Self.color(i);muted=Self.color(m);accent=Self.color(a)
        onAccent=Self.luminance(a)<0.179 ? .white:.black
    }
}

enum SpyderCardRenderer {
    typealias C=SpyderCardPolicy
    enum Side {case front,back}
    private static let ci=CIContext(options:[.cacheIntermediates:false])
    private static func renderer(_ size:CGSize)->UIGraphicsImageRenderer{
        let format=UIGraphicsImageRendererFormat()
        format.scale=1;format.opaque=true;format.preferredRange = .standard
        return UIGraphicsImageRenderer(size:size,format:format)
    }
    private static func text(_ value:String,rect:CGRect,size:CGFloat,minimum:CGFloat=10,weight:UIFont.Weight = .regular,
                             color:UIColor,lines:Int=1,alignment:NSTextAlignment = .left){
        guard !value.isEmpty,rect.width>0,rect.height>0 else{return}
        let paragraph=NSMutableParagraphStyle();paragraph.alignment=alignment
        paragraph.lineBreakMode=lines>1 ? .byTruncatingTail:.byTruncatingTail
        let value=value.replacingOccurrences(of:"\t",with:" ")
        var fontSize=size
        var attributes:[NSAttributedString.Key:Any]=[:]
        while true{
            let font=UIFont.systemFont(ofSize:fontSize,weight:weight)
            attributes=[.font:font,.foregroundColor:color,.paragraphStyle:paragraph]
            let measured=(value as NSString).boundingRect(with:CGSize(width:rect.width,height:.greatestFiniteMagnitude),options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:attributes,context:nil)
            if (measured.height<=min(rect.height,font.lineHeight*CGFloat(lines)+2) && measured.width<=rect.width) || fontSize<=minimum {break}
            fontSize=max(minimum,fontSize-1)
        }
        let height=min(rect.height,UIFont.systemFont(ofSize:fontSize,weight:weight).lineHeight*CGFloat(lines)+3)
        let draw=CGRect(x:rect.minX,y:rect.minY,width:rect.width,height:height)
        (value as NSString).draw(with:draw,options:[.usesLineFragmentOrigin,.usesFontLeading,.truncatesLastVisibleLine],attributes:attributes,context:nil)
    }
    private static func fill(_ rect:CGRect,_ color:UIColor){color.setFill();UIRectFill(rect)}
    private static func rounded(_ rect:CGRect,_ radius:CGFloat,_ color:UIColor){color.setFill();UIBezierPath(roundedRect:rect,cornerRadius:radius).fill()}
    private static func brand(rect:CGRect,palette:CardPalette){
        let markRect=CGRect(x:rect.minX,y:rect.minY,width:22,height:22)
        if let logo=UIImage(named:"SpyderLaunchLogo")?.withTintColor(palette.ink,renderingMode:.alwaysOriginal){
            drawFit(logo,in:markRect)
        }
        text("Spyder Card",rect:CGRect(x:rect.minX+28,y:rect.minY+1,width:rect.width-28,height:23),size:13,weight:.semibold,color:palette.ink)
    }
    private static func drawFit(_ image:UIImage,in rect:CGRect){
        guard image.size.width>0,image.size.height>0 else{return}
        let scale=min(rect.width/image.size.width,rect.height/image.size.height)
        image.draw(in:CGRect(x:rect.midX-image.size.width*scale/2,y:rect.midY-image.size.height*scale/2,width:image.size.width*scale,height:image.size.height*scale))
    }
    private static func avatar(_ art:SpyderCardArtwork,rect:CGRect,palette:CardPalette){
        let path=UIBezierPath(ovalIn:rect)
        guard let ctx=UIGraphicsGetCurrentContext() else{return}
        ctx.saveGState();path.addClip();fill(rect,palette.panel)
        if let photo=art.photo,photo.size.width>0,photo.size.height>0{
            let scale=max(rect.width/photo.size.width,rect.height/photo.size.height)
            photo.draw(in:CGRect(x:rect.midX-photo.size.width*scale/2,y:rect.midY-photo.size.height*scale/2,width:photo.size.width*scale,height:photo.size.height*scale))
        }else{
            text(String(art.person.name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(1)).uppercased(),rect:CGRect(x:rect.minX,y:rect.minY+rect.height*0.24,width:rect.width,height:rect.height*0.60),size:rect.height*0.40,minimum:15,weight:.semibold,color:palette.ink,alignment:.center)
        }
        ctx.restoreGState()
        palette.accent.setStroke();path.lineWidth=1.5;path.stroke()
    }
    private static func qrMatrix(_ target:C.Target)throws->CGImage{
        let filter=CIFilter.qrCodeGenerator()
        filter.message=Data(target.url.absoluteString.utf8);filter.correctionLevel="M"
        guard let result=filter.outputImage,let matrix=ci.createCGImage(result,from:result.extent.integral),
              matrix.width==matrix.height,(21...177).contains(matrix.width) else{throw C.Failure.encoding}
        return matrix
    }
    /// Integer modules, white four-module quiet zone, no overlaid brand,
    /// distortion, inversion, interpolation or destructive cropping.
    static func qrImage(_ target:C.Target,pixels:Int=768)throws->UIImage{
        let matrix=try qrMatrix(target)
        let step=pixels/(matrix.width+8)
        guard step>=3 else{throw C.Failure.limit}
        let side=(matrix.width+8)*step
        return renderer(CGSize(width:side,height:side)).image{context in
            fill(CGRect(x:0,y:0,width:side,height:side),.white)
            context.cgContext.interpolationQuality = .none
            let rect=CGRect(x:4*step,y:4*step,width:matrix.width*step,height:matrix.height*step)
            UIImage(cgImage:matrix).draw(in:rect)
        }
    }
    private static func drawQR(_ matrix:CGImage,in rect:CGRect,scale:CGFloat)throws{
        guard scale>0,let context=UIGraphicsGetCurrentContext() else{throw C.Failure.encoding}
        let step=Int(floor(min(rect.width,rect.height)*scale/CGFloat(matrix.width+8)))
        guard step>=3 else{throw C.Failure.limit}
        let full=CGFloat((matrix.width+8)*step)/scale
        let x=(rect.midX*scale-CGFloat((matrix.width+8)*step)/2).rounded()/scale
        let y=(rect.midY*scale-CGFloat((matrix.width+8)*step)/2).rounded()/scale
        let quiet=CGFloat(4*step)/scale,body=CGFloat(matrix.width*step)/scale
        fill(CGRect(x:x,y:y,width:full,height:full),.white)
        context.saveGState();context.interpolationQuality = .none;context.setShouldAntialias(false)
        UIImage(cgImage:matrix).draw(in:CGRect(x:x+quiet,y:y+quiet,width:body,height:body))
        context.restoreGState()
    }
    /// One logical grid, rendered into both virtual and production-size print
    /// files. Print mode includes 3mm bleed with content inset from trim.
    static func card(_ art:SpyderCardArtwork,side:Side,printMode:Bool=false)throws->UIImage{
        let paper=art.options.paper
        let output=printMode ? CGSize(width:paper.pixelWidth,height:paper.pixelHeight):CGSize(width:856,height:540)
        let logicalWidth:CGFloat=420
        let bleed:CGFloat=printMode ? CGFloat(paper.bleedMM/paper.widthMM)*logicalWidth:0
        let trimHeight=printMode ? logicalWidth*CGFloat(paper.heightMM/paper.widthMM):logicalWidth*540/856
        let scale=output.width/(logicalWidth+bleed*2)
        let sy=output.height/(trimHeight+bleed*2)
        let palette=CardPalette(art)
        let matrix=try art.target.map(qrMatrix)
        var problem:Error?
        let image=renderer(output).image{render in
            let ctx=render.cgContext
            fill(CGRect(origin:.zero,size:output),palette.bg)
            ctx.saveGState()
            // QR must remain square in device pixels; use uniform scale and
            // center the small rounding difference in the physical trim.
            let unit=min(scale,sy)
            ctx.translateBy(x:((output.width-(logicalWidth+bleed*2)*unit)/2+bleed*unit).rounded(),y:((output.height-(trimHeight+bleed*2)*unit)/2+bleed*unit).rounded())
            ctx.scaleBy(x:unit,y:unit)
            let rect=CGRect(x:0,y:0,width:logicalWidth,height:trimHeight)
            do{
                try paint(art,side:side,palette:palette,rect:rect,matrix:matrix,scale:unit)
            }catch{problem=error}
            ctx.restoreGState()
        }
        if let problem{throw problem}
        return image
    }
    private static func paint(_ art:SpyderCardArtwork,side:Side,palette:CardPalette,rect:CGRect,matrix:CGImage?,scale:CGFloat)throws{
        let h=rect.height,w=rect.width
        let margin:CGFloat=22
        let theme=art.options.theme.template(for:art.content)
        // Functional decorative geometry is only part of the user's chosen
        // card template; no artwork is borrowed from a proprietary product.
        if theme == .executive || theme == .corporate{
            fill(CGRect(x:0,y:0,width:7,height:h),palette.accent)
        }else{
            fill(CGRect(x:margin,y:h-12,width:w-2*margin,height:3),palette.accent)
        }
        brand(rect:CGRect(x:margin,y:margin,width:210,height:24),palette:palette)
        switch side{
        case .front:
            let photoRect=CGRect(x:w-margin-76,y:margin+16,width:76,height:76)
            avatar(art,rect:photoRect,palette:palette)
            let top:CGFloat=margin+42
            let contentW=w-margin*2-90
            text(art.person.name,rect:CGRect(x:margin,y:top,width:contentW,height:68),size:33,minimum:17,weight:.bold,color:palette.ink,lines:2)
            if let role=art.person.role{text(role,rect:CGRect(x:margin,y:top+69,width:w-2*margin,height:31),size:14,minimum:11,weight:.medium,color:palette.ink,lines:2)}
            if let org=art.person.organization{text(org,rect:CGRect(x:margin,y:top+101,width:w-2*margin,height:25),size:13,minimum:10,color:palette.ink,lines:1)}
            let address=art.target.map{$0.url.absoluteString} ?? art.labels.local
            text(address,rect:CGRect(x:margin,y:h-34,width:w-margin*2,height:20),size:11,minimum:9,color:palette.ink)
        case .back:
            let qrSide=min(136,h-100)
            let leftW=matrix == nil ? w-margin*2:w-2*margin-qrSide-16
            let start:CGFloat=margin+38
            text(art.labels.contact,rect:CGRect(x:margin,y:start,width:leftW,height:22),size:15,weight:.semibold,color:palette.ink)
            text(art.person.name,rect:CGRect(x:margin,y:start+26,width:leftW,height:46),size:21,minimum:12,weight:.bold,color:palette.ink,lines:2)
            if let phone=art.person.phone{text(phone,rect:CGRect(x:margin,y:start+76,width:leftW,height:23),size:13,minimum:10,color:palette.ink)}
            if let email=art.person.email{text(email,rect:CGRect(x:margin,y:start+101,width:leftW,height:35),size:13,minimum:10,color:palette.ink,lines:2)}
            if let matrix{
                try drawQR(matrix,in:CGRect(x:w-margin-qrSide,y:start,width:qrSide,height:qrSide),scale:scale)
                text(art.labels.scan,rect:CGRect(x:w-margin-qrSide,y:start+qrSide+3,width:qrSide,height:18),size:10,minimum:8,color:palette.ink,alignment:.center)
            }else{
                text(art.labels.local,rect:CGRect(x:margin,y:h-37,width:w-2*margin,height:17),size:11,minimum:9,color:palette.ink)
            }
        }
    }
    static func pdf(_ art:SpyderCardArtwork)throws->Data{
        let paper=art.options.paper
        let front=try card(art,side:.front,printMode:true),back=try card(art,side:.back,printMode:true)
        guard front.cgImage?.width==paper.pixelWidth,front.cgImage?.height==paper.pixelHeight,
              back.cgImage?.width==paper.pixelWidth,back.cgImage?.height==paper.pixelHeight,
              let a=front.jpegData(compressionQuality:0.98),let b=back.jpegData(compressionQuality:0.98) else{throw C.Failure.encoding}
        return try C.printPDF(paper:paper,front:a,back:b)
    }
    /// Real pixel dimensions for common social layouts. QR remains a true
    /// raster with integer modules rather than a scaled decorative screenshot.
    static func poster(_ art:SpyderCardArtwork)throws->UIImage{
        let format=art.options.social
        let size=CGSize(width:format.width,height:format.height)
        let palette=CardPalette(art)
        let matrix=try art.target.map(qrMatrix)
        var problem:Error?
        let cardImage=try card(art,side:.front)
        let output=renderer(size).image{_ in
            let w=size.width,h=size.height
            fill(CGRect(origin:.zero,size:size),palette.bg)
            let wide=format == .wide
            let margin:CGFloat=wide ? 50:64
            let cardWidth=wide ? w*0.56:format == .square ? w*0.72:w-2*margin
            let cardHeight=cardWidth*540/856
            let cardY=wide ? (h-cardHeight)/2:format == .square ? h*0.15:h*0.19
            let cardRect=CGRect(x:wide ? margin:(w-cardWidth)/2,y:cardY,width:cardWidth,height:cardHeight)
            // Brand in the upper safe area of a social post.
            text("Spyder Card",rect:CGRect(x:margin,y:wide ? 36:56,width:w-2*margin,height:64),size:wide ? 30:42,weight:.semibold,color:palette.ink)
            rounded(cardRect.insetBy(dx:-3,dy:-3),24,palette.accent.withAlphaComponent(0.40))
            if let ctx=UIGraphicsGetCurrentContext(){
                ctx.saveGState();UIBezierPath(roundedRect:cardRect,cornerRadius:24).addClip();cardImage.draw(in:cardRect);ctx.restoreGState()
            }
            if wide{
                let rightX=cardRect.maxX+24
                let qrSide=min(w-rightX-margin,CGFloat(285))
                if let matrix{
                    do{try drawQR(matrix,in:CGRect(x:rightX,y:116,width:qrSide,height:qrSide),scale:1)}catch{problem=error}
                    text(art.labels.scan,rect:CGRect(x:rightX,y:116+qrSide+18,width:qrSide,height:62),size:28,minimum:17,weight:.medium,color:palette.ink,lines:2,alignment:.center)
                }else{text(art.labels.local,rect:CGRect(x:rightX,y:240,width:qrSide,height:90),size:25,minimum:16,color:palette.ink,lines:3,alignment:.center)}
            }else{
                let footerY=max(cardRect.maxY+30,h*0.72)
                let qrSide=min(w*0.23,max(122,h-footerY-70))
                if let matrix{
                    do{try drawQR(matrix,in:CGRect(x:w-margin-qrSide,y:footerY,width:qrSide,height:qrSide),scale:1)}catch{problem=error}
                    text(art.labels.scan,rect:CGRect(x:margin,y:footerY+8,width:w-2*margin-qrSide-24,height:100),size:33,minimum:20,weight:.semibold,color:palette.ink,lines:2)
                    if let target=art.target{
                        text(target.url.absoluteString,rect:CGRect(x:margin,y:footerY+95,width:w-2*margin-qrSide-24,height:90),size:20,minimum:14,color:palette.ink,lines:2)
                    }
                }else{text(art.labels.local,rect:CGRect(x:margin,y:footerY+8,width:w-2*margin,height:90),size:32,minimum:20,weight:.medium,color:palette.ink,lines:2)}
            }
        }
        if let problem{throw problem};return output
    }
}
#endif
