// Makes the app icon from art/sky.png. Usage: swift icon.swift sky.png out.iconset
import Cocoa
import CoreImage
let a=CommandLine.arguments,src=CIImage(contentsOf:URL(fileURLWithPath:a[1]))!
let lit=src.applyingFilter("CIExposureAdjust",parameters:["inputEV":1.1]).applyingFilter("CIColorControls",parameters:["inputSaturation":1.2])
let sky=CIContext().createCGImage(lit,from:src.extent)!
try! FileManager.default.createDirectory(atPath:a[2],withIntermediateDirectories:true)
for (name,px) in [("16x16",16),("16x16@2x",32),("32x32",32),("32x32@2x",64),("128x128",128),("128x128@2x",256),("256x256",256),("256x256@2x",512),("512x512",512),("512x512@2x",1024)]{
 let c=CGContext(data:nil,width:px,height:px,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
 let s=CGFloat(px),r=CGRect(x:s*0.1,y:s*0.1,width:s*0.8,height:s*0.8)
 c.interpolationQuality = .high;c.addPath(CGPath(roundedRect:r,cornerWidth:s*0.18,cornerHeight:s*0.18,transform:nil));c.clip();c.draw(sky,in:r)
 try! NSBitmapImageRep(cgImage:c.makeImage()!).representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:a[2]+"/icon_\(name).png"))}
