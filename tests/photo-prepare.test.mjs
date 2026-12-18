import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import cp from 'node:child_process';
const scene=fs.readFileSync('ios/App/App/SceneDelegate.swift','utf8').replaceAll('\r\n','\n');
const start=scene.indexOf('    static func prepare(_ url: URL, index: Int)');
assert(start>0);let i=scene.indexOf('{',start),depth=1,end=i+1;
while(depth){if(scene[end]==='{')depth++;if(scene[end]==='}')depth--;end++;}
const prepare=scene.slice(start,end);
test('actual photo pipeline downsamples before bridging and serializes provider files',()=>{
 assert.match(prepare,/CGImageSourceCreateThumbnailAtIndex/);
 assert.match(prepare,/kCGImageSourceThumbnailMaxPixelSize: 1280/);
 assert.doesNotMatch(scene,/UIImage\(contentsOfFile|loadObject\(ofClass: UIImage/);
 assert.match(scene,/self\.load\(results, index: index \+ 1/);
 assert.match(scene,/defer \{ try\? FileManager.default.removeItem\(at: temporary\) \}/);
});
test('real ImageIO: high resolution, orientation, metadata stripping, invalid file',{
 skip:process.platform!=='darwin'?'Requires Apple ImageIO; unsigned iOS compilation is a separate CI check':false
},()=>{
 const folder=fs.mkdtempSync(path.join(os.tmpdir(),'rooom-photo-'));
 const source=`import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers
typealias UIColor = NSColor
enum Photos {\n${prepare}\n}
let folder=URL(fileURLWithPath:CommandLine.arguments[1])
let url=folder.appendingPathComponent("source.jpg")
let ctx=CGContext(data:nil,width:6000,height:4000,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.setFillColor(NSColor.red.cgColor);ctx.fill(CGRect(x:0,y:0,width:6000,height:4000))
let target=CGImageDestinationCreateWithURL(url as CFURL,UTType.jpeg.identifier as CFString,1,nil)!
CGImageDestinationAddImage(target,ctx.makeImage()!,[kCGImagePropertyOrientation:6,kCGImagePropertyGPSDictionary:[kCGImagePropertyGPSLatitude:35.0]] as CFDictionary)
precondition(CGImageDestinationFinalize(target))
let result=Photos.prepare(url,index:0)!
let data=Data(base64Encoded:result["base64"] as! String)!
precondition(data.count<=1024*1024 && result["type"] as! String == "image/jpeg")
let output=CGImageSourceCreateWithData(data as CFData,nil)!
let p=CGImageSourceCopyPropertiesAtIndex(output,0,nil)! as NSDictionary
precondition(p[kCGImagePropertyPixelWidth] as! Int == 853)
precondition(p[kCGImagePropertyPixelHeight] as! Int == 1280)
precondition(p[kCGImagePropertyGPSDictionary] == nil)
let bad=folder.appendingPathComponent("invalid");try! Data("bad".utf8).write(to:bad)
precondition(Photos.prepare(bad,index:1) == nil)
print("ImageIO photo preparation PASS")
`;
 try{
  const file=path.join(folder,'main.swift'),binary=path.join(folder,'probe');fs.writeFileSync(file,source);
  for(const [cmd,args] of [['swiftc',[file,'-o',binary]],[binary,[folder]]]){
   const r=cp.spawnSync(cmd,args,{encoding:'utf8',timeout:60000});assert.equal(r.status,0,r.stderr||r.stdout||r.error?.message);
  }
 }finally{fs.rmSync(folder,{recursive:true,force:true});}
});
