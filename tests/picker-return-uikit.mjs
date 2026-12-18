// Actual old/new container code, real UIKit/WK. Transport/keyboard frames are
// controlled fixtures; this is not a reproduction on TN's physical iPhone.
import fs from 'node:fs';import os from 'node:os';import path from 'node:path';import cp from 'node:child_process';import assert from 'node:assert/strict';
const root=path.resolve(new URL('..',import.meta.url).pathname);
const read=p=>fs.readFileSync(new URL('../'+p,import.meta.url),'utf8').replaceAll('\r\n','\n');
const current=read('ios/App/App/SceneDelegate.swift');
const old=read('tests/fixtures/ios15-build13-container.swift');
const actual=current.slice(0,current.indexOf('\nclass SceneDelegate:')).replace('import Capacitor','');
assert(old.includes("('rooom-keyboard-open', (enabled))"));
assert(actual.includes("('rooom-keyboard-open', (\\(enabled)))"));
assert(!/\.reload\(|removeFromSuperview|makeKeyAndVisible/.test(actual),'Repair must retain the page/view');
const stub=String.raw`
import UIKit
import WebKit
import PhotosUI
final class TestConfig { let serverURL=URL(string:"https://rooom-test2.web.app")! }
final class TestBridge { let webView:WKWebView?=WKWebView();let config=TestConfig() }
class CAPBridgeViewController:UIViewController {
 let bridge:TestBridge?=TestBridge()
 override func loadView(){view=bridge!.webView!;capacitorDidLoad()}
 func capacitorDidLoad(){}
 override func viewDidAppear(_ animated:Bool){super.viewDidAppear(animated);bridge?.webView?.becomeFirstResponder()}
}
final class OwnedResponder:UIView {override var canBecomeFirstResponder:Bool {true}}
`;
const harness=String.raw`
enum ProbeFailure:Error {case check(String)}
@main final class ProbeApp:UIResponder,UIApplicationDelegate {
 var window:UIWindow?
 let controller=RooomKeyboardContainerViewController()
 var failures:[String]=[]
 func application(_ application:UIApplication,didFinishLaunchingWithOptions options:[UIApplication.LaunchOptionsKey:Any]?=nil)->Bool {
  window=UIWindow(frame:UIScreen.main.bounds);window!.rootViewController=controller;window!.makeKeyAndVisible()
  DispatchQueue.main.async {Task {@MainActor in do{try await self.run()}catch{self.failures.append(String(describing:error))};self.finish()}}
  return true
 }
 @MainActor func js(_ web:WKWebView,_ code:String)async throws->Any? {try await withCheckedThrowingContinuation {c in web.evaluateJavaScript(code){v,e in if let e {c.resume(throwing:e)}else{c.resume(returning:v)}}}}
 func check(_ ok:Bool,_ label:String)throws {if !ok{throw ProbeFailure.check(label)}}
 @MainActor func pause()async {try? await Task.sleep(nanoseconds:100_000_000)}
 @MainActor func frame(_ y:CGFloat){NotificationCenter.default.post(name:UIResponder.keyboardWillChangeFrameNotification,object:nil,userInfo:[UIResponder.keyboardFrameEndUserInfoKey:CGRect(x:0,y:y,width:390,height:controller.view.bounds.height),UIResponder.keyboardAnimationDurationUserInfoKey:0])}
 @MainActor func run()async throws {
  let bridge=controller.children[0] as! CAPBridgeViewController,web=bridge.bridge!.webView!
  web.loadHTMLString("<html><body style='background:#19884a'><textarea id='draft'>keep this draft</textarea><div id='preview'>selected-photo</div></body></html>",baseURL:URL(string:"https://rooom-test2.web.app"))
  var ready=false
  for _ in 0..<50 {if (try? await js(web,"!!document.getElementById('draft')")) as? Bool == true{ready=true;break};await pause()}
  try check(ready,"inline page ready")
  let initial=controller.view.bounds.height
  for cycle in 0..<3 {
   __BEGIN__
   let picker=UIViewController();picker.modalPresentationStyle = .fullScreen;picker.view.backgroundColor = .white
   await withCheckedContinuation {c in controller.present(picker,animated:true){c.resume()}}
   // Public picker search-keyboard notification delivered while the app's
   // underlying view is covered; full-height frame catches a zero-height bug.
   frame(0);controller.view.layoutIfNeeded();await pause()
   let covered=web.bounds.height
   _ = try await js(web,"document.getElementById('preview').dataset.received='yes';true")
   await withCheckedContinuation {c in picker.dismiss(animated:true){c.resume()}}
   __RETURN__
   await pause();await pause();controller.view.layoutIfNeeded()
   __ASSERT__
   let state=try await js(web,"({draft:document.getElementById('draft').value,received:document.getElementById('preview').dataset.received,keyboard:document.documentElement.classList.contains('rooom-keyboard-open')})") as! [String:Any]
   try check(state["draft"] as? String == "keep this draft" && state["received"] as? String == "yes","same page/draft/attachment survives cycle \(cycle)")
   __CSS__
  }
  __OWNED__
 }
 func finish(){
  let report:[String:Any]=["ok":failures.isEmpty,"failures":failures,"scope":"Actual extracted container, real UIKit modal and WK view, synthetic keyboard notification and return transport; no app switch/reload/backend/ad requests. Not physical PHPicker selection acceptance."]
  let folder=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0];try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
  try? JSONSerialization.data(withJSONObject:report).write(to:folder.appendingPathComponent("report.json"))
 }
}
`;
function program(baseline){
 return stub+(baseline?old:actual)+harness
 .replace('__BEGIN__',baseline?'':'controller.imagePickerWillOpen()')
 .replace('__RETURN__',baseline?'':'controller.imagePickerDidReturn()')
 .replace('__ASSERT__',baseline?'try check(covered < 1 && web.bounds.height < 1,"positive control: build13 collapses on foreign frame")':'try check(covered > initial-1 && web.bounds.height > initial-1,"return restores visible canvas without app switching")')
 .replace('__CSS__',baseline?'':'try check(state["keyboard"] as? Bool == false,"native keyboard CSS clears")')
 .replace('__OWNED__',baseline?'':String.raw`let responder=OwnedResponder(frame:CGRect(x:0,y:0,width:1,height:1));web.addSubview(responder);try check(responder.becomeFirstResponder(),"owned focus");frame(controller.view.bounds.height-240);controller.view.layoutIfNeeded();await pause();try check(abs(web.bounds.height-(initial-240))<1,"owned keyboard still resizes");frame(controller.view.bounds.height+1);controller.view.layoutIfNeeded();await pause();try check(web.bounds.height>initial-1,"owned keyboard close restores");responder.removeFromSuperview()`);
}
if(process.platform!=='darwin'){assert(program(true).includes('positive control'));assert(program(false).includes('imagePickerDidReturn'));console.log('Probe extraction PASS; UIKit execution requires macOS');process.exit(0);}
const run=(cmd,args,timeout=120000)=>{const r=cp.spawnSync(cmd,args,{encoding:'utf8',timeout,maxBuffer:8e6});assert.equal(r.status,0,`${cmd} ${JSON.stringify(args)}\n${r.error?.message||''}\n${r.stdout}\n${r.stderr}`);return r.stdout.trim();};
const tmp=fs.mkdtempSync(path.join(os.tmpdir(),'rooom-picker-return-'));
const sdk=run('xcrun',['--sdk','iphonesimulator','--show-sdk-path']);
const devices=JSON.parse(run('xcrun',['simctl','list','devices','available','--json']));
const device=Object.values(devices.devices).flat().filter(d=>d.isAvailable!==false&&d.name.includes('iPhone')).sort((a,b)=>Number(b.state==='Booted')-Number(a.state==='Booted'))[0];assert(device);
const booted=device.state==='Booted';let started=false;
try{
 for(const baseline of [true,false]){
  const label=baseline?'baseline':'fixed',bundle='com.rooom.offline.pickerreturn.'+label,app=path.join(tmp,label+'.app'),swift=path.join(tmp,label+'.swift');fs.mkdirSync(app);fs.writeFileSync(swift,program(baseline));
  fs.writeFileSync(path.join(app,'Info.plist'),`<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>${bundle}</string><key>CFBundleExecutable</key><string>Probe</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1.0</string><key>MinimumOSVersion</key><string>15.0</string><key>UIDeviceFamily</key><array><integer>1</integer></array><key>UILaunchScreen</key><dict/></dict></dict></plist>`.replace('</dict></dict></plist>','</dict></plist>'));
  run('xcrun',['swiftc','-swift-version','5','-parse-as-library','-target',`${process.arch==='arm64'?'arm64':'x86_64'}-apple-ios15.0-simulator`,'-sdk',sdk,swift,'-o',path.join(app,'Probe')]);
  if(!booted&&!started){run('xcrun',['simctl','boot',device.udid]);started=true;run('xcrun',['simctl','bootstatus',device.udid,'-b'],240000);}
  run('xcrun',['simctl','install',device.udid,app]);
  try{
   run('xcrun',['simctl','launch',device.udid,bundle]);const data=run('xcrun',['simctl','get_app_container',device.udid,bundle,'data']),report=path.join(data,'Documents/report.json'),deadline=Date.now()+45000;
   while(!fs.existsSync(report)&&Date.now()<deadline)await new Promise(r=>setTimeout(r,200));assert(fs.existsSync(report),'No probe report');
   const result=JSON.parse(fs.readFileSync(report));console.log(label,JSON.stringify(result));assert.equal(result.ok,true,JSON.stringify(result));
  }finally{cp.spawnSync('xcrun',['simctl','terminate',device.udid,bundle]);run('xcrun',['simctl','uninstall',device.udid,bundle]);}
 }
}finally{if(started)cp.spawnSync('xcrun',['simctl','shutdown',device.udid]);}
