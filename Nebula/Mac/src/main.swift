import Cocoa
import Metal
import QuartzCore
import IOSurface
import CoreVideo
import ServiceManagement
// The remembered sky lives in the user's own Application Support folder; everything the app needs is inside the app.
let DIR=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Nebula")
try? FileManager.default.createDirectory(at:DIR,withIntermediateDirectories:true)
let DEBUG=ProcessInfo.processInfo.environment["NEBULA_DEBUG"] != nil   // status.txt and photos, for development only
func stop(_ title:String,_ text:String)->Never{let a=NSAlert();a.messageText=title;a.informativeText=text;NSApplication.shared.setActivationPolicy(.regular);NSApp.activate(ignoringOtherApps:true);a.runModal();exit(1)}
if MTLCreateSystemDefaultDevice()?.supportsFamily(.apple7) != true{stop("Nebula needs a Mac with Apple silicon","This Mac's graphics chip can't draw it.")}
let ARGS=CommandLine.arguments,D=UserDefaults(suiteName:"Nebula") ?? .standard
let lib:MTLLibrary={if let u=Bundle.main.url(forResource:"nebula",withExtension:"metallib"),let l=try? DEV.makeLibrary(URL:u){return l};stop("Nebula is damaged","Please download it again and replace the copy in Applications.")}()
let BENCH=ARGS.count>2&&ARGS[1]=="bench" ? Double(ARGS[2]) : nil     // bench <secs> [script]: hidden-ish test window, prints the numbers
let SCRIPT=ARGS.count>3 ? ARGS[3] : ""
// Only one sky at a time: a second copy steps aside.
if BENCH==nil,let me=Bundle.main.bundleIdentifier,NSRunningApplication.runningApplications(withBundleIdentifier:me).contains(where:{$0.processIdentifier != getpid()}){exit(0)}
// Start again with a clean scene (screen size, star count or black holes changed): a tiny helper waits for this copy to end, then opens the app.
func restart()->Never{let p=Process();p.executableURL=URL(fileURLWithPath:"/bin/sh");p.arguments=["-c","while kill -0 \"$0\" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$1\"",String(getpid()),Bundle.main.bundlePath];try? p.run();exit(0)}
let app=NSApplication.shared;app.setActivationPolicy(.accessory)
struct Opt{let key:String;let title:String;let choices:[String];let def:Int}
let OPTS=[Opt(key:"stars",title:"Stars",choices:["10k","25k","50k"],def:0),Opt(key:"bh",title:"Black holes at start",choices:["0","1","2","3","4","5"],def:3),Opt(key:"neb",title:"Nebula brightness",choices:["1","2","3","4","5"],def:2),
 Opt(key:"tw",title:"Twinkle",choices:["Off","Low","High"],def:2),Opt(key:"ev",title:"Comets and flares",choices:["Off","Rare","Normal","Often"],def:3),Opt(key:"ts",title:"Time speed",choices:["Slow","Normal","Fast","Very fast"],def:0),Opt(key:"rate",title:"Frames per second",choices:["30","60"],def:0),Opt(key:"rest",title:"Rest behind windows",choices:["Off","On"],def:1)]
func sval(_ o:Opt)->Int{let v=D.object(forKey:"nebula."+o.key)==nil ? o.def : D.integer(forKey:"nebula."+o.key);return max(0,min(o.choices.count-1,v))}
func opt(_ k:String)->Int{sval(OPTS.first{$0.key==k}!)}
func readTune(){tune=Tune(stars:[10240,24576,50176][opt("stars")],bh:opt("bh"),neb:opt("neb"),tw:opt("tw"),ev:opt("ev"),ts:opt("ts"),fps:opt("rate"))}
readTune()
let VARS=ProcessInfo.processInfo.environment["VARS"].map{$0.components(separatedBy:",")} ?? ["","sky lens","lens","cloud","far","star","light","sky lens cloud","cloud far star light lens","sky lens cloud far star light","slow"]
let PAIRS=ProcessInfo.processInfo.environment["NOPAIRS"]==nil
let GONE=0.01,EDGE=48.0,FRESH=1.0   // sky rests when under 1% shows; draws 48 points past every window edge; hidden parts refresh once a second
// The parts of a screen that windows leave open, as up to four boxes (top-left origin), and how much shows.
func open(_ W:Double,_ H:Double,_ top:Double,_ rs:[CGRect])->(boxes:[CGRect],share:Double){
 let xs=Set([0,W]+rs.flatMap{[max(0,min(W,$0.minX)),max(0,min(W,$0.maxX))]}).sorted(),ys=Set([top,H]+rs.flatMap{[max(top,min(H,$0.minY)),max(top,min(H,$0.maxY))]}).sorted();var cols:[CGRect]=[],area=0.0
 for a in 0..<xs.count-1{var lo=H,hi=0.0;for b in 0..<ys.count-1{let p=CGPoint(x:(xs[a]+xs[a+1])/2,y:(ys[b]+ys[b+1])/2);if rs.contains(where:{$0.contains(p)}){continue};lo=min(lo,ys[b]);hi=max(hi,ys[b+1]);area+=(xs[a+1]-xs[a])*(ys[b+1]-ys[b])}
  if hi>lo&&xs[a+1]-xs[a]>=1{cols.append(CGRect(x:xs[a],y:lo<=top ? 0 : lo,width:xs[a+1]-xs[a],height:hi-(lo<=top ? 0 : lo)))}}
 let all=CGRect(x:0,y:0,width:W,height:H);var out:[CGRect]=[]
 for c in cols{let g=c.insetBy(dx:-EDGE,dy:-EDGE).intersection(all);if let l=out.last,l.intersects(g),l.union(g).width*l.union(g).height<=(l.width*l.height+g.width*g.height)*1.15{out[out.count-1]=l.union(g)}else{out.append(g)}}
 while out.count>4{var best=0,cost=Double.infinity;for i in 0..<out.count-1{let u=out[i].union(out[i+1]),k=u.width*u.height-out[i].width*out[i].height-out[i+1].width*out[i+1].height;if k<cost{cost=k;best=i}};out[best]=out[best].union(out[best+1]);out.remove(at:best+1)}
 return (out,area/(W*(H-top)))}
func cpuSecs()->Double{var r=rusage();getrusage(RUSAGE_SELF,&r);return Double(r.ru_utime.tv_sec+r.ru_stime.tv_sec)+Double(r.ru_utime.tv_usec+r.ru_stime.tv_usec)/1e6}

// one picture we own; macOS shows it directly. Marked sRGB, which is how the old drawing layer's colours were read too.
struct Pic{let s:IOSurface,t:MTLTexture
 init(_ w:Int,_ h:Int){let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false);d.usage=[.renderTarget];d.storageMode = .shared
  // losslessly compressed pictures cost the graphics chip about half as much to write; plain ones are the fallback
  for f in [kCVPixelFormatType_Lossless_32BGRA,kCVPixelFormatType_32BGRA]{var pb:CVPixelBuffer?;CVPixelBufferCreate(nil,w,h,f,[kCVPixelBufferIOSurfacePropertiesKey:[:],kCVPixelBufferMetalCompatibilityKey:true] as CFDictionary,&pb)
   guard let p=pb,let r=CVPixelBufferGetIOSurface(p)?.takeUnretainedValue(),let x=DEV.makeTexture(descriptor:d,iosurface:r,plane:0) else{continue}
   // sRGB given as standard numbers: the same colours on screen, without macOS decoding a colour profile for every picture shown
   CVBufferSetAttachment(p,kCVImageBufferColorPrimariesKey,kCVImageBufferColorPrimaries_ITU_R_709_2,.shouldPropagate);CVBufferSetAttachment(p,kCVImageBufferTransferFunctionKey,kCVImageBufferTransferFunction_sRGB,.shouldPropagate);s=unsafeBitCast(r,to:IOSurface.self);t=x;return}
  fatalError("no picture memory")}}
final class Wall:NSObject{
 let win:NSWindow,layer=CALayer(),screen:NSScreen;var scene:Scene,link:CADisplayLink?,flow=0.0,want=true,wakeUntil=0.0,last=0.0,fps=0.0,rate:Float=0,url:URL?,gaps:[Double]=[],covered=0.0,frames=0,boxes:[CGRect]?=nil,whole:[Double]=[],pics:[Pic]=[],pw=0,ph=0,late=0,allUntil=0.0,drawn=0.0,f0=0,d0=0.0,act:NSObjectProtocol?
 init(_ s:NSScreen,_ i:Int){screen=s;let f=s.frame
  win=NSWindow(contentRect:f,styleMask:.borderless,backing:.buffered,defer:false);win.collectionBehavior=[.canJoinAllSpaces,.stationary,.ignoresCycle];win.ignoresMouseEvents=true;win.backgroundColor = .black
  if BENCH != nil{win.level=SCRIPT.contains("low") ? NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopWindow))-1) : .floating;win.alphaValue=0.02}else{win.level=NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopWindow)))}
  let dpr=s.backingScaleFactor;layer.isOpaque=true;layer.actions=["contents":NSNull()];layer.contentsScale=dpr;pw=Int(f.width*dpr);ph=Int(f.height*dpr)
  url=BENCH==nil ? DIR.appendingPathComponent("scene-\(i)") : nil
  scene=Scene(w:Float(f.width),h:Float(f.height),dpr:Float(dpr),lib:lib,saved:url);super.init()
  let v=NSView(frame:NSRect(origin:.zero,size:f.size));v.wantsLayer=true;v.layer=layer;win.contentView=v;win.setFrame(f,display:true);flow=1;paint();let c0=scene.parcel();scene.send();queue[0].1=c0;c0.waitUntilCompleted();show();win.orderFront(nil)
  link=v.displayLink(target:self,selector:#selector(tick(_:)));setRate(30);link!.add(to:.main,forMode:.common)}
 func setRate(_ r:Float){if r==rate{return};rate=r;link?.preferredFrameRateRange=CAFrameRateRange(minimum:r,maximum:r,preferred:r)}
 var awake:Bool{want||CACurrentMediaTime()<wakeUntil||scene.grabbed}
 func wake(){if awake,link?.isPaused==true{last=0;woke=CACurrentMediaTime();link?.isPaused=false};if awake,act==nil{act=ProcessInfo.processInfo.beginActivity(options:[.userInitiatedAllowingIdleSystemSleep,.latencyCritical],reason:"moving sky")}}
 var woke=0.0,lastReal=0.0,lastRender=0.0
 @objc func tick(_ l:CADisplayLink){let now=l.targetTimestamp,real=CACurrentMediaTime();if BENCH==nil&&last>0&&now-last>0.05{hitches.append(String(format:"gap %.0f real %.0f sinceWake %.2f prevRender %.0f grabbed %d late %.0f slow %@",(now-last)*1000,(real-lastReal)*1000,real-woke,lastRender,scene.grabbed ? 1 : 0,(real-now)*1000,slowest.map{"\($0.key)=\(Int($0.value))"}.joined(separator:",")));if hitches.count>30{hitches.removeFirst()}};lastReal=real;if !slowest.isEmpty{slowest=[:]};defer{lastRender=(CACurrentMediaTime()-real)*1000};let ms=last==0 ? Double(1/rate) : min(0.1,now-last);if last>0{gaps.append((now-last)*1000);if BENCH==nil&&gaps.count>300{gaps.removeFirst(150)};fps=fps*0.95+0.05/max(0.001,now-last)};last=now
  owed+=ms;ticks+=1;show();if !queue.isEmpty{return}
  if ease==0&&(!awake){l.isPaused=true;fps=0;owed=0;ticks=0;if let a=act{ProcessInfo.processInfo.endActivity(a);act=nil};return}
  // Untouched sky: two frames are drawn in one trip to the graphics chip and shown one after the other. Under your hand: one at a time.
  let n=PAIRS&&(!scene.live)&&tune.ts==0&&ease==1&&awake ? 2 : 1,sec=owed/Double(ticks);owed=0;ticks=0
  for _ in 0..<n{// ease in over about two seconds, ease out over about one and a half; never a jolt
   ease=max(0,min(1,ease+(awake ? sec/1.2 : -sec/1.5)));flow=ease*ease*(3-2*ease)
   scene.move(sec:sec,flow:scene.grabbed ? max(flow,0.6) : flow);paint()}
  let c=scene.parcel();scene.send();for i in queue.indices{queue[i].1=c}
  setRate(scene.live ? 60 : tune.fps==1 ? 60 : 30)}
 var ease=1.0,owed=0.0,ticks=0,queue:[(Int,MTLCommandBuffer?)]=[]
 // Show the next finished picture (drawn at least one frame ago, so it can never tear).
 func show(){if queue.isEmpty{return};let (id,b)=queue.removeFirst();if let b=b,b.status.rawValue<MTLCommandBufferStatus.completed.rawValue{late+=1;b.waitUntilCompleted()};layer.contents=pics[id].s;shown=id}
 // Draw into a picture nobody is using.
 func paint(){autoreleasepool{
  var id=pics.indices.first{i in i != shown && !queue.contains{$0.0==i} && !pics[i].s.isInUse} ?? -1;if id<0{if pics.count<7{pics.append(Pic(pw,ph));whole.append(-1e9);id=pics.count-1}else{return}}
  let tex=pics[id].t
  // each picture keeps its hidden parts; any picture whose hidden parts are a second old is drawn whole
  let t=CACurrentMediaTime();var only:[MTLScissorRect]?=nil
  if let b=boxes,t>allUntil,NSEvent.pressedMouseButtons==0,t-whole[id]<FRESH{let k=layer.contentsScale;only=b.compactMap{let x=max(0,Int($0.minX*k)),y=max(0,Int($0.minY*k)),x2=min(pw,Int(ceil($0.maxX*k))),y2=min(ph,Int(ceil($0.maxY*k)));return x2>x&&y2>y ? MTLScissorRect(x:x,y:y,width:x2-x,height:y2-y) : nil}}
  if only?.isEmpty==true{only=nil}   // fully covered: draw a clean whole picture; an empty list would paint over the old one without clearing it
  if only==nil{whole[id]=t};drawn+=only.map{$0.reduce(0){$0+Double($1.width*$1.height)}/Double(pw*ph)} ?? 1
  if ab{scene.old=frames&1==0};if SCRIPT.contains("layers"){let i=frames%VARS.count;scene.kind=i;scene.skip=VARS[i]};let c=scene.parcel();scene.draw(tex,c,only:only);if proof{check(tex,c,id,only != nil)};queue.append((id,nil));frames+=1}}
 var shown = -1
 // bench proof: does each picture still hold the same hidden part (a strip at x=1000) as the last time it was drawn whole?
 var ab=false,proof=false,kept=0,lost=0,lum=0,sums:[Int:Int]=[:]
 func check(_ t:MTLTexture,_ c:MTLCommandBuffer,_ id:Int,_ part:Bool){let b=DEV.makeBuffer(length:400*4*400,options:.storageModeShared)!,e=c.makeBlitCommandEncoder()!;e.copy(from:t,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(x:Int(1000*layer.contentsScale),y:400,z:0),sourceSize:MTLSize(width:400,height:400,depth:1),to:b,destinationOffset:0,destinationBytesPerRow:1600,destinationBytesPerImage:640000);e.endEncoding()
  c.addCompletedHandler{_ in let p=b.contents().bindMemory(to:UInt8.self,capacity:640000);var h=5381,l=0;for i in 0..<640000{h=h &* 33 &+ Int(p[i]);if i&3 != 3{l+=Int(p[i])}};DispatchQueue.main.async{if part,self.sums[id] != nil{if self.sums[id]==h{self.kept+=1}else{self.lost+=1}};self.sums[id]=h;self.lum=l}}}
 func local(_ p:NSPoint)->(Float,Float){(Float(p.x-screen.frame.minX),Float(screen.frame.maxY-p.y))}
}
var walls=NSScreen.screens.enumerated().map{Wall($0.element,$0.offset)}
var asleep=false,holding=false
func wallAt(_ p:NSPoint)->Wall?{walls.first{$0.screen.frame.contains(p)}}
// ---- windows on top ----
var slowest:[String:Double]=[:],hitches:[String]=[]
func timed<T>(_ n:String,_ f:()->T)->T{let t=CACurrentMediaTime();let r=f();slowest[n]=max(slowest[n] ?? 0,(CACurrentMediaTime()-t)*1000);return r}
func windows()->[CGRect]{timed("windows"){windows0()}}
func windows0()->[CGRect]{((CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]]) ?? []).compactMap{w in if (w[kCGWindowLayer as String] as? Int ?? 1) != 0||(w[kCGWindowAlpha as String] as? Double ?? 1)<0.05{return nil};guard let b=w[kCGWindowBounds as String] as? [String:CGFloat] else{return nil};return CGRect(dictionaryRepresentation:b as CFDictionary)}}
typealias ListIDs=@convention(c)(CGWindowListOption,CGWindowID)->Unmanaged<CFArray>?
let listIDs:ListIDs?=dlsym(dlopen(nil,RTLD_NOW),"CGWindowListCreate").map{unsafeBitCast($0,to:ListIDs.self)}
var lastIDs:[Int]=[],skipped=0
func sameWindows()->Bool{guard let a=listIDs?([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID)?.takeRetainedValue() else{return false};let ids=(0..<CFArrayGetCount(a)).map{Int(bitPattern:CFArrayGetValueAtIndex(a,$0))};let same=ids==lastIDs;lastIDs=ids;return same}
func glance(){if skipped<2&&sameWindows(){skipped+=1;for w in walls{w.wake()};return};look()}
func look(){skipped=0;timed("look"){look0()}}
func look0(){if BENCH != nil{return};let rs=asleep ? [] : windows(),mainH=NSScreen.screens[0].frame.maxY
 for w in walls{let f=w.screen.frame,o=CGRect(x:f.minX,y:mainH-f.maxY,width:f.width,height:f.height),bar=max(0,f.maxY-w.screen.visibleFrame.maxY)
  let v=open(f.width,f.height,bar,rs.filter{$0.intersects(o)}.map{$0.offsetBy(dx:-o.minX,dy:-o.minY)});w.covered=1-v.share
  w.want = !asleep&&v.share>GONE;w.boxes = opt("rest")==0||v.share>0.98 ? nil : v.boxes;w.wake()}}
// a window may be on the move: draw the whole sky and look again soon, so whatever gets uncovered is already moving
var lookedAt=0.0
func stir(_ after:Double){let n=CACurrentMediaTime();for w in walls{w.allUntil=max(w.allUntil,n+after)};if n-lookedAt>0.08{lookedAt=n;look()}}
// ---- mouse: click and drag to pull, double-click for a black hole, Command-click for a galaxy ----
var seen=0,pulls=0,gals=0,holes=0   // what the mouse did, for status.txt
func clicked(_ e:NSEvent){seen+=1;let p=NSEvent.mouseLocation,mainH=NSScreen.screens[0].frame.maxY;guard let w=wallAt(p) else{return}
 for r in windows() where r.contains(CGPoint(x:p.x,y:mainH-p.y)){return}
 let q=w.local(p);w.wakeUntil=CACurrentMediaTime()+8
 if e.modifierFlags.contains(.command){gals+=1;w.scene.galaxy(q.0,q.1)}else if e.modifierFlags.contains(.option){w.scene.event(Int.random(in:0...1))}else{w.scene.down(q.0,q.1,CACurrentMediaTime());holding=w.scene.grabbed;if holding{pulls+=1}else{holes+=1};watchHold()};w.wake()}
func letGo(){if holding{holding=false;for w in walls{if w.scene.grabbed{w.scene.up();w.wakeUntil=CACurrentMediaTime()+8}}}}
func watchHold(){DispatchQueue.main.asyncAfter(deadline:.now()+0.1){if !holding{return};if NSEvent.pressedMouseButtons&1==0{letGo()}else{watchHold()}}}
var mons:[Any?]=[]
if BENCH==nil{mons.append(NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.leftMouseUp,.leftMouseDragged]){e in switch e.type{case .leftMouseDown:clicked(e);stir(0.6);case .leftMouseUp:letGo();stir(1);for d in [0.3,0.7]{DispatchQueue.main.asyncAfter(deadline:.now()+d){look()}};default:if !holding{stir(0.6)}else if holding,let w=walls.first(where:{$0.scene.grabbed}){let q=w.local(NSEvent.mouseLocation);w.scene.move(q.0,q.1)}}})
 let nc=NSWorkspace.shared.notificationCenter
 for n in [NSWorkspace.screensDidSleepNotification,NSWorkspace.sessionDidResignActiveNotification]{nc.addObserver(forName:n,object:nil,queue:.main){_ in asleep=true;look();saveAll()}}
 for n in [NSWorkspace.screensDidWakeNotification,NSWorkspace.sessionDidBecomeActiveNotification]{nc.addObserver(forName:n,object:nil,queue:.main){_ in asleep=false;look()}}
 for n in [NSWorkspace.didActivateApplicationNotification,NSWorkspace.didHideApplicationNotification,NSWorkspace.didTerminateApplicationNotification,NSWorkspace.activeSpaceDidChangeNotification]{nc.addObserver(forName:n,object:nil,queue:.main){_ in stir(1);for d in [0.3,0.7]{DispatchQueue.main.asyncAfter(deadline:.now()+d){look()}}}}
 let t=Timer.scheduledTimer(withTimeInterval:0.4,repeats:true){_ in if !asleep{glance()}};t.tolerance=0.1
 if DEBUG{let t2=Timer.scheduledTimer(withTimeInterval:10,repeats:true){_ in status()};t2.tolerance=3}
 let t3=Timer.scheduledTimer(withTimeInterval:600,repeats:true){_ in saveAll()};t3.tolerance=60
 // screen size changed: remember everything and start fresh
 let sizes=NSScreen.screens.map{$0.frame};NotificationCenter.default.addObserver(forName:NSApplication.didChangeScreenParametersNotification,object:nil,queue:.main){_ in DispatchQueue.main.asyncAfter(deadline:.now()+3){if !NSScreen.screens.isEmpty&&NSScreen.screens.map({$0.frame}) != sizes{saveAll();restart()}}}
 look()}
func saveAll(){for w in walls{if let u=w.url{w.scene.save(u)}}}
var photoKeep:DispatchSourceSignal?
// self-test (kill -USR1): the same wake + pull a real click makes, for 3 seconds, without touching the mouse
signal(SIGUSR1,SIG_IGN);let selfT=DispatchSource.makeSignalSource(signal:SIGUSR1,queue:.main);selfT.setEventHandler{let w=walls[0],W=Float(w.screen.frame.width),H=Float(w.screen.frame.height);w.wakeUntil=CACurrentMediaTime()+8;w.scene.down(W*0.4,H*0.5,CACurrentMediaTime());w.wake();for i in 1...180{DispatchQueue.main.asyncAfter(deadline:.now()+Double(i)/60){if i<180{w.scene.move(W*0.4+Float(i)*2,H*0.5)}else{w.scene.up();w.wakeUntil=CACurrentMediaTime()+3}}}};selfT.resume()
if DEBUG{
// kill -USR2: photograph our own wallpaper window as macOS shows it, into now.png (no screen-recording permission needed for one's own window)
typealias Shoot=@convention(c)(CGRect,CGWindowListOption,CGWindowID,CGWindowImageOption)->Unmanaged<CGImage>?
signal(SIGUSR2,SIG_IGN);let photo=DispatchSource.makeSignalSource(signal:SIGUSR2,queue:.main);photo.setEventHandler{guard let f=dlsym(dlopen(nil,RTLD_NOW),"CGWindowListCreateImage"),let i=unsafeBitCast(f,to:Shoot.self)(.null,.optionIncludingWindow,CGWindowID(walls[0].win.windowNumber),[.boundsIgnoreFraming])?.takeRetainedValue() else{return};try? NSBitmapImageRep(cgImage:i).representation(using:.png,properties:[:])?.write(to:DIR.appendingPathComponent("now.png"))};photo.resume();photoKeep=photo}
signal(SIGTERM,SIG_IGN);let term=DispatchSource.makeSignalSource(signal:SIGTERM,queue:.main);term.setEventHandler{saveAll();exit(0)};term.resume()
var lastCPU=cpuSecs(),lastAt=CACurrentMediaTime()
func status(){defer{for w in walls{w.f0=w.frames;w.d0=w.drawn}};let c=cpuSecs(),n=CACurrentMediaTime();let s=walls.map{w->String in let g=w.gaps.sorted();return String(format:"{\"fps\":%.1f,\"flow\":%.2f,\"covered\":%.2f,\"drawnPerFrame\":%.2f,\"gapMax\":%.1f,\"bh\":%d,\"heavy\":%d,\"halos\":\"%@\",\"runHours\":%.2f,\"comets\":%d,\"cpuPct\":%.2f,\"clicks\":%d,\"pulls\":%d,\"holes\":%d,\"galaxies\":%d,\"frames\":%d,\"late\":%d,\"pics\":%d}",w.fps,w.flow,w.covered,w.frames>w.f0 ? (w.drawn-w.d0)/Double(w.frames-w.f0) : 0,g.last ?? 0,w.scene.Hs.filter{$0.bh}.count,w.scene.Hs.count,w.scene.halos.map{String(format:"%.2f",w.scene.strength($0))}.joined(separator:" "),w.scene.run/3600,w.scene.comets.count,(c-lastCPU)/(n-lastAt)*100,seen,pulls,holes,gals,w.frames,w.late,w.pics.count)}.joined(separator:"\n")+"\n"+hitches.joined(separator:"\n");lastCPU=c;lastAt=n;try? s.write(to:DIR.appendingPathComponent("status.txt"),atomically:true,encoding:.utf8)}
// ---- settings: menu-bar star and one small window ----
final class SettingsUI:NSObject{var win:NSWindow?
 @objc func changed(_ s:NSSegmentedControl){let o=OPTS[s.tag];D.set(s.selectedSegment,forKey:"nebula."+o.key);let old=tune;readTune();for w in walls{w.scene.nextEv=w.scene.clock+w.scene.evGap()};look()
  if old.stars != tune.stars||old.bh != tune.bh{for w in walls{if let u=w.url{try? FileManager.default.removeItem(at:u.appendingPathExtension("json"))}};restart()}}
 @objc func login(_ b:NSButton){let s=SMAppService.mainApp;do{if b.state == .on{try s.register()}else{try s.unregister()}}catch{NSAlert(error:error).runModal()};b.state=s.status == .enabled ? .on : .off;if s.status == .requiresApproval{SMAppService.openSystemSettingsLoginItems()}}
 @objc func quit(){saveAll();exit(0)}
 @objc func open(){if win==nil{let w=NSWindow(contentRect:NSRect(x:0,y:0,width:440,height:420),styleMask:[.titled,.closable,.fullSizeContentView],backing:.buffered,defer:false);w.titlebarAppearsTransparent=true;w.titleVisibility = .hidden;w.isMovableByWindowBackground=true;w.isReleasedWhenClosed=false;w.appearance=NSAppearance(named:.darkAqua)
   let fx=NSVisualEffectView();fx.material = .hudWindow;fx.blendingMode = .behindWindow;fx.state = .active;w.contentView=fx
   let icon=NSImageView(image:NSImage(systemSymbolName:"sparkles",accessibilityDescription:nil)!);icon.symbolConfiguration=NSImage.SymbolConfiguration(pointSize:22,weight:.regular);icon.contentTintColor=NSColor(calibratedRed:0.85,green:0.78,blue:1,alpha:1)
   let title=NSTextField(labelWithString:"Nebula");title.font=NSFont.systemFont(ofSize:20,weight:.semibold);let sub=NSTextField(labelWithString:"Live space wallpaper");sub.font=NSFont.systemFont(ofSize:12);sub.textColor = .secondaryLabelColor
   let ts=NSStackView(views:[title,sub]);ts.orientation = .vertical;ts.alignment = .leading;ts.spacing=1;let head=NSStackView(views:[icon,ts]);head.spacing=10
   var rows:[[NSView]]=[];for(i,o) in OPTS.enumerated(){let l=NSTextField(labelWithString:o.title);l.font=NSFont.systemFont(ofSize:13);l.textColor = .secondaryLabelColor;let sc=NSSegmentedControl(labels:o.choices,trackingMode:.selectOne,target:self,action:#selector(changed(_:)));sc.tag=i;sc.selectedSegment=sval(o);rows.append([l,sc])}
   let grid=NSGridView(views:rows);grid.rowSpacing=12;grid.columnSpacing=18;grid.column(at:0).xPlacement = .trailing;grid.rowAlignment = .firstBaseline
   let log=NSButton(checkboxWithTitle:"Open at login",target:self,action:#selector(login(_:)));log.state=SMAppService.mainApp.status == .enabled ? .on : .off
   let foot=NSTextField(wrappingLabelWithString:"On an empty part of the desktop: drag to pull stars, double-click for a black hole, Command-click for a galaxy.\nChanges apply right away. Stars and black holes restart the scene.");foot.font=NSFont.systemFont(ofSize:11);foot.textColor = .tertiaryLabelColor
   let st=NSStackView(views:[head,grid,log,foot]);st.orientation = .vertical;st.alignment = .leading;st.spacing=20;st.edgeInsets=NSEdgeInsets(top:38,left:28,bottom:24,right:28);st.translatesAutoresizingMaskIntoConstraints=false
   fx.addSubview(st);NSLayoutConstraint.activate([st.leadingAnchor.constraint(equalTo:fx.leadingAnchor),st.trailingAnchor.constraint(equalTo:fx.trailingAnchor),st.topAnchor.constraint(equalTo:fx.topAnchor),st.bottomAnchor.constraint(equalTo:fx.bottomAnchor)]);w.setContentSize(NSSize(width:st.fittingSize.width+24,height:st.fittingSize.height));w.center();win=w}
  NSApp.activate(ignoringOtherApps:true);win?.makeKeyAndOrderFront(nil)}}
let settingsUI=SettingsUI();var statusItem:NSStatusItem?
if BENCH==nil{statusItem=NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength);if let b=statusItem!.button{let im=NSImage(systemSymbolName:"sparkles",accessibilityDescription:"Nebula");im?.isTemplate=true;b.image=im};let menu=NSMenu();let mi=NSMenuItem(title:"Settings…",action:#selector(SettingsUI.open),keyEquivalent:",");mi.target=settingsUI;menu.addItem(mi);menu.addItem(.separator());let qi=NSMenuItem(title:"Quit Nebula",action:#selector(SettingsUI.quit),keyEquivalent:"q");qi.target=settingsUI;menu.addItem(qi);statusItem!.menu=menu}
// ---- measuring ----
if SCRIPT=="boxes"{let W=5120.0,H=1440.0;func R(_ x:Double,_ y:Double,_ w:Double,_ h:Double)->CGRect{CGRect(x:x,y:y,width:w,height:h)}
 for (n,a) in [("nothing on top",[]),("fully tiled",[R(0,30,1280,1410),R(1280,30,2560,1410),R(3840,30,1280,1410)]),("middle open",[R(0,30,1280,1410),R(3840,30,1280,1410)]),("one floating window",[R(1500,300,1200,800)]),("two holes",[R(0,30,1000,1410),R(1600,30,1500,1410),R(4000,30,1120,1410)]),("8 pt gap",[R(0,30,2556,1410),R(2564,30,2556,1410)])] as [(String,[CGRect])]{let o=open(W,H,30,a);print(n,String(format:"open %.3f",o.share),o.boxes.map{"\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))"})};exit(0)}
if SCRIPT=="list"{func t(_ n:String,_ f:()->Void){let a=CACurrentMediaTime();for _ in 0..<200{f()};print(n,(CACurrentMediaTime()-a)*5,"ms")};t("full window scan"){_=windows0()};t("quick check"){_=sameWindows()};print("same twice:",sameWindows(),lastIDs.count);exit(0)}
if let secs=BENCH{let w=walls[0];walls=[w];DispatchQueue.main.asyncAfter(deadline:.now()+3){w.gaps=[];w.scene.timing=true;w.scene.gpuMs=0;let f0=w.frames,c0=cpuSecs(),t0=CACurrentMediaTime()
  if SCRIPT.contains("drag"){w.scene.down(2500,700,t0);var a=0.0;Timer.scheduledTimer(withTimeInterval:0.008,repeats:true){_ in a+=0.008;w.scene.move(2500+300*Float(sin(a)),700+150*Float(sin(a*1.7)))}}
  if SCRIPT.contains("rest"){w.want=false}
  if SCRIPT.contains("half"){w.boxes=open(Double(w.screen.frame.width),Double(w.screen.frame.height),30,[CGRect(x:0,y:30,width:2560,height:1410)]).boxes}
  if SCRIPT.contains("ab"){w.ab=true;DispatchQueue.main.asyncAfter(deadline:.now()+secs-0.1){let v=w.scene.ab.map{$0.sorted()};func p(_ i:Int,_ f:Double)->Double{v[i][Int(Double(v[i].count)*f)]};func m(_ i:Int)->Double{v[i].reduce(0,+)/Double(v[i].count)};print(String(format:"AB live, alternating frames: before mean %.3f median %.3f | now mean %.3f median %.3f | now/before %.0f%% %.0f%%",m(0),p(0,0.5),m(1),p(1,0.5),m(1)/m(0)*100,p(1,0.5)/p(0,0.5)*100),w.boxes?.map{"\(Int($0.width))x\(Int($0.height))"} ?? ["whole sky"])}}
  if SCRIPT.contains("layers"){DispatchQueue.main.asyncAfter(deadline:.now()+secs-0.1){for (i,k) in VARS.enumerated(){let v=w.scene.ab[i].sorted();print("LIVE",k=="" ? "whole" : "without "+k,String(format:"mean %.3f median %.3f p25 %.3f",v.reduce(0,+)/Double(v.count),v[v.count/2],v[v.count/4]))}}}
  if SCRIPT.contains("proof"){w.proof=true;DispatchQueue.main.asyncAfter(deadline:.now()+secs-0.2){print("hidden part kept, frames:",w.kept,"changed:",w.lost,"brightness of hidden part",w.lum)}}
  if SCRIPT.contains("cycle"){var log:[String]=[],prev=(w.scene.camT,CACurrentMediaTime()),mx=0.0,ps=0.0;Timer.scheduledTimer(withTimeInterval:0.25,repeats:true){_ in let n=CACurrentMediaTime(),v=(w.scene.camT-prev.0)/(n-prev.1);prev=(w.scene.camT,n);mx=max(mx,abs(v-ps));ps=v;log.append(String(format:"%.1fs speed %.2f%@",n-t0,v,w.link!.isPaused ? " stopped" : ""))}
   DispatchQueue.main.asyncAfter(deadline:.now()+1){w.want=false};DispatchQueue.main.asyncAfter(deadline:.now()+5){w.want=true;w.wake()};DispatchQueue.main.asyncAfter(deadline:.now()+secs-0.3){print(log.joined(separator:"\n"))}}
  DispatchQueue.main.asyncAfter(deadline:.now()+secs){let t=CACurrentMediaTime()-t0,g=w.gaps,s=g.sorted();var un=0;for i in 1..<max(2,g.count) where i<g.count&&abs(g[i]-g[i-1])>5{un+=1}
   print(String(format:"%@ fps %.1f | CPU %.2f%% of a core | GPU %.2f ms per second (%.3f per frame) | gap median %.1f max %.1f, uneven %.1f%% of %d",SCRIPT.isEmpty ? "quiet" : SCRIPT,Double(w.frames-f0)/t,(cpuSecs()-c0)/t*100,w.scene.gpuMs/t,w.scene.gpuMs/Double(max(1,w.frames-f0)),s.isEmpty ? 0 : s[s.count/2],s.last ?? 0,g.isEmpty ? 0 : Double(un)/Double(g.count)*100,g.count),"late",w.late,"pictures",w.pics.count);exit(0)}}}
if BENCH==nil,!D.bool(forKey:"nebula.welcomed"){D.set(true,forKey:"nebula.welcomed");DispatchQueue.main.async{settingsUI.open()}}   // first time: show the settings
app.run()
