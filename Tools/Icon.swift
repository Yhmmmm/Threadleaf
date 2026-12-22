import AppKit

let folder = URL(fileURLWithPath:CommandLine.arguments[1])
for size in [16,32,128,256,512] {
    for scale in 1...2 {
        let pixels = size * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:pixels,pixelsHigh:pixels,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        let context = NSGraphicsContext(bitmapImageRep:rep)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let c = context.cgContext
        c.scaleBy(x:CGFloat(pixels)/1024,y:CGFloat(pixels)/1024)
        let tile = NSBezierPath(roundedRect:NSRect(x:78,y:78,width:868,height:868),xRadius:201,yRadius:201)
        let dark = NSColor(srgbRed:0.025,green:0.16,blue:0.23,alpha:1)
        let teal = NSColor(srgbRed:0.035,green:0.53,blue:0.51,alpha:1)
        c.saveGState()
        c.setShadow(offset:CGSize(width:0,height:-13),blur:30,color:NSColor.black.withAlphaComponent(0.35).cgColor)
        dark.setFill()
        tile.fill()
        c.restoreGState()
        NSGradient(starting:dark,ending:teal)!.draw(in:tile,angle:67)
        let leaf = NSBezierPath()
        leaf.move(to:NSPoint(x:454,y:467))
        leaf.curve(to:NSPoint(x:780,y:779),controlPoint1:NSPoint(x:441,y:704),controlPoint2:NSPoint(x:615,y:762))
        leaf.curve(to:NSPoint(x:454,y:467),controlPoint1:NSPoint(x:770,y:578),controlPoint2:NSPoint(x:655,y:450))
        NSColor(srgbRed:0.6,green:1,blue:0.72,alpha:1).setFill()
        leaf.fill()
        let stem = NSBezierPath()
        stem.move(to:NSPoint(x:340,y:308))
        stem.line(to:NSPoint(x:340,y:672))
        stem.move(to:NSPoint(x:340,y:354))
        stem.line(to:NSPoint(x:583,y:597))
        stem.lineWidth = 53
        stem.lineCapStyle = .round
        NSColor.white.setStroke()
        stem.stroke()
        for y in [305,672] {
            let circle = NSBezierPath(ovalIn:NSRect(x:267,y:CGFloat(y)-73,width:146,height:146))
            NSColor.white.setFill()
            circle.fill()
            teal.setFill()
            NSBezierPath(ovalIn:NSRect(x:310,y:CGFloat(y)-30,width:60,height:60)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let filename = "icon_\(size)x\(size)" + (scale == 2 ? "@2x":"") + ".png"
        try rep.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent(filename))
    }
}
