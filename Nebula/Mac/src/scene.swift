import Cocoa
import Metal
import QuartzCore
import simd
typealias V2=SIMD2<Float>;typealias V4=SIMD4<Float>
@inline(__always) func rnd()->Float{Float.random(in:0..<1)}
func drand()->Double{Double.random(in:0..<1)}
let GX=64,GY=36,MAXH=54,Gc:Float=0.18
struct Star{var a:V4;var b:V4}
final class Body:Codable{var x:Float=0,y:Float=0,z:Float=0,vx:Float=0,vy:Float=0,vz:Float=0,m:Float=300,bh=false,wd=false,age:Float=0,temp:Float=rnd(),spin:Float=rnd()<0.5 ? 1 : -1,sz:Float=1,flare:Float = -1,dead=false,dive=rnd()<0.1
 var px:Float=0,py:Float=0,pz:Float=0,pvx:Float=0,pvy:Float=0
 init(){};func size(){sz=0.7+cbrtf(m)*0.42};func mark(){px=x;py=y;pz=z;pvx=vx;pvy=vy}}
struct Halo:Codable{var x:Float,y:Float,R:Float,born:Double,life:Double,pa:Float,inc:Float,z:Float,tw:Float}   // seconds of running time
struct Saved:Codable{var w:Float,h:Float,np:Int,clock:Double,run:Double,simT:Double,camT:Double,hs:[Body],halos:[Halo],clouds:[[Float]]}
struct Tune{var stars=10240,bh=3,neb=2,tw=2,ev=3,ts=0,fps=0}
var tune=Tune()
// ---- noise, same as before ----
let PERM:[UInt8]={var p=(0..<256).map{UInt8($0)};p.shuffle();return p}()
let RAND:[Float]=(0..<256).map{_ in rnd()}
func noise(_ X:Float,_ Y:Float)->Float{let fx=floorf(X),fy=floorf(Y),x=Int(fx)&255,y=Int(fy)&255,xf=X-fx,yf=Y-fy
 func P(_ i:Int)->Int{Int(PERM[i&255])};let p0=P(y),p1=P(y+1),a=RAND[P(x+p0)],b=RAND[P(((x+1)&255)+p0)],c=RAND[P(x+p1)],e=RAND[P(((x+1)&255)+p1)],u=xf*xf*(3-2*xf),v=yf*yf*(3-2*yf);return a+(b-a)*u+(c-a)*v+(a-b-c+e)*u*v}
func fbm(_ X0:Float,_ Y0:Float,_ o:Int)->Float{var X=X0,Y=Y0,t:Float=0,a:Float=0.5;for _ in 0..<o{t+=a*noise(X,Y);X=X*2.03+3.1;Y=Y*2.03+1.7;a*=0.5};return t}
// ---- where in the world, and the real sky above it ----
let LOC:(Double,Double)=TZLL[TimeZone.current.identifier] ?? (40,Double(TimeZone.current.secondsFromGMT())/240)
let D2R=Double.pi/180,NHs:Double=LOC.0>=0 ? 1 : -1,SPAN=180-abs(LOC.0)
func fmod360(_ x:Double)->Double{let r=x.truncatingRemainder(dividingBy:360);return r<0 ? r+360 : r}
let LST0=fmod360(280.46061837+360.98564736629*(Date().timeIntervalSince1970/86400+2440587.5-2451545)+LOC.1)
func galBand(_ X:Double,_ Y:Double,_ DG:Double)->Double{let dx=(X-DG/2)*NHs,dy=Y-DG/2,r=hypot(dx,dy),d=(90-r/(DG/2)*SPAN)*NHs*D2R,a=(LST0-atan2(dx,dy)/D2R)*D2R,AG=192.85948*D2R,G=27.12825*D2R
 let sb=sin(d)*sin(G)+cos(d)*cos(G)*cos(a-AG),b=asin(max(-1,min(1,sb)))/D2R;let l=fmod360(122.93192-atan2(cos(d)*sin(a-AG),sin(d)*cos(G)-cos(d)*sin(G)*cos(a-AG))/D2R+180)-180
 return exp(-b*b/(242*(1+0.35*sin(l*D2R*3))))}
struct BG{var h:(Float,Float,Float,Float,Float,Float,Float,Float)=(0,0,0,0,0,0,0,0);var c1:(V4,V4,V4,V4,V4,V4,V4)=(.zero,.zero,.zero,.zero,.zero,.zero,.zero);var c2:(V4,V4,V4,V4,V4,V4,V4)=(.zero,.zero,.zero,.zero,.zero,.zero,.zero)}
struct Heavy{var h=[V4](repeating:.zero,count:80);   // 64 bodies (place, mass, hole?), then 64 depths, laid out as the shader reads them
 mutating func depth(_ i:Int,_ v:Float){h[64+i/4][i%4]=v}
 func bytes(_ f:(UnsafeRawPointer,Int)->Void){h.withUnsafeBytes{f($0.baseAddress!,1280)}}}
struct Pt{var x,y,z,m,sz,vx,vy,vz:Float;var bh,dead:Bool;init(_ b:Body){x=b.x;y=b.y;z=b.z;m=b.m;sz=b.sz;vx=b.vx;vy=b.vy;vz=b.vz;bh=b.bh;dead=b.dead}}
struct Quad{var a:V4,b:V4,c:V4}
let DEV=MTLCreateSystemDefaultDevice()!

let SLOW=Float(ProcessInfo.processInfo.environment["SLOW"] ?? "") ?? 0.053   // everyday speed of the stars
let CAM:Float=0.1                       // how much the view itself drifts (1 slid the whole sky about 7 points a second)
final class Scene{
 let W:Float,H:Float,dpr:Float,DG:Int,NP:Int,NFIX:Int,pxW:Int,pxH:Int,T:Float=0.6
 let q:MTLCommandQueue,P:[String:MTLRenderPipelineState],K:[String:MTLComputePipelineState]
 var nEnc=0,nCell:UInt32=0,mass:[MTLBuffer],S:[MTLBuffer],grid:[MTLBuffer],fld:MTLBuffer,far:MTLBuffer,nFar=0,bgT:[MTLTexture],cloudT:[MTLTexture]=[],cloudR:[[Float]]=[],grainT:MTLTexture,old=false,timing=false,cb:MTLCommandBuffer?
 let permB:MTLBuffer,randB:MTLBuffer,qb:[MTLBuffer];var qi=0
 var U=[Float](repeating:0,count:188)
 var Hs:[Body]=[],halos:[Halo]=[],clouds:[[Float]]=[] // x y r vx vy rot spin
 var clock=0.0,run=0.0,simT=0.0,camT=0.0,k:Float=1,acc:Float=0,tick=0,seed:UInt32=UInt32.random(in:1...9999999),phase=0.0
 var gals:[[Float]]=[],bursts:[[Float]]=[],ripples:[(Float,Float,Double,Float)]=[],flashes:[(Float,Float,Double,Float)]=[]
 var grabbed=false,mx:Float=0,my:Float=0,gx:Float=0,gy:Float=0,gvx:Float=0,gvy:Float=0,lastDown=0.0,ldx:Float=0,ldy:Float=0
 struct Comet{var x:Float,y:Float,vx:Float,vy:Float,t0:Double,T:Double,sx:Float,sy:Float}
 var comets:[Comet]=[],nextEv=0.0
 var bgA=0,bgFade:Float=0,bgRow = -1,bgJob=BG(),bgN:Float=1,bgWait=0.0
 var tw:[[Float]]=[],twk:[V4]=[]
 let CELL=32,CN:Int,LENS0=17000,LENSQ=12,LENSN=9*144,UO=7680,HVO=8448
 var litB:[MTLBuffer]=[],litC:[MTLCommandBuffer?]=[nil,nil],mesh:[MTLBuffer]=[],farV:[MTLBuffer]=[],mi=0,meshDue=true,nSky=0,nLens=0,nFarV=0,sum:[Int32]=[],aimed:[V4]=[],cloudA:MTLTexture!,cloudB:MTLBuffer!,nPuff=0,skyTicks=0
 var live:Bool{grabbed||settle>0};var settle=0.0;var skip="";let lk=NSLock();var gpuMs=0.0,gpuN=0,ux:Float=0,uy:Float=0
 var busy:Bool{live||(!comets.isEmpty)||(!flashes.isEmpty)}
 var RATE:Float{60*([SLOW,0.15,0.4,1][min(3,max(0,tune.ts))])}
 // how much slower than the first "Slow" (0.08) we run: the hand's pull is scaled up to match, so it feels the same at any pace
 var pace:Float{tune.ts==0 ? 0.08/SLOW : 1}
 init(w:Float,h:Float,dpr:Float,lib:MTLLibrary,saved:URL?){
  W=w;H=h;self.dpr=dpr;pxW=Int(w*dpr);pxH=Int(h*dpr);DG=Int(ceilf(hypotf(w,h)*1.08));CN=(DG+31)/32;NP=tune.stars;NFIX=Int(Float(NP)*0.18);q=DEV.makeCommandQueue()!
  func rp(_ v:String,_ f:String,_ blend:Int,_ fmt:MTLPixelFormat = .bgra8Unorm,_ mix:Bool?=nil)->MTLRenderPipelineState{let d=MTLRenderPipelineDescriptor();d.vertexFunction=lib.makeFunction(name:v);if var m=mix{let v=MTLFunctionConstantValues();v.setConstantValue(&m,type:.bool,index:0);d.fragmentFunction=try! lib.makeFunction(name:f,constantValues:v)}else{d.fragmentFunction=lib.makeFunction(name:f)};let c=d.colorAttachments[0]!;c.pixelFormat=fmt
   if blend>0{c.isBlendingEnabled=true;c.sourceRGBBlendFactor = .one;c.sourceAlphaBlendFactor = .one;c.destinationRGBBlendFactor = blend==1 ? .oneMinusSourceAlpha : .oneMinusSourceColor;c.destinationAlphaBlendFactor = .one};return try! DEV.makeRenderPipelineState(descriptor:d)}
  P=["bg":rp("full","backdrop",0,.rgba8Unorm),"skyOld":rp("full","sky",0),"sky0":rp("skyV","skyF",0,.bgra8Unorm,false),"sky1":rp("skyV","skyF",0,.bgra8Unorm,true),"lens0":rp("lensV","lensF",0,.bgra8Unorm,false),"lens1":rp("lensV","lensF",0,.bgra8Unorm,true),"cloudOld":rp("spriteV","cloudF",2),"cloud":rp("cloudV","cloudF",2),"blob":rp("spriteV","blobF",1),"far":rp("farV","farF",1),"starPrev":rp("starVPrev","starF",1),"black":rp("full","blackF",0),"tile0":rp("tileV","skyF",0,.bgra8Unorm,false),"tile1":rp("tileV","skyF",0,.bgra8Unorm,true),"bend0":rp("bendV","lensF",0,.bgra8Unorm,false),"bend1":rp("bendV","lensF",0,.bgra8Unorm,true),"puff":rp("puffV","puffF",2),"farNew":rp("farNewV","farF",1),"star":rp("starV","starF",1),"light":rp("lightV","lightF",1)]
  var ks:[String:MTLComputePipelineState]=[:];for n in ["bake","field","stepStars","grain","lit"]{ks[n]=try! DEV.makeComputePipelineState(function:lib.makeFunction(name:n)!)};K=ks
  func buf(_ n:Int)->MTLBuffer{DEV.makeBuffer(length:n,options:.storageModeShared)!}
  S=[buf(NP*32),buf(NP*32)];grid=[buf(GX*GY*16),buf(GX*GY*16)];mass=[buf(GX*GY*4),buf(GX*GY*4)];fld=buf(GX*GY*16);qb=(0..<6).map{_ in buf(9728)}
  permB=DEV.makeBuffer(bytes:PERM,length:256)!;randB=DEV.makeBuffer(bytes:RAND,length:1024)!
  let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:DG,height:DG,mipmapped:false);td.usage=[.renderTarget,.shaderRead];td.storageMode = .private;bgT=(0..<2).map{_ in DEV.makeTexture(descriptor:td)!}
  let nd=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.r16Float,width:256,height:256,mipmapped:false);nd.usage=[.shaderRead,.shaderWrite];nd.storageMode = .private;grainT=DEV.makeTexture(descriptor:nd)!
  far=permB;tw=(0..<8).map{_ in [rnd()*w,rnd()*h,rnd()*100,0.6+rnd()*0.4]};twk=tw.map{V4($0[0],$0[1],$0[2],$0[3])};litB=[buf(CN*CN),buf(CN*CN)];sum=[Int32](repeating:0,count:(CN+1)*(CN+1))
  do{let c=q.makeCommandBuffer()!,e=c.makeComputeCommandEncoder()!;e.setComputePipelineState(K["grain"]!);e.setTexture(grainT,index:0);e.dispatchThreads(MTLSize(width:256,height:256,depth:1),threadsPerThreadgroup:MTLSize(width:32,height:8,depth:1));e.endEncoding();c.commit()}
  makeFar();bgJob=makeJob(0);for y in stride(from:0,to:DG,by:192){let c=q.makeCommandBuffer()!;strip(c,0,y,192);c.commit()}
  do{let c=q.makeCommandBuffer()!;note(c,0);c.commit()}
  if !load(saved){begin()}
  nextEv=clock+evGap();for b in Hs{b.mark()}
  makeClouds()}
 func evGap()->Double{let e=[0,3,1,0.25][min(3,max(0,tune.ev))];return e==0 ? .infinity : (5400+drand()*16200)*e}
 // ---- first moments ----
 func begin(){
  for i in 0..<5{_=i;clouds.append([rnd()*W,rnd()*H,120+rnd()*160,(rnd()-0.5)*0.3,(rnd()-0.5)*0.3,rnd()*6,(rnd()-0.5)*2e-4])}
  let s=S[1].contents().bindMemory(to:Star.self,capacity:NP)
  for i in 0..<NP{if i<NFIX{s[i]=Star(a:V4(rnd()*W,rnd()*H,rnd()*100,0),b:V4(1,0,rnd()<0.3 ? 60+rnd()*40 : rnd()*40,1e6));continue}
   var x=rnd()*W,y=rnd()*H;let r=rnd();if rnd()<0.2{let c=clouds[Int.random(in:0..<5)],a=rnd()*6.283,d=sqrtf(rnd())*c[2]*0.7;x=wrap(c[0]+cosf(a)*d,W);y=wrap(c[1]+sinf(a)*d,H)}
   s[i]=Star(a:V4(x,y,(rnd()-0.5)*0.3,(rnd()-0.5)*0.3),b:V4(r<0.8 ? 1 : r<0.97 ? 4+rnd()*6 : 30+rnd()*80,rnd()*95,(rnd()*2-1)*320,0))}
  for _ in 0..<34{add{$0.x=rnd()*self.W;$0.y=rnd()*self.H;$0.vx=(rnd()-0.5)*0.3;$0.vy=(rnd()-0.5)*0.3;$0.m=150+powf(rnd(),2)*900;$0.age=rnd()*70}}
  let n=Float(tune.bh);for j in 0..<tune.bh{galaxy(W*(Float(j)+0.5)/n+(rnd()-0.5)*40,H*(tune.bh>2 ? (j%2==1 ? 0.7 : 0.3) : 0.3+0.4*rnd()),quiet:true,vx:(rnd()-0.5)*0.1,vy:(rnd()-0.5)*0.1,M:(3000+rnd()*2500)*min(1,2.5/n),n:Float(NP)*min(0.14,0.42/max(1,n)),R:tune.bh>2 ? W/n*0.32 : 0)}
  splat(0);memcpy(fld.contents(),[Float](repeating:0,count:GX*GY*4),GX*GY*16)
  for i in 0..<160{advance(1.5,field:i%3==0,wait:i%3==0)}
  flashes=[];ripples=[]}
 func wrap(_ a:Float,_ b:Float)->Float{let r=fmodf(a,b);return r<0 ? r+b : r}
 func add(_ f:(Body)->Void){let b=Body();b.z=(rnd()*2-1)*300;f(b);b.size();b.mark();if Hs.count>=MAXH{var k = -1;var mm:Float=1e9;for(i,q) in Hs.enumerated() where !q.bh&&q.m<mm{mm=q.m;k=i};if k<0{return};Hs.remove(at:k)};Hs.append(b)}
 func hole(_ X:Float,_ Y:Float){add{$0.x=X;$0.y=Y;$0.z=0;$0.m=5000;$0.bh=true};flash(X,Y,4);ripples.append((X,Y,clock,0.6))}
 func galaxy(_ X:Float,_ Y:Float,quiet:Bool=false,vx:Float=0,vy:Float=0,M:Float=3500,n:Float=0,R:Float=0){let gz:Float=quiet ? (rnd()*2-1)*220 : 0,pa=rnd()*6.283,inc=0.5+rnd()*0.8,cnt=n>0 ? n : Float(NP)*0.16
  add{$0.x=X;$0.y=Y;$0.z=gz;$0.m=M;$0.bh=true;$0.vx=vx;$0.vy=vy}
  gals.append([X,Y,cnt/Float(NP-NFIX)/0.97,R>0 ? R : 170+rnd()*90, M,2+floorf(rnd()*2),rnd()<0.5 ? 1 : -1,rnd()*6.283, 0,vx,vy,0, cosf(pa),sinf(pa),cosf(inc),gz])
  if !quiet{flash(X,Y,5);ripples.append((X,Y,clock,1))}}
 func flash(_ x:Float,_ y:Float,_ s:Float){flashes.append((x,y,phase,s));if flashes.count>6{flashes.removeFirst()}}
 // ---- your hand ----
 func down(_ x:Float,_ y:Float,_ now:Double){mx=x;my=y;if now-lastDown<0.35&&hypotf(x-ldx,y-ldy)<20{lastDown=0;hole(x,y);return};lastDown=now;ldx=x;ldy=y;gx=x;gy=y;gvx=0;gvy=0;grabbed=true}
 func move(_ x:Float,_ y:Float){mx=x;my=y}
 func up(){if grabbed{grabbed=false;settle=1.5}}
 // ---- heavy bodies (big stars, black holes) on the processor: there are only a few dozen ----
 func collide(_ j:Body,_ i:Body){let rv=hypotf(j.vx-i.vx,j.vy-i.vy),M=j.m+i.m,nx=(j.vx*j.m+i.vx*i.m)/M,ny=(j.vy*j.m+i.vy*i.m)/M
  if j.bh&&i.bh{ripples.append((j.x,j.y,clock,min(3,M/4000)));flash(j.x,j.y,6)}
  if j.bh||i.bh{let k=j.bh ? j : i,o=k===j ? i : j;k.m=min(M,26000);k.vx=nx;k.vy=ny;flash(o.x,o.y,1);o.dead=true;k.size();return}
  i.dead=true;j.vx=nx;j.vy=ny;if (i.wd||j.wd)&&rv>1||(i.wd&&j.wd){pop(j);j.dead=true;return}
  j.m=M;j.wd=false;if M>4000{j.bh=true};flash(j.x,j.y,M>2500&&rv>0.5 ? 4 : 0.6);j.size()}
 func pop(_ h:Body){flash(h.x,h.y,3);bursts.append([h.x,h.y,h.sz,min(9000,h.m*6)/Float(NP)*1.4,h.vx,h.vy,h.z,0]);if bursts.count>4{bursts.removeFirst()}}
 func bodies(_ dt:Float){clock+=Double(dt);run+=Double(dt/RATE);ripples.removeAll{clock-$0.2>400}
  for i in clouds.indices{clouds[i][0]=wrap(clouds[i][0]+clouds[i][3]*dt,W);clouds[i][1]=wrap(clouds[i][1]+clouds[i][4]*dt,H);clouds[i][5]+=clouds[i][6]*dt}
  if clock>nextEv{nextEv=clock+evGap();event(rnd()<0.5 ? 0 : 1)}
  for i in comets.indices{comets[i].x+=comets[i].vx*dt;comets[i].y+=comets[i].vy*dt};comets.removeAll{clock-$0.t0>$0.T}
  for h in Hs where !h.dead{if h.flare>=0{h.flare+=dt;if h.flare>220{pop(h);h.dead=true;continue}}
   if !h.bh&&(!h.wd){h.age+=dt*sqrtf(h.m)/400;if h.age>100{if h.m>=300{pop(h);h.m=max(60,h.m*0.2)}else{h.m=max(30,h.m*0.3)};h.wd=true;h.size()}}}
  let few=34-Hs.lazy.filter({!$0.bh}).count;if few>0&&rnd()<dt*0.0015*Float(few){let c=clouds[Int.random(in:0..<5)],a=rnd()*6.283,d=rnd()*c[2]*0.5;add{$0.x=wrap(c[0]+cosf(a)*d,W);$0.y=wrap(c[1]+sinf(a)*d,H);$0.vx=c[3];$0.vy=c[4];$0.m=120+powf(rnd(),2)*900}}
  ux=Float(cos(camT/900))*0.06*0.15/max(RATE/60,0.03);uy=Float(sin(camT/700))*0.06*0.15/max(RATE/60,0.03)
  let F=fld.contents().bindMemory(to:V4.self,capacity:GX*GY)
  // flat copy of place, mass, size and kind; refreshed after each body moves, so the order of events is exactly as before
  let nb=Hs.count;withUnsafeTemporaryAllocation(of:Pt.self,capacity:max(1,nb)){pt in for i in 0..<nb{pt[i]=Pt(Hs[i])}
  for hi in 0..<nb{let h=Hs[hi];if h.dead{continue};let f=F[cell(h.x,h.y)];var ax=f.x*0.55,ay=f.y*0.55,az:Float=0,near=false
   h.m+=min(f.z*2*h.sz*dt*(h.bh ? 1 : 0.3),h.m*(h.bh ? 2e-5 : 1e-4)*dt)
   let hx=h.x,hy=h.y,hz=h.z,hsz=h.sz,hbh=h.bh;var hit=false
   for ji in 0..<nb{let j=pt[ji];if ji==hi||j.dead{continue};let dx=j.x-hx,dy=j.y-hy,dz=j.z-hz,r2=dx*dx+dy*dy+dz*dz,rr=(j.sz+hsz)*0.8
    if r2<rr*rr{let jo=Hs[ji];if jo.m>=h.m{collide(jo,h)}else{collide(h,jo)};hit=true;break}
    let s2=r2+100;var fo=Gc*(j.bh ? 2 : 1)*j.m/(s2*sqrtf(s2));if !j.bh&&r2<90000{fo+=Gc*j.m*0.0035/s2};if j.bh{let q=r2/(j.sz*j.sz*676);fo/=1+q*q;if hbh{if r2>48400{fo=0}else{fo*=6.7}}};ax+=dx*fo;ay+=dy*fo;az+=dz*fo;if j.bh&&r2<6400{near=true}
    if j.bh&&(!hbh)&&(!h.dive){let RR=j.sz*10,r=sqrtf(r2);if r<RR{let n=SIMD3<Float>(dx,dy,dz)/r,u=SIMD3<Float>(h.vx-j.vx,h.vy-j.vy,h.vz-j.vz),s=length(u)+1e-4,vr=dot(u,n);if vr>0{var t=u-n*vr;var tl=length(t);if tl>0.03*s{t/=tl}else{let q=hypotf(n.x,n.y)+1e-4;t=SIMD3<Float>(-n.y/q,n.x/q,0);tl=0};var e=min(1,max(0,(RR-r)/(RR*0.72)));e=e*e*(3-2*e)*0.995*s;if tl<e{tl+=(e-tl)*min(1,dt*s/r*8);let m=sqrtf(max(0,s*s-tl*tl)),w=t*tl+n*m;h.vx=j.vx+w.x;h.vy=j.vy+w.y;h.vz=j.vz+w.z}}}}}
   if hit{for i in 0..<min(nb,Hs.count){pt[i]=Pt(Hs[i])}}
   if h.dead{continue}
   // black holes keep their distance and settle back to a normal size, so the sky never wears out
   if h.bh{if h.m>6000{h.m-=h.m*3e-4*dt};ax*=0.15;ay*=0.15
    func shy(_ x:Float,_ y:Float,_ reach:Float,_ near:Float=220){var dx=h.x-x,dy=h.y-y;dx-=W*roundf(dx/W);dy-=H*roundf(dy/H);let r=hypotf(dx,dy)+1;if r>near&&r<reach{let f=(reach-r)/reach*0.0012;ax+=dx/r*f;ay+=dy/r*f}}
    for j in Hs where j !== h&&j.bh{shy(j.x,j.y,1300)};for o in halos{shy(o.x,o.y,H*0.6,0)}
    if h.y<H*0.18{ay+=0.0008}else if h.y>H*0.82{ay-=0.0008};let v=hypotf(h.vx,h.vy);if v>0.12{let q=1-min(0.5,(v-0.12)*0.02*dt);h.vx*=q;h.vy*=q}}
   if grabbed{let R:Float=130,dx=gx-h.x,dy=gy-h.y,r2=dx*dx+dy*dy,c2=R*R*0.12,f=0.55*pace*pace*R*R/((r2+c2)*sqrtf(r2+c2)),q=expf(-r2/(R*R*4));ax+=dx*f+(gvx*pace-h.vx)*0.05*pace*q;ay+=dy*f+(gvy*pace-h.vy)*0.05*pace*q}
   h.vx+=ax*dt;h.vy+=ay*dt;h.vz=max(-8,min(8,h.vz+az*dt));h.z+=h.vz*dt;if abs(h.z)>320&&h.z*h.vz>0{h.vz *= -1};let cap:Float=near ? 18 : 8,sp=hypotf(h.vx,h.vy);if sp>cap{h.vx*=cap/sp;h.vy*=cap/sp}
   h.x=wrap(h.x+(h.vx+ux)*dt,W);h.y=wrap(h.y+(h.vy+uy)*dt,H);if !h.bh&&h.m>4000{h.bh=true;h.wd=false};h.size();pt[hi]=Pt(h)}}
  Hs.removeAll{$0.dead};slowGalaxies()}
 func cell(_ x:Float,_ y:Float)->Int{min(GY-1,max(0,Int(y/H*Float(GY))))*GX+min(GX-1,max(0,Int(x/W*Float(GX))))}
 func event(_ n:Int){if n==0{var c=Hs.filter{!$0.bh&&(!$0.wd)&&$0.flare<0&&$0.m>150};c.shuffle();c.first?.flare=0}
  else{let side=rnd()<0.5,a=rnd()*6.283,sx:Float=side ? -60 : W+60,sy=H*(0.15+0.7*rnd()),ty=H*(0.15+0.7*rnd()),T=900+rnd()*700;comets.append(Comet(x:sx,y:sy,vx:((side ? W+60 : -60)-sx)/T,vy:(ty-sy)/T,t0:clock,T:Double(T),sx:cosf(a)*W*2+W/2,sy:sinf(a)*H*2+H/2))}}
 // ---- little galaxies that gather by themselves, over hours of running time ----
 func slowGalaxies(){halos.removeAll{run-$0.born>$0.life}
  let want=max(1,min(4,Int(W/1700)));if halos.count<want{var best=(Float(-1),Float(0),Float(0));let R=H*(0.055+0.035*rnd())
    for _ in 0..<40{let x=W*(0.06+0.88*rnd()),y=H*(0.14+0.72*rnd());var d:Float=1e9;for h in halos{d=min(d,hypotf(h.x-x,h.y-y))};for h in Hs where h.bh{d=min(d,hypotf(h.x-x,h.y-y))};if d>best.0{best=(d,x,y)}}
    halos.append(Halo(x:best.1,y:best.2,R:R,born:run+Double(halos.count)*900,life:(18+drand()*14)*3600,pa:rnd()*6.283,inc:0.35+rnd()*0.75,z:(rnd()*2-1)*120,tw:rnd()<0.5 ? 1 : -1))}}
 func strength(_ h:Halo)->Float{let a=run-h.born;if a<=0{return 0};func s(_ x:Double)->Double{let t=max(0,min(1,x));return t*t*(3-2*t)};return Float(s(a/5400)*s((h.life-a)/5400))}
 // ---- one step of gravity ----
 func splat(_ gi:Int){let s=S[1].contents().bindMemory(to:Star.self,capacity:NP),g=grid[gi].contents().bindMemory(to:V4.self,capacity:GX*GY),M=mass[gi].contents().bindMemory(to:Float.self,capacity:GX*GY);let cw=W/Float(GX),ch=H/Float(GY),MS=5000/Float(NP)*2
  withUnsafeTemporaryAllocation(of:V4.self,capacity:GX*GY){t in for i in 0..<GX*GY{t[i] = .zero}
   for i in NFIX..<NP{let a=s[i].a;if !(a.x>=0&&a.y>=0){continue};let cx=min(GX-1,Int(a.x/cw)),cy=min(GY-1,Int(a.y/ch)),m=abs(s[i].b.x)*MS;t[cy*GX+cx]+=V4(m,m*(a.x-(Float(cx)+0.5)*cw),m*(a.y-(Float(cy)+0.5)*ch),0)}
   var n=0;for i in 0..<GX*GY{let v=t[i];M[i]=v.x;if v.x>0{g[n]=V4((Float(i%GX)+0.5)*cw+v.y/v.x,(Float(i/GX)+0.5)*ch+v.z/v.x,v.x,Float(bitPattern:UInt32(i)));n+=1}};nCell=UInt32(n)}}
 func common(){U[0]=W;U[1]=H;U[2]=Float(GX);U[3]=Float(GY);U[4]=0.30*CAM*Float(sin(camT/21));U[5]=0.20*CAM*Float(sin(camT/29+0.8));U[6]=ux;U[7]=uy
  let a = -simT/780000*2*Double.pi*1.0027,s=1.02+0.04*(0.5+0.5*sin(simT/160000)),dg=Double(DG);U[8]=Float(cos(a)*s);U[9]=Float(sin(a)*s);U[10]=Float(sin(simT/90000)*0.02*dg)+U[4]*520;U[11]=Float(cos(simT/120000)*0.02*dg)+U[5]*520
  U[12]=dpr;U[13]=Float(DG);U[14]=Float(phase.truncatingRemainder(dividingBy:7200));U[15]=[0,0.5,1][min(2,max(0,tune.tw))];U[16]=k;U[17]=live ? 0.0001 : T;U[18]=bgFade;U[19]=[0.6,0.8,1,1.2,1.4][min(4,max(0,tune.neb))]}
 func heavyNow()->Heavy{var v=Heavy();for(i,h) in Hs.prefix(MAXH).enumerated(){v.h[i]=V4(h.x,h.y,h.m,h.bh ? 1 : 0);v.depth(i,h.z)};return v}
 // everything for one frame goes to the graphics chip in one parcel
 func parcel()->MTLCommandBuffer{if let c=cb{return c};let c=q.makeCommandBufferWithUnretainedReferences()!;cb=c;return c}
 func send(wait:Bool=false){if let c=cb{cb=nil;track(c);c.commit();if wait{c.waitUntilCompleted()}}}
 func advance(_ dt:Float,field:Bool,wait:Bool=false){for b in Hs{b.mark()};bodies(dt);common()
  U[20]=dt;U[21]=Gc;seed=seed &* 1664525 &+ 1013904223;U[22]=Float(bitPattern:seed);U[23]=Float(bitPattern:UInt32(min(MAXH,Hs.count)))
  let rs=ripples.suffix(4);U[24]=Float(bitPattern:UInt32(rs.count));for(i,w) in rs.enumerated(){let a=Float(clock-w.2);U[36+i*4]=w.0;U[37+i*4]=w.1;U[38+i*4]=a*6;U[39+i*4]=w.3*(1-a/400)}
  for i in 0..<5{U[52+i*4]=clouds[i][0];U[53+i*4]=clouds[i][1];U[54+i*4]=clouds[i][2]}
  let bs=bursts.prefix(4);U[25]=Float(bitPattern:UInt32(bs.count));for(i,b) in bs.enumerated(){for n in 0..<4{U[72+i*4+n]=b[n];U[88+i*4+n]=b[4+n]}};bursts=[]
  for i in 104..<120{U[i]=0};if !gals.isEmpty{let g=gals.removeFirst();for i in 0..<16{U[104+i]=g[i]}}
  U[28]=grabbed ? 1 : 0;U[29]=gx;U[30]=gy;U[31]=130;U[32]=gvx*pace;U[33]=gvy*pace;U[34]=0.55*pace*pace;U[35]=Float(clock.truncatingRemainder(dividingBy:2*Double.pi/0.0011))
  U[27]=Float(bitPattern:UInt32(halos.count));for(i,h) in halos.prefix(4).enumerated(){U[156+i*4]=h.x;U[157+i*4]=h.y;U[158+i*4]=h.R;U[159+i*4]=strength(h);U[172+i*4]=cosf(h.pa);U[173+i*4]=sinf(h.pa);U[174+i*4]=cosf(h.inc);U[175+i*4]=h.tw*(h.z+200)}
  let c=parcel(),e=c.makeComputeCommandEncoder()!
  func go(_ n:String,_ g:MTLSize){let p=K[n]!;e.setComputePipelineState(p);e.dispatchThreads(g,threadsPerThreadgroup:MTLSize(width:g.height>1 ? 8 : 64,height:g.height>1 ? 6 : 1,depth:1))}
  if field{let gi=tick&1;splat(gi);e.setBuffer(grid[gi],offset:0,index:0);e.setBuffer(fld,offset:0,index:1);e.setBytes(U,length:752,index:2);e.setBytes(&nCell,length:4,index:3);e.setBuffer(mass[gi],offset:0,index:4);go("field",MTLSize(width:GX,height:GY,depth:1))}
  tick+=1;e.setBuffer(S[1],offset:0,index:0);e.setBuffer(S[0],offset:0,index:1);e.setBytes(U,length:752,index:2);e.setBuffer(fld,offset:0,index:3);heavyNow().bytes{e.setBytes($0,length:$1,index:4)};go("stepStars",MTLSize(width:NP,height:1,depth:1));e.endEncoding();S.swapAt(0,1);if wait{send(wait:true)}}
 var ab=[[Double]](repeating:[],count:12),kind = -1
 func track(_ c:MTLCommandBuffer){if !timing{return};let o=kind>=0 ? kind : old ? 0 : 1;c.addCompletedHandler{b in let t=(b.gpuEndTime-b.gpuStartTime)*1000;self.lk.lock();self.gpuMs+=t;self.ab[o].append(t);self.lk.unlock()}}
 func bake(){common();let c=parcel(),e=c.makeComputeCommandEncoder()!,p=K["bake"]!;e.setComputePipelineState(p);e.setBuffer(S[0],offset:0,index:0);e.setBuffer(S[1],offset:0,index:1);e.setBytes(U,length:752,index:2);e.dispatchThreads(MTLSize(width:NP,height:1,depth:1),threadsPerThreadgroup:MTLSize(width:64,height:1,depth:1));e.endEncoding()
  for h in Hs{let p=at(h);h.x=wrap(p.0,W);h.y=wrap(p.1,H);h.z=p.2;h.vx=h.pvx+(h.vx-h.pvx)*k;h.vy=h.pvy+(h.vy-h.pvy)*k;h.mark()};k=1;acc=T}
 func at(_ h:Body)->(Float,Float,Float){if k>=1{return(h.x,h.y,h.z)};var dx=h.x-h.px,dy=h.y-h.py;dx-=W*roundf(dx/W);dy-=H*roundf(dy/H);let k2=k*k,k3=k2*k,a=3*k2-2*k3,b=(k3-2*k2+k)*T,c=(k3-k2)*T;return(h.px+dx*a+(h.pvx+ux)*b+(h.vx+ux)*c,h.py+dy*a+(h.pvy+uy)*b+(h.vy+uy)*c,h.pz+(h.z-h.pz)*k)}
 var wasLive=false
 // move everything on by `sec` real seconds, eased by `flow`
 func move(sec:Double,flow:Double){let s=sec*flow;simT+=s*60*Double(RATE)/60;camT+=s;phase+=s;settle=max(0,settle-sec)
  let dt=Float(s)*RATE
  if live{if !wasLive{bake()};wasLive=true
   if grabbed{let f=1-powf(0.4,Float(sec)*30),nx=gx+(mx-gx)*f,ny=gy+(my-gy)*f,per=Float(sec)*30,e=1-powf(0.7,per);gvx+=((nx-gx)/max(0.2,per)-gvx)*e;gvy+=((ny-gy)/max(0.2,per)-gvy)*e;gx=nx;gy=ny}
   k=1;acc=T;if dt>0{let n=max(1,Int(ceilf(dt/1.5)));for i in 0..<n{advance(dt/Float(n),field:i==0&&tick%6==0)}}}
  else{wasLive=false;acc+=dt;var g=0;while acc>=T&&g<8{acc-=T;advance(T,field:tick%4==0);g+=1};if g==8{acc=0};k=min(1,acc/T)}
  bgWait+=s;if bgWait>0.5{bgWait=0;skyTick()}}
 // ---- the slowly changing sky ----
 func makeJob(_ so:Float)->BG{let pal:[(Float,Float,Float)]=[(0.95,0.3,0.35),(0.15,0.45,0.75),(0.2,0.35,0.9),(0.9,0.55,0.25),(0.25,0.55,0.85),(0.85,0.25,0.3),(0.12,0.3,0.7)];var j=BG();let g=Float(DG);j.h=(g,so,Float(LST0),Float(NHs),Float(SPAN),0,0,0)
  withUnsafeMutableBytes(of:&j.c1){let p=$0.bindMemory(to:V4.self);for k in 0..<7{let a=Float(k)/7*6.283+rnd()*0.6,r=g*(0.15+rnd()*0.25);p[k]=V4(g/2+cosf(a)*r,g/2+sinf(a)*r,g*(0.12+rnd()*0.14),rnd()*50)}}
  withUnsafeMutableBytes(of:&j.c2){let p=$0.bindMemory(to:V4.self);for k in 0..<7{p[k]=V4(pal[k].0,pal[k].1,pal[k].2,1.5+rnd()*2)}};return j}
 func strip(_ c:MTLCommandBuffer,_ slot:Int,_ y:Int,_ n:Int){let r=MTLRenderPassDescriptor(),a=r.colorAttachments[0]!;a.texture=bgT[slot];a.loadAction = y==0 ? .clear : .load;a.storeAction = .store;let e=c.makeRenderCommandEncoder(descriptor:r)!;e.setRenderPipelineState(P["bg"]!);e.setScissorRect(MTLScissorRect(x:0,y:y,width:DG,height:min(n,DG-y)));e.setFragmentBytes(&bgJob,length:MemoryLayout<BG>.size,index:0);e.setFragmentBuffer(permB,offset:0,index:1);e.setFragmentBuffer(randB,offset:0,index:2);e.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3);e.endEncoding()}
 func skyTick(){skyTicks+=1;if skyTicks%8==0{meshDue=true};if bgFade==0&&bgRow<0{bgJob=makeJob(bgN*37.3);bgN+=1;bgRow=0};if bgRow>=0&&bgRow<DG{litC[1-bgA]=nil;strip(parcel(),1-bgA,bgRow,16);bgRow+=16;if bgRow>=DG{note(parcel(),1-bgA)};return};if bgFade==0{meshDue=true}
  bgFade=min(1,bgFade+max(0.2,RATE*pace/60/0.15)/(90*60*2));if bgFade>=1{bgA=1-bgA;bgFade=0;bgRow = -1;meshDue=true}}
 func makeFar(){var v:[Float]=[];let D=Double(DG);func st(_ X:Double,_ Y:Double,_ r:Double,_ c:(Float,Float,Float),_ a:Double,_ k:Float){v+=[Float(X),Float(Y),Float(r),Float(a),c.0/255,c.1/255,c.2/255,k]}
  for _ in 0..<14000{var X=drand()*D,Y=drand()*D;if drand()<0.55{for _ in 0..<8{X=drand()*D;Y=drand()*D;if drand()<galBand(X,Y,D){break}}};let m=drand(),r=m<0.9 ? 0.25+drand()*0.5 : m<0.985 ? 0.7+drand()*0.8 : 1.4+drand()*1.2,t=drand(),c:(Float,Float,Float)=t<0.15 ? (255,210,170) : t<0.3 ? (170,200,255) : t<0.35 ? (255,180,150) : (255,250,245),a=0.35+drand()*0.65;if r>1.3{st(X,Y,r*6,c,0.35,1)};st(X,Y,r,c,a,0)}
  let spc:[Character:(Float,Float,Float)]=["B":(170,195,255),"A":(215,225,255),"F":(250,250,245),"G":(255,240,210),"K":(255,205,150),"M":(255,170,120)]
  for i in 0..<CATC.count{let ra=Double(CATN[i*3]),de=Double(CATN[i*3+1]),m=Double(CATN[i*3+2]),r=(90-de*NHs)/SPAN*D/2;if r>D/2*1.02{continue};let h=(LST0-ra*15)*D2R,X=D/2+NHs*sin(h)*r,Y=D/2+cos(h)*r,c=spc[CATC[i]]!,sz=max(0.55,1.9-0.42*m);if m<1.6{st(X,Y,sz*5,c,0.28,1)};st(X,Y,sz,c,min(1,0.55+0.25*(3-m)),0)}
  nFar=v.count/8;far=DEV.makeBuffer(bytes:v,length:v.count*4)!}
 // radii of a 16-sided shape (star-shaped around the middle) that holds every one of these points, with a little to spare
 func hug(_ pts:[SIMD2<Float>])->[Float]{let st=Float.pi/8;var need=[Float](repeating:0.1,count:16)   // for each side: how far out it must reach at every angle
  for p in pts{let r=hypotf(p.x,p.y)+3/128;var a=atan2f(p.y,p.x);if a<0{a+=2*Float.pi};let k=min(15,Int(a/st)),t=a-Float(k)*st,c=r*cosf(t-st/2)/cosf(st/2);need[k]=max(need[k],max(c,r))}
  return (0..<16).map{max(need[$0],need[($0+15)&15])}}
 func makeClouds(){var puffs:[SIMD4<UInt16>]=[];let col:[(Float,Float,Float)]=[(230,90,100),(80,140,230),(220,150,80),(200,80,110),(60,120,200)]
  for i in 0..<5{let s=256;var d=[UInt8](repeating:0,count:s*s*4),seen:[SIMD2<Float>]=[];let o=rnd()*90;for y in 0..<s{for x in 0..<s{let X=(Float(x)-128)/128,Y=(Float(y)-128)/128,q=X*X+Y*Y;if q>1{continue};let n=fbm(X*2.2+o,Y*2.2+o,5),fl=1-abs(fbm(X*4+o,Y*4,4)*2-1),I=powf(1-q,1.6)*(max(0,n-0.35)*1.6+powf(fl,8)*0.5),a=min(255,I*170)/255,p=(y*s+x)*4;d[p]=UInt8(col[i].0*a);d[p+1]=UInt8(col[i].1*a);d[p+2]=UInt8(col[i].2*a);d[p+3]=UInt8(a*255);if d[p]>2||d[p+1]>2||d[p+2]>2{seen.append(SIMD2(X,Y))}}};cloudR.append(hug(seen))
  
   let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:s,height:s,mipmapped:false),t=DEV.makeTexture(descriptor:td)!;t.replace(region:MTLRegionMake2D(0,0,s,s),mipmapLevel:0,withBytes:d,bytesPerRow:s*4);cloudT.append(t)
   // the same cloud as tiles: only the ones that hold any light
   if cloudA==nil{let ad=MTLTextureDescriptor();ad.textureType = .type2DArray;ad.pixelFormat = .rgba8Unorm;ad.width=s;ad.height=s;ad.arrayLength=5;ad.usage = .shaderRead;cloudA=DEV.makeTexture(descriptor:ad)!}
   cloudA.replace(region:MTLRegionMake2D(0,0,s,s),mipmapLevel:0,slice:i,withBytes:d,bytesPerRow:s*4,bytesPerImage:s*s*4)
   let n=s/PUFF;var on:[(Int,Int)]=[];for cy in 0..<n{for cx in 0..<n{var lit=false;for y in max(0,cy*PUFF-1)..<min(s,(cy+1)*PUFF+1){for x in max(0,cx*PUFF-1)..<min(s,(cx+1)*PUFF+1){let p=(y*s+x)*4;if d[p]>3||d[p+1]>3||d[p+2]>3{lit=true}}};if lit{on.append((cx,cy))}}}
   for l in 0..<2{for o in on{puffs.append(SIMD4<UInt16>(UInt16(100+i*2+l),UInt16(o.0),UInt16(o.1),UInt16(i|n<<8)))}}}
  nPuff=puffs.count;cloudB=DEV.makeBuffer(bytes:puffs,length:puffs.count*8)!}
 let PUFF=16
 // ---- drawing: one pass, straight to the screen ----
 func toS(_ x:Float,_ y:Float,_ z:Float)->(Float,Float){(wrap(x+z*U[4],W),wrap(y+z*U[5],H))}
 // The picture, drawn with no wasted work. Two thirds of this sky is pure black: that is cleared, not computed. The backdrop, the bent light
 // around holes and the clouds are drawn as small tiles, and only where they hold any light; far stars off the screen are left out.
 func draw(_ tex:MTLTexture,_ c:MTLCommandBuffer,only:[MTLScissorRect]?=nil){nEnc+=1;common();qi=(qi+1)%qb.count
  let base=qb[qi].contents(),hv=base.advanced(by:HVO).bindMemory(to:V4.self,capacity:80),hz=base.advanced(by:HVO+1024).bindMemory(to:Float.self,capacity:64)
  let L=base.bindMemory(to:Quad.self,capacity:160),F=fld.contents().bindMemory(to:V4.self,capacity:GX*GY),count=Hs.count;var n=0,nb=0,nBH=0,m=0,nc=0
  func light(_ X:Float,_ Y:Float,_ r:Float,_ z:Float,_ c:(Float,Float,Float),_ a:Float,_ kind:Float,_ size:Float,_ gl:Float,_ st:Float){if n>=100{return};L[n]=Quad(a:V4(X,Y,r,z),b:V4(c.0*a/255,c.1*a/255,c.2*a/255,a),c:V4(kind,size,gl,st));n+=1}
  let sp0=100;func sprite(_ x:Float,_ y:Float,_ ax:Float,_ ay:Float,_ c:V4,_ k:V4){if m>=60{return};L[sp0+m]=Quad(a:V4(x,y,ax,ay),b:c,c:k);m+=1}
  withUnsafeTemporaryAllocation(of:V4.self,capacity:max(1,count)){pos in
   for i in 0..<count{let h=Hs[i],p=at(h),s=toS(p.0,p.1,p.2);pos[i]=V4(s.0,s.1,p.2,0)
    if h.bh{if nb<9{hv[63-nb]=V4(p.0,p.1,0.7+cbrtf(h.m)*0.42,1);hz[63-nb]=p.2;U[120+nb*4]=s.0;U[121+nb*4]=s.1;U[122+nb*4]=h.sz*2.3;nb+=1}
     let rs=h.sz*0.78;light(s.0,s.1,rs*2.2,1,(0,0,0),1,2,rs,min(1,F[cell(h.x,h.y)].z*60),h.spin)}}
   U[26]=Float(bitPattern:UInt32(nb));nBH=n;if !flashes.isEmpty{flashes.removeAll{phase-$0.2>1.8}}
   for f in flashes{let k=Float((phase-f.2)/1.8),r=4+f.3*14*sqrtf(max(0,k)),s=toS(f.0,f.1,0);light(s.0,s.1,r+1,1,(255,210,160),(1-k)*(1-k)*0.175,-1,r,0,(1-k)*0.35)}
   for i in 0..<count{let h=Hs[i];if h.bh{continue};let X=pos[i].x,Y=pos[i].y,z=pos[i].z;if h.wd{light(X,Y,2,1,(215,230,255),0.95,1,0,0,0);continue};let s=h.sz*max(0.55,min(1.7,1-z/620)),sp=h.m>700&&h.temp>0.55,g:Float=sp ? s*(0.7+min(0.8,h.m/2500)) : 0,l:Float=sp ? s*(2.5+min(4,h.m/500)) : 0
    let a=min(1,h.age/100),t=min(1,(h.m-100)/900)*0.6+0.4*h.temp-a*0.6,c:(Float,Float,Float)=t>0.6 ? (170,195,255) : t>0.35 ? (235,240,255) : t>0.15 ? (255,240,200) : t>0 ? (255,205,140) : (255,160,110);light(X,Y,max(l*1.45,s*0.32,1)+1,1,c,1,l,max(0.7,s*0.32),g,0.22)}
   if tune.tw>0{let t=Float(phase.truncatingRemainder(dividingBy:3600));for i in 0..<(tune.tw<2 ? 4 : 8){let w=twk[i],nz=0.55+0.25*sinf(t*23+w.z)+0.15*sinf(t*37.7+w.z*2)+0.12*sinf(t*61.3+w.z*3),k=max(0.15,min(1,nz))*w.w,cc=sinf(t*9.1+w.z*5);light(w.x,w.y,9,1,cc>0.55 ? (200,215,255) : cc < -0.6 ? (255,200,185) : (255,252,248),k,3,0.75+k*0.45,4.8+k*3.2,k*0.35)}}
   // sprites after the lights: clouds first, then comet and flare light
   for i in 0..<5{clouds[i].withUnsafeBufferPointer{c in for l in 0..<2{let s=toS(c[0],c[1],(l==1 ? 380 : 60)+Float(i)*30),r=c[5]*(l==1 ? -1.3 : 1)+Float(l),h=c[2]*(l==1 ? 1.3 : 1.6);sprite(s.0,s.1,cosf(r),sinf(r),V4(0,0,0,0.16),V4(h,h,0,0))}}}
   nc=m;for i in 0..<count{let h=Hs[i];if h.flare>=0{let k=min(1,h.flare/220),g=(3+k*k*16)*max(1,h.sz*0.4);sprite(pos[i].x,pos[i].y,1,0,V4(1,1,1,0.25+0.45*k*k),V4(g,g,0,0))}}}
  for c in comets.prefix(1){let lead=live ? 0 : (acc-T),X=c.x+c.vx*lead,Y=c.y+c.vy*lead,kk=Float((clock-c.t0)/c.T),f=max(0,min(1,min(kk*6,(1-kk)*6)));var ax=X-c.sx,ay=Y-c.sy;let al=hypotf(ax,ay);ax/=al;ay/=al;let v=hypotf(c.vx,c.vy),vx=c.vx/v,vy=c.vy/v,Li=220*f
   sprite(X+ax*Li/2,Y+ay*Li/2,ax,ay,V4(0.55,0.7,1,0.32*f),V4(Li/2,1.1,1,0));for i in stride(from:1,to:46,by:1){let d=Float(i)*3.4*f,w=2+Float(i)*0.6;sprite(X+ax*d-vx*d*d*0.004,Y+ay*d-vy*d*d*0.004,1,0,V4(1,1,1,0.15*f*(1-Float(i)/46)),V4(w,w,0,0))};sprite(X,Y,1,0,V4(1,1,1,0.9*f),V4(5,5,0,0));sprite(X,Y,1,0,V4(1,1,1,f),V4(1.8,1.8,0,0))}
  if meshDue||mesh.isEmpty{buildMesh()};aimLens(nb)
  U.withUnsafeBytes{base.advanced(by:UO).copyMemory(from:$0.baseAddress!,byteCount:752)}
  let r=MTLRenderPassDescriptor(),a=r.colorAttachments[0]!;a.texture=tex;a.loadAction = only==nil ? .clear : .load;a.clearColor=MTLClearColor(red:0,green:0,blue:0,alpha:1);a.storeAction = .store;let e=c.makeRenderCommandEncoder(descriptor:r)!,q=qb[qi],mix=bgFade>0
  e.setVertexBuffer(q,offset:UO,index:0);e.setFragmentBuffer(q,offset:UO,index:0);e.setVertexBuffer(q,offset:0,index:1);e.setVertexBuffer(mesh[mi],offset:0,index:2);e.setVertexBuffer(cloudB,offset:0,index:4);e.setVertexBuffer(S[0],offset:0,index:5);e.setVertexBuffer(S[1],offset:0,index:6);e.setVertexBuffer(q,offset:HVO,index:3);e.setVertexBuffer(farV[mi],offset:0,index:7)
  e.setFragmentTexture(bgT[bgA],index:0);if mix{e.setFragmentTexture(bgT[1-bgA],index:1)};e.setFragmentTexture(grainT,index:2);e.setFragmentTexture(cloudA,index:3)
  // the parts never overlap, so each kind of thing can be drawn in all of them before moving on to the next kind
  let parts=only.map(apart) ?? [];func each(_ p:String,_ f:()->Void){e.setRenderPipelineState(P[p]!);if parts.isEmpty{f()}else{for s in parts{e.setScissorRect(s);f()}}}
  if !parts.isEmpty{each("black"){e.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)}}
  if nSky>0&&(!skip.contains("sky")){each(mix ? "tile1" : "tile0"){e.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4,instanceCount:nSky)}}
  if nLens>0&&(!skip.contains("lens")){each(mix ? "bend1" : "bend0"){e.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4,instanceCount:nLens,baseInstance:LENS0)}}
  if (!skip.contains("cloud")){each("puff"){e.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4,instanceCount:nPuff)}}
  if (!skip.contains("far")){each("farNew"){e.drawPrimitives(type:.point,vertexStart:0,vertexCount:nFarV)}}
  func li(_ a:Int,_ b:Int){if b>a&&(!skip.contains("light")){each("light"){e.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4,instanceCount:b-a,baseInstance:a)}}}
  li(0,nBH)
  if (!skip.contains("star")){each("star"){e.drawPrimitives(type:.point,vertexStart:0,vertexCount:NP)}}
  li(nBH,n)
  if m>nc{each("blob"){e.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4,instanceCount:m-nc,baseInstance:sp0+nc)}}
  e.endEncoding();gpuN+=1}
 // cut boxes so that none overlap
 func apart(_ bs:[MTLScissorRect])->[MTLScissorRect]{if bs.count<2{return bs};var out:[MTLScissorRect]=[]
  for b in bs{var left=[b];for o in out{var next:[MTLScissorRect]=[];for r in left{let x0=max(r.x,o.x),x1=min(r.x+r.width,o.x+o.width),y0=max(r.y,o.y),y1=min(r.y+r.height,o.y+o.height);if x0>=x1||y0>=y1{next.append(r);continue}
     for p in [(r.x,r.y,x0-r.x,r.height),(x1,r.y,r.x+r.width-x1,r.height),(x0,r.y,x1-x0,y0-r.y),(x0,y1,x1-x0,r.y+r.height-y1)] where p.2>0&&p.3>0{next.append(MTLScissorRect(x:p.0,y:p.1,width:p.2,height:p.3))}};left=next};out+=left};return out}
 // ---- where the light is ----
 // The backdrop is split into 32-pixel cells; the graphics chip notes each cell's brightest value once, when the backdrop is made. Anything under
 // 21/255 comes out as exactly black. The list of lit cells is redone every four seconds, with room for how far things move meanwhile.
 func note(_ c:MTLCommandBuffer,_ slot:Int){let e=c.makeComputeCommandEncoder()!;e.setComputePipelineState(K["lit"]!);e.setTexture(bgT[slot],index:0);e.setBuffer(litB[slot],offset:0,index:0);e.dispatchThreads(MTLSize(width:CN,height:CN,depth:1),threadsPerThreadgroup:MTLSize(width:8,height:4,depth:1));e.endEncoding();litC[slot]=c}
 func buildMesh(){meshDue=false;common()
  if mesh.isEmpty{for _ in 0..<3{mesh.append(DEV.makeBuffer(length:(LENS0+LENSN)*16,options:.storageModeShared)!);farV.append(DEV.makeBuffer(length:nFar*32,options:.storageModeShared)!)}}
  mi=(mi+1)%3;let out=mesh[mi].contents().bindMemory(to:V4.self,capacity:LENS0+LENSN),sx=U[8],sy=U[9],ox=W/2+U[10],oy=H/2+U[11],mid=Float(DG)/2,C=Float(CELL)
  func seen(_ s:Int)->UnsafePointer<UInt8>?{if let c=litC[s],c.status == .completed{return UnsafePointer(litB[s].contents().bindMemory(to:UInt8.self,capacity:CN*CN))};return nil}
  let A=seen(bgA),B=bgFade>0 ? seen(1-bgA) : nil,f0=bgFade,f1=min(1,bgFade+0.01),unsure=A==nil||(bgFade>0&&B==nil);if unsure{meshDue=true}
  nSky=0;sum.withUnsafeMutableBufferPointer{sum in for y in 0..<CN{var start = -1,row:Int32=0
   for x in 0...CN{var on=false;if x<CN{let i=y*CN+x;var lit=true
      if !unsure{let a=Float(A![i]);if let B=B{let b=Float(B[i]);lit=max(a+(b-a)*f0,a+(b-a)*f1)>=21}else{lit=a>=21}}
      if lit{row+=1};sum[(y+1)*(CN+1)+x+1]=sum[y*(CN+1)+x+1]+row
      if lit{let qx=(Float(x)+0.5)*C-mid,qy=(Float(y)+0.5)*C-mid,X=qx*sx-qy*sy+ox,Y=qx*sy+qy*sx+oy;on=X > -80&&X<W+80&&Y > -80&&Y<H+80}}
    if on{if start<0{start=x}}else if start>=0{if nSky<LENS0{out[nSky]=V4(Float(start)*C-1,Float(y)*C-1,Float(x)*C+1,Float(y+1)*C+1);nSky+=1};start = -1}}}}
  let s=far.contents().bindMemory(to:(V4,V4).self,capacity:nFar),d=farV[mi].contents().bindMemory(to:(V4,V4).self,capacity:nFar);nFarV=0
  for i in 0..<nFar{let x=s[i].0.x-mid,y=s[i].0.y-mid,X=x*sx-y*sy+ox,Y=x*sy+y*sx+oy;if X > -120&&X<W+120&&Y > -120&&Y<H+120{d[nFarV]=s[i];nFarV+=1}}
  aimed.removeAll(keepingCapacity:true)}
 // the tiles around each hole that bent light can reach; redone when a hole has moved 16 points
 func aimLens(_ nb:Int){var ok=aimed.count==nb;if ok{for k in 0..<nb{let a=aimed[k];if abs(a.x-U[120+k*4])>16||abs(a.y-U[121+k*4])>16||abs(a.z-U[122+k*4])>0.3{ok=false;break}}};if ok{return}
  if aimed.count==nb||nLens>0{let from=mesh[mi];mi=(mi+1)%3;memcpy(mesh[mi].contents(),from.contents(),nSky*16);let k=(mi+2)%3;memcpy(farV[mi].contents(),farV[k].contents(),nFarV*32)}
  aimed=(0..<nb).map{V4(U[120+$0*4],U[121+$0*4],U[122+$0*4],0)};nLens=0;let out=mesh[mi].contents().bindMemory(to:V4.self,capacity:LENS0+LENSN),sx=U[8],sy=U[9],s2=sx*sx+sy*sy,s1=sqrtf(s2),mid=Float(DG)/2,N=LENSQ
  for k in 0..<nb{let c=aimed[k],R=c.z*18.35,h=R/Float(N)*1.42;for j in 0..<N{for i in 0..<N{let ux=(Float(i)+0.5)/Float(N)*2-1,uy=(Float(j)+0.5)/Float(N)*2-1
    if hypotf(ux,uy)*R-h>R{continue};let px=c.x+ux*R,py=c.y+uy*R;if px+h < -20||px-h>W+20||py+h < -20||py-h>H+20{continue}
    let dx=px-W/2-U[10],dy=py-H/2-U[11],qx=(dx*sx+dy*sy)/s2+mid,qy=(dy*sx-dx*sy)/s2+mid,reach=(h+c.z*1.45+24)/s1
    let x0=max(0,min(CN,Int((qx-reach)/Float(CELL)))),x1=max(0,min(CN,Int((qx+reach)/Float(CELL))+1)),y0=max(0,min(CN,Int((qy-reach)/Float(CELL)))),y1=max(0,min(CN,Int((qy+reach)/Float(CELL))+1)),w=CN+1
    if sum[y1*w+x1]-sum[y0*w+x1]-sum[y1*w+x0]+sum[y0*w+x0]>0{out[LENS0+nLens]=V4(Float(k),Float(i),Float(j),0);nLens+=1}}}}}
 // ---- remember the scene, so slow galaxies survive a restart ----
 func save(_ u:URL){send(wait:true);guard let c=q.makeCommandBuffer() else{return};c.commit();c.waitUntilCompleted();let s=Saved(w:W,h:H,np:NP,clock:clock,run:run,simT:simT,camT:camT,hs:Hs,halos:halos,clouds:clouds);guard let j=try? JSONEncoder().encode(s) else{return};try? j.write(to:u.appendingPathExtension("json"),options:.atomic);try? Data(bytes:S[1].contents(),count:NP*32).write(to:u.appendingPathExtension("stars"),options:.atomic)}
 func load(_ u:URL?)->Bool{guard let u=u,let j=try? Data(contentsOf:u.appendingPathExtension("json")),let s=try? JSONDecoder().decode(Saved.self,from:j),s.w==W,s.h==H,s.np==NP,s.clouds.count==5,let d=try? Data(contentsOf:u.appendingPathExtension("stars")),d.count==NP*32 else{return false}
  let ok=d.withUnsafeBytes{p->Bool in let f=p.bindMemory(to:Float.self);for v in f where !v.isFinite{return false};memcpy(S[1].contents(),p.baseAddress!,d.count);memcpy(S[0].contents(),p.baseAddress!,d.count);return true};if !ok{return false}
  clock=s.clock;run=s.run;simT=s.simT;camT=s.camT;Hs=s.hs;halos=s.halos;clouds=s.clouds;memset(fld.contents(),0,GX*GY*16);splat(0);k=1;acc=T;return true}
}
