#include <metal_stdlib>
using namespace metal;
struct Star{float4 a;float4 b;};            // a = place, speed · b = mass, age, depth, depth speed (b.w>9e5: fixed far star)
struct U{ // shared by everything
 float2 S,G; float2 va,drift; float4 sk;    // screen, grid, camera shift, slow drift, sky turn
 float dpr,DG,tm,tw, k,T,bgMix,br;          // k = how far between two gravity steps
 float dt,Gc; uint seed; int NH; int NR,NB,nb,nHalo; float4 grab; float2 gthrow; float gk,clk;
 float4 rip[4],cl[5],bu[4],bv[4],gal,gal2,gal3,gal4,bh[9],halo[4],halo2[4];};
struct Heavy{float4 h[64];float z[64];};
static uint hu(uint x){x^=x>>16;x*=0x7feb352du;x^=x>>15;x*=0x846ca68bu;x^=x>>16;return x;}
static float szOf(float m){return .7+pow(m,1./3.)*.42;}
static float2 gmod(float2 a,float2 b){return a-b*floor(a/b);}
static float rnd_(uint ID,uint seed,uint k){return float(hu(ID*0x9E3779B9u^hu(k*0x85ebca6bu+seed)))*(1./4294967296.);}
#define rnd(k) rnd_(ID,seed,uint(k))
static float3 fieldAt(float2 p,constant U&u,device const float4*F){int gx=int(u.G.x);float2 q=p/(u.S/u.G)-.5,i0=floor(q),f=q-i0;int2 a=int2(clamp(i0,float2(0),u.G-1.)),b=int2(clamp(i0+1.,float2(0),u.G-1.));
 return mix(mix(F[a.y*gx+a.x].xyz,F[a.y*gx+b.x].xyz,f.x),mix(F[b.y*gx+a.x].xyz,F[b.y*gx+b.x].xyz,f.x),f.y);}
// place between two gravity steps, following the curve of the path
static float2 between(Star s0,Star s1,constant U&u,thread float&fade){float2 d=s1.a.xy-s0.a.xy;d-=u.S*round(d/u.S);fade=1.;float2 v0=(s0.a.zw+u.drift)*u.T,v1=(s1.a.zw+u.drift)*u.T;
 if(s1.b.w>9e5)return s1.a.xy-d*(1.-u.k);if(length(d-v1)>12.){fade=u.k;return s1.a.xy-v1*(1.-u.k);}
 float k=u.k,k2=k*k,k3=k2*k;return s0.a.xy+d*(3.*k2-2.*k3)+v0*(k3-2.*k2+k)+v1*(k3-k2);}
kernel void bake(device const Star*A [[buffer(0)]],device Star*B [[buffer(1)]],constant U&u [[buffer(2)]],uint i [[thread_position_in_grid]]){float f;Star s=B[i];float2 p=between(A[i],B[i],u,f);s.a.xy=gmod(p,u.S);if(s.b.w<9e5){s.a.zw=mix(A[i].a.zw,B[i].a.zw,u.k);s.b.z=mix(A[i].b.z,B[i].b.z,u.k);}B[i]=s;}
// Gr: each cell's centre of mass, its mass, and (w) the mass per area; filled cells only, packed first
kernel void field(device const float4*Gr [[buffer(0)]],device float4*O [[buffer(1)]],constant U&u [[buffer(2)]],constant uint&n [[buffer(3)]],device const float*M [[buffer(4)]],uint2 c [[thread_position_in_grid]]){int gx=int(u.G.x);float2 cs=u.S/u.G,ca=(float2(c)+.5)*cs,acc=0;uint me=c.y*gx+c.x;
 for(uint k=0;k<n;k++){float4 g=Gr[k];float2 d=g.xy-ca;float q=rsqrt(dot(d,d)+400.);acc+=d*(as_type<uint>(g.w)==me?0.:g.z*q*q*q);}
 O[me]=float4(acc*u.Gc,M[me]/(cs.x*cs.y),0);}
kernel void stepStars(device const Star*In [[buffer(0)]],device Star*Out [[buffer(1)]],constant U&u [[buffer(2)]],device const float4*F [[buffer(3)]],constant Heavy&hv [[buffer(4)]],uint ID [[thread_position_in_grid]]){
 const float ZR=320.;float2 S=u.S;uint seed=u.seed;float dt=u.dt,Gc=u.Gc;float4 a=In[ID].a,b=In[ID].b;float2 p=a.xy,v=a.zw,off=b.zw;float am=abs(b.x),ag=b.y;float2 cc=float2(ID%1024,ID/1024);
 if(b.w>9e5){float2 q=a.xy-S*.5;float w=dt*2e-5;q=float2(cos(w)*q.x-sin(w)*q.y,sin(w)*q.x+cos(w)*q.y);Out[ID].a=float4(gmod(q+S*.5,S),a.zw);Out[ID].b=b;return;}
 float4 gal=u.gal,gal2=u.gal2,gal3=u.gal3,gal4=u.gal4;
 if(gal.z>0.&&am<=10.&&rnd(1u)<gal.z){float t=rnd(2u),r=12.+pow(t,.75)*gal.w,arms=gal2.y,tw=gal2.z,th;
  if(rnd(3u)<.22){th=rnd(4u)*6.2832;r=4.+gal.w*.18*sqrt(-2.*log(max(rnd(13u),1e-4)))*.6;t=.05;}else if(rnd(14u)<.25)th=rnd(4u)*6.2832;else th=gal2.w+floor(rnd(5u)*arms)/arms*6.2832+tw*log(r/10.)*1.7+(rnd(6u)-.5)*.55*(1.-t*.4);
  r*=1.+(rnd(7u)-.5)*.1;float2 d=float2(cos(th),sin(th));float ox=d.x*r,oy=d.y*r;p=gal.xy+gal4.xy*ox+float2(-gal4.y,gal4.x)*oy*gal4.z;off.x=oy*sqrt(1.-gal4.z*gal4.z)+gal4.w+(rnd(18u)-.5)*r*.07;float s2=r*r+100.,ac=Gc*2.*gal2.x*r/(s2*sqrt(s2))+Gc*gal3.x*t*r/pow(r*r+900.,1.5);
  float vv=sqrt(ac*r);float2 pv=float2(-d.y,d.x)*vv*tw*(.95+.08*rnd(15u))+(float2(rnd(16u),rnd(17u))-.5)*vv*.16;v=gal4.xy*pv.x+float2(-gal4.y,gal4.x)*pv.y*gal4.z+gal3.yz;off.y=pv.y*sqrt(1.-gal4.z*gal4.z);am=gal3.w>0.?(rnd(8u)<.1?30.+rnd(9u)*60.:(rnd(10u)<.65?4.+rnd(11u)*6.:1.)):(rnd(8u)<.06?30.+rnd(9u)*60.:(rnd(10u)<.25?4.+rnd(11u)*6.:1.));ag=rnd(12u)*(t*70.+5.);
  Out[ID].a=float4(gmod(p,S),v);Out[ID].b=float4(am,ag,off);return;}
 for(int k=0;k<u.NB;k++){if(am<=4.&&rnd(20+k)<u.bu[k].w){float an=rnd(30+k)*6.2832,s=.8+rnd(40+k)*4.;float2 d=float2(cos(an),sin(an));float uz=rnd(51u)*2.-1.;p=u.bu[k].xy+d*u.bu[k].z*rnd(50u);v=u.bv[k].xy+d*s*sqrt(1.-uz*uz);off=float2(u.bv[k].z,uz*s);ag=0.;}}
 for(int k=0;k<u.NR;k++){float2 d=p-u.rip[k].xy;float r=length(d)+1.,e=r-u.rip[k].z;if(abs(e)<40.)v+=d/r*sin(e/40.*3.1416)*u.rip[k].w*.4*dt;}
 bool dive=fract(sin(dot(cc,float2(12.9898,78.233)))*43758.5453)<.1;float3 fd=fieldAt(p,u,F);float2 acc=fd.xy*.55*clamp(1.-fd.z/.03,-.6,1.);float az=0.;bool near=false,dead=false;float sp=szOf(am);
 // your hand: a light, steady pull
 if(u.grab.x>0.){float2 d=u.grab.yz-p;d-=S*round(d/S);float r2=dot(d,d),R=u.grab.w,c2=R*R*.12;acc+=d*(u.gk*R*R/((r2+c2)*sqrt(r2+c2)));float q=exp(-r2/(R*R*4.));acc+=(u.gthrow-v)*.05*sqrt(u.gk/.55)*q;near=near||r2<R*R*9.;}
 // slow gathering: a faint, invisible well of gravity that stars settle into, turning, until it looks like a small galaxy
 bool held=false;for(int k=0;k<u.nHalo;k++){float4 h=u.halo[k],o=u.halo2[k];if(h.w<=0.)continue;float2 d=p-h.xy;d-=S*round(d/S);float R=h.z,ci=o.z,si=sqrt(1.-ci*ci);float dd=length(d);if(dd>R*9.)continue;
  float own=float(hu(ID*77u+uint(k)*1013u+7u))*(1./4294967296.);if(own>.62*h.w)continue;uint hj=hu(ID*131u+uint(k)*17u);float j1=float(hj&1023u)/1023.,j2=float((hj>>10)&1023u)/1023.,j3=float((hj>>20)&1023u)/1023.;d-=(float2(j1,j2)-.5)*R*.16;float2 q=float2(dot(d,o.xy),dot(d,float2(-o.y,o.x))/ci);float r=length(q)+1e-3;if(r>R*2.1){if(own<.17*h.w)p-=d/dd*.07*dt;continue;}
  float u1=float(hu(ID*31u+uint(k)*7u))*(1./4294967296.),rt=R*(.04+1.35*pow(u1,1.7)),th=atan2(q.y,q.x),tw=o.w<0.?-1.:1.,V0=.52*(.72+.56*j3)*r/(r+R*.16);
  float ph=2.*(th+tw*log(max(r,4.)/R)*2.1-tw*u.clk*.0011),lin=1.-.46*cos(ph);float2 er=q/r,et=float2(-er.y,er.x)*tw;
  float2 w=et*V0*lin+er*clamp((rt-r)*.006,-.22,.22);float2 want=o.xy*w.x+float2(-o.y,o.x)*w.y*ci;float zt=(o.w<0.?-o.w:o.w)-200.+q.y*si;
  float hand=0.;if(u.grab.x>0.){float2 e=u.grab.yz-p;hand=exp(-dot(e,e)/(u.grab.w*u.grab.w*6.));}float hold_=mix(.004,.16,smoothstep(2.,1.3,r/R))*(1.-hand),g=smoothstep(2.1,1.7,r/R)*hold_*dt;float2 cp=-er*(V0*lin)*(V0*lin)/r*smoothstep(2.,1.3,r/R)*(1.-hand);v+=(want-v)*min(1.,g)+(o.xy*cp.x+float2(-o.y,o.x)*cp.y*ci)*dt;off.y+=(clamp((zt-off.x)*.006,-.5,.5)-off.y)*min(1.,g);acc=0.;held=true;break;}
 for(int k=0;k<u.NH;k++){float4 h=hv.h[k];float2 d=h.xy-p;float dz=hv.z[k]-off.x;float r2=dot(d,d)+dz*dz,rr=(h.w==1.?szOf(h.z)*.8:szOf(h.z))+sp*.3;
  if(r2<rr*rr){dead=true;break;}
  if(held&&h.w!=1.)continue;
  float s2=r2+(h.w==1.?25.:100.);float f=Gc*(h.w==1.?2.:1.)*h.z/(s2*sqrt(s2));if(h.w!=1.&&r2<90000.)f+=Gc*h.z*.0035/s2;if(h.w==1.){float q=r2/pow(szOf(h.z)*26.,2.);f/=1.+q*q;}acc+=d*f;az+=dz*f;if(h.w==1.&&r2<6400.)near=true;
  if(h.w==1.&&!dive){float RR=szOf(h.z)*10.,r=sqrt(r2);if(r<RR){float3 n=float3(d,dz)/r,w=float3(v,off.y);float s=length(w)+1e-4,vr=dot(w,n);if(vr>0.){float3 tg=w-n*vr;float tl=length(tg);float3 ax=tl>.03*s?tg/tl:normalize(cross(n,normalize(float3(.3,.5,1.)+float3(fract(h.z*.013)))));float want=smoothstep(RR,RR*.28,r)*.995;if(tl<want*s){tl=mix(tl,want*s,min(1.,dt*s/r*8.));w=ax*tl+n*sqrt(max(0.,s*s-tl*tl));v=w.xy;off.y=w.z;}}}}
  if(h.w==1.&&dive){float R=szOf(h.z)*4.;if(r2<R*R){float q=1.-sqrt(r2)/R;acc+=normalize(d)*.002*q*length(v)+(float2(rnd(80+k),rnd(90+k))-.5)*.06*q;v*=1.-.003*q*dt;off.y*=1.-.003*q*dt;}}}
 if(dead){if(rnd(60u)<.6){int k=min(4,int(rnd(61u)*5.));float an=rnd(62u)*6.2832,dd=sqrt(rnd(63u))*u.cl[k].z*.7;p=gmod(u.cl[k].xy+float2(cos(an),sin(an))*dd,S);v=float2(0);off=float2((rnd(71u)*2.-1.)*ZR,0);am=rnd(64u)<.04?30.+rnd(65u)*80.:1.;ag=0.;}
  else{off=float2((rnd(71u)*2.-1.)*ZR,0);p=float2(rnd(66u),rnd(67u))*S;v=(float2(rnd(68u),rnd(69u))-.5)*.3;am=1.;ag=rnd(70u)*60.;}}
 else{
  // currents: broad, slowly shifting swirls that only turn a star (never speed it up or bunch stars together), so paths wander and swoop
  if(!held&&!near){float2 t=p/S*6.2831853;float c=u.clk*.0011,z=off.x*.0045;float w=sin(3.*t.x+t.y+z+c)+sin(-2.*t.x+2.*t.y+1.7*z-2.*c+1.3)+.8*sin(5.*t.x-t.y-z+3.*c+4.1)+.6*sin(4.*t.x+3.*t.y+2.*z-c+2.2);w*=.013*dt;float cs=cos(w),sn=sin(w);v=float2(cs*v.x-sn*v.y,sn*v.x+cs*v.y);}
  v+=acc*dt;float cap=near?18.:8.;if(u.grab.x>0.)cap=max(cap,22.*sqrt(u.gk/.55));float s=length(v);if(s>cap)v*=cap/s;p=gmod(p+(v+u.drift)*dt,S);off.y+=az*dt;off.y=clamp(off.y,-cap,cap);off.x+=off.y*dt;if(abs(off.x)>ZR&&off.x*off.y>0.)off.y*=-1.;
  ag+=dt*sqrt(am)/(am<30.?4000.:400.);if(ag>100.){if(am>=30.){am=max(4.,am*.3);ag=-1e4;}else ag=0.;}}
 Out[ID].a=float4(p,v);Out[ID].b=float4(am,ag,off);}
// ---- backdrop: the approved picture, same maths ----
struct BG{float DG,SO,LST,NHs,SPAN;float p0,p1,p2;float4 C1[7],C2[7];};
struct VO{float4 pos [[position]];};
vertex VO full(uint i [[vertex_id]]){VO o;o.pos=float4(float2((i<<1)&2,i&2)*2.-1.,0,1);return o;}
struct NT{constant uchar*P;constant float*R;};
static float n_(float2 p,NT N){float2 f0=floor(p),t=p-f0;int x=int(f0.x),y=int(f0.y);int p0=N.P[y&255],p1=N.P[(y+1)&255];float a=N.R[N.P[((x&255)+p0)&255]],b=N.R[N.P[(((x+1)&255)+p0)&255]],c=N.R[N.P[((x&255)+p1)&255]],e=N.R[N.P[(((x+1)&255)+p1)&255]];t=t*t*(3.-2.*t);return mix(mix(a,b,t.x),mix(c,e,t.x),t.y);}
static float f_(float2 p,int oc,NT N){float t=0.,a=.5;for(int k=0;k<oc;k++){t+=a*n_(p,N);p=p*2.03+float2(3.1,1.7);a*=.5;}return t;}
#define f(p,o) f_(p,o,N)
static float pq(float2 u,NT N){float q=f(float2(u.x*1.3+f(u*3.1,3)*.5,u.y*.55+7.),5);return smoothstep(0.,1.,(q-.49)*3.5);}
fragment float4 backdrop(VO i [[stage_in]],constant BG&g [[buffer(0)]],constant uchar*PT [[buffer(1)]],constant float*RT [[buffer(2)]]){NT N={PT,RT};const float D=0.017453292519943295;float DG=g.DG;float2 P=floor(i.pos.xy),u=P/DG*5.+g.SO*float2(1.,.7);
 float dx=(P.x-DG/2.)*g.NHs,dy=P.y-DG/2.,r=length(float2(dx,dy)),d=(90.-r/(DG/2.)*g.SPAN)*g.NHs*D,a=g.LST*D-atan2(dx,dy),AG=192.85948*D,G=27.12825*D;
 float sb=sin(d)*sin(G)+cos(d)*cos(G)*cos(a-AG),b=asin(clamp(sb,-1.,1.))/D,l=122.93192-atan2(cos(d)*sin(a-AG),sin(d)*cos(G)-cos(d)*sin(G)*cos(a-AG))/D;l=l+180.;l=l-360.*floor(l/360.)-180.;
 float wv=1.+.35*sin(l*D*3.);float bd=exp(-b*b/(242.*wv)),gb=.35+2.2*exp(-l*l/1568.);
 float wq=f(u+1.4*float2(f(u+float2(1.3,0),4),f(u+float2(0,2.1),4)),6),gr=f(u*9.,3),gr2=f(u*22.+float2(3,0),2);
 float mw=pow(bd,1.6)*(.25+.9*max(0.,wq-.35))*(.55+.8*gr*gr2),core=pow(bd,4.)*.3*gb;float3 c=mw*float3(.62,.56,.6)+core*float3(1.,.85,.65);
 for(int k=0;k<7;k++){float2 e=(P-g.C1[k].xy)/g.C1[k].z;float e2=dot(e,e);if(e2>4.)continue;float env=exp(-e2*1.3),s=g.C2[k].w,O=g.C1[k].w;float nv=f(u*s+O+float2(wq*1.2,0),6),fil=1.-abs(f(u*s*2.3+float2(O,0),5)*2.-1.);c+=g.C2[k].rgb*env*(pow(max(0.,nv-.38),1.4)*2.6+pow(fil,10.)*.18*env);}
 float l1=1.-abs(f(u*2.1+float2(9,0),6)*2.-1.),l2=f(u*4.5+float2(30,0),5),dust=min(.95,pow(max(0.,l1-.55),1.2)*3.5*(.4+bd)+max(0.,l2-.58)*2.2);c*=1.-dust;
 float Pd=pq(u,N),Pl=pq(u+float2(-.01,.018),N),rim=min(1.,max(0.,Pd-Pl)*2.4),gl=min(1.,(c.r+c.g+c.b)*1.4)+.15,sh=.35+.65*f(u*6.+float2(5,0),3);
 c=c*(1.-Pd*.95)+Pd*float3(.2,.11,.05)*sh*gl+rim*float3(.9,.62,.3)*gl;return float4(float3(.85,.85,.9)*(1.-exp(-c*1.1)),1.);}
#undef f
// ---- the picture ----
constexpr sampler sm(filter::linear,address::mirrored_repeat);
fragment float4 sky(VO i [[stage_in]],constant U&u [[buffer(0)]],texture2d<float> A [[texture(0)]],texture2d<float> B [[texture(1)]]){float2 p=i.pos.xy/u.dpr,s=p;
 for(int k=0;k<u.nb;k++){float2 d=p-u.bh[k].xy;float r2=dot(d,d),R=u.bh[k].z;s-=d*R*R/(r2+R*R*.12)*exp(-r2/(R*R*90.));}
 float2 q=s-u.S*.5-u.sk.zw;q=float2(q.x*u.sk.x+q.y*u.sk.y,q.y*u.sk.x-q.x*u.sk.y)/dot(u.sk.xy,u.sk.xy)+u.DG*.5;
 float3 c=A.sample(sm,q/u.DG).rgb;if(u.bgMix>0.)c=mix(c,B.sample(sm,q/u.DG).rgb,u.bgMix);c=saturate((c-.5)*1.2+.5);c=saturate(c*u.br);float l=dot(c,float3(.2126,.7152,.0722));c=saturate(mix(float3(l),c,1.25));
 return float4(c+(fract(sin(dot(i.pos.xy,float2(12.9898,78.233)))*43758.5453)-.5)/255.,1.);}
// Same picture, cheaper: light only bends near a black hole, so the full maths above is drawn just there (18 radii; beyond that
// the bend is under 1/50 of a point) and everything else reads the backdrop directly. The grain comes from a small ready-made tile.
struct SK{float4 pos [[position]];float2 uv;};
vertex SK skyV(uint i [[vertex_id]],constant U&u [[buffer(0)]]){SK o;float2 t=float2((i<<1)&2,i&2);o.pos=float4(t*2.-1.,0,1);float2 q=float2(t.x,1.-t.y)*u.S-u.S*.5-u.sk.zw;q=float2(q.x*u.sk.x+q.y*u.sk.y,q.y*u.sk.x-q.x*u.sk.y)/dot(u.sk.xy,u.sk.xy)+u.DG*.5;o.uv=q/u.DG;return o;}
constant bool MIX [[function_constant(0)]];
static float4 tone(float3 c,float2 px,constant U&u,texture2d<half,access::read> N){half3 h=half3(saturate(saturate(c*1.2-.1)*u.br));half l=dot(h,half3(.2126h,.7152h,.0722h));return float4(float3(saturate(h*1.25h-l*.25h))+(float(N.read(uint2(px)&255u).r)-.5)/255.,1.);}
#define SKYARGS constant U&u [[buffer(0)]],texture2d<float> A [[texture(0)]],texture2d<float> B [[texture(1),function_constant(MIX)]],texture2d<half,access::read> N [[texture(2)]]
fragment float4 skyF(SK i [[stage_in]],SKYARGS){float3 c=A.sample(sm,i.uv).rgb;if(MIX)c=mix(c,B.sample(sm,i.uv).rgb,u.bgMix);return tone(c,i.pos.xy,u,N);}
// a 16-sided patch around each hole; same backdrop, nudged by the bend
vertex SK lensV(uint v [[vertex_id]],uint i [[instance_id]],constant U&u [[buffer(0)]]){uint n=v&1?16-(v+1)/2:v/2;float t=float(n)*.39269908;float2 p=u.bh[i].xy+float2(cos(t),sin(t))*u.bh[i].z*18.35;SK o;o.pos=float4(p.x/u.S.x*2.-1.,1.-p.y/u.S.y*2.,0,1);
 float2 q=p-u.S*.5-u.sk.zw;q=float2(q.x*u.sk.x+q.y*u.sk.y,q.y*u.sk.x-q.x*u.sk.y)/dot(u.sk.xy,u.sk.xy)+u.DG*.5;o.uv=q/u.DG;return o;}
fragment float4 lensF(SK i [[stage_in]],SKYARGS){float2 p=i.pos.xy/u.dpr,s=0;for(int k=0;k<u.nb;k++){float2 d=p-u.bh[k].xy;float r2=dot(d,d),R=u.bh[k].z,R2=R*R;if(r2<R2*336.7)s-=d*(R2/(r2+R2*.12)*exp(-r2/(R2*90.)));}
 float2 q=i.uv+float2(s.x*u.sk.x+s.y*u.sk.y,s.y*u.sk.x-s.x*u.sk.y)/(dot(u.sk.xy,u.sk.xy)*u.DG);float3 c=A.sample(sm,q).rgb;if(MIX)c=mix(c,B.sample(sm,q).rgb,u.bgMix);return tone(c,i.pos.xy,u,N);}
kernel void grain(texture2d<half,access::write> N [[texture(0)]],uint2 p [[thread_position_in_grid]]){N.write(half4(half(fract(sin(dot(float2(p)+.5,float2(12.9898,78.233)))*43758.5453))),p);}
// ---- the same picture in tiles, only where there is light ----
fragment float4 blackF(){return float4(0,0,0,1);}
kernel void lit(texture2d<float,access::read> A [[texture(0)]],device uchar*O [[buffer(0)]],uint2 c [[thread_position_in_grid]],uint2 n [[threads_per_grid]]){int w=int(A.get_width()),h=int(A.get_height());int2 a=int2(c)*32;float m=0;for(int y=max(0,a.y-2);y<min(h,a.y+34);y++)for(int x=max(0,a.x-2);x<min(w,a.x+34);x++){float3 t=A.read(uint2(x,y)).rgb;m=max(m,max(t.r,max(t.g,t.b)));}O[c.y*n.x+c.x]=uchar(m*255.+.5);}
vertex SK tileV(uint v [[vertex_id]],uint i [[instance_id]],constant U&u [[buffer(0)]],constant float4*T [[buffer(2)]]){float4 t=T[i];float2 q=float2(v&1?t.z:t.x,v&2?t.w:t.y),d=q-u.DG*.5,p=float2(d.x*u.sk.x-d.y*u.sk.y,d.x*u.sk.y+d.y*u.sk.x)+u.S*.5+u.sk.zw;SK o;o.uv=q/u.DG;o.pos=float4(p.x/u.S.x*2.-1.,1.-p.y/u.S.y*2.,0,1);return o;}
vertex SK bendV(uint v [[vertex_id]],uint i [[instance_id]],constant U&u [[buffer(0)]],constant float4*T [[buffer(2)]]){float4 t=T[i];float4 b=u.bh[int(t.x)];float2 p=b.xy+(float2(t.y+float(v&1),t.z+float(v>>1))/12.*2.-1.)*b.z*18.35;SK o;o.pos=float4(p.x/u.S.x*2.-1.,1.-p.y/u.S.y*2.,0,1);
 float2 q=p-u.S*.5-u.sk.zw;q=float2(q.x*u.sk.x+q.y*u.sk.y,q.y*u.sk.x-q.x*u.sk.y)/dot(u.sk.xy,u.sk.xy)+u.DG*.5;o.uv=q/u.DG;return o;}
struct Sp{float4 q;float4 c;float4 k;};     // centre + half axes · colour · kind
struct SO{float4 pos [[position]];float2 uv;float4 c [[flat]];float4 k [[flat]];};
vertex SO spriteV(uint v [[vertex_id]],uint i [[instance_id]],constant Sp*sp [[buffer(1)]],constant U&u [[buffer(0)]]){Sp s=sp[i];float2 c=float2(v&1,v>>1)*2.-1.;SO o;o.uv=c*.5+.5;float2 ax=s.q.zw,p=s.q.xy+ax*c.x*s.k.x+float2(-ax.y,ax.x)*c.y*s.k.y;o.pos=float4(p.x/u.S.x*2.-1.,1.-p.y/u.S.y*2.,0,1);o.c=s.c;o.k=s.k;return o;}
// clouds are round: draw a 16-sided shape that hugs every visible bit, not the empty space around it
vertex SO cloudV(uint v [[vertex_id]],uint i [[instance_id]],constant Sp*sp [[buffer(1)]],constant U&u [[buffer(0)]],constant float*rim [[buffer(2)]]){Sp s=sp[i];uint n=v&1?16-(v+1)/2:v/2;float t=float(n)*.39269908;float2 c=float2(cos(t),sin(t))*rim[n&15];SO o;o.uv=c*.5+.5;float2 ax=s.q.zw,p=s.q.xy+ax*c.x*s.k.x+float2(-ax.y,ax.x)*c.y*s.k.y;o.pos=float4(p.x/u.S.x*2.-1.,1.-p.y/u.S.y*2.,0,1);o.c=s.c;o.k=s.k;return o;}
fragment float4 cloudF(SO i [[stage_in]],texture2d<float> T [[texture(0)]]){return T.sample(sm,i.uv)*i.c.a;}
struct PU{float4 pos [[position]];float2 uv;float a [[flat]];uint s [[flat]];};
vertex PU puffV(uint v [[vertex_id]],uint i [[instance_id]],constant Sp*sp [[buffer(1)]],constant U&u [[buffer(0)]],constant ushort4*T [[buffer(4)]]){ushort4 t=T[i];Sp s=sp[t.x];float2 uv=float2(uint2(t.y+(v&1),t.z+(v>>1)))/float(t.w>>8),c=uv*2.-1.;PU o;o.uv=uv;float2 ax=s.q.zw,p=s.q.xy+ax*c.x*s.k.x+float2(-ax.y,ax.x)*c.y*s.k.y;o.pos=float4(p.x/u.S.x*2.-1.,1.-p.y/u.S.y*2.,0,1);o.a=s.c.a;o.s=t.w&255;return o;}
fragment float4 puffF(PU i [[stage_in]],texture2d_array<float> T [[texture(3)]]){return T.sample(sm,i.uv,i.s)*i.a;}
static float4 glow(float d){if(d>=1.)return float4(0.);float4 c=d<.2?mix(float4(255,250,240,1),float4(220,225,255,.4),d*5.):mix(float4(220,225,255,.4),float4(150,170,255,0),(d-.2)*1.25);return float4(c.rgb*c.a/255.,c.a);}
fragment float4 blobF(SO i [[stage_in]]){float2 q=i.uv*2.-1.;if(i.k.z>.5)return float4(i.c.rgb*i.c.a*(1.-i.uv.x)*smoothstep(1.,.2,abs(q.y)),0);return float4(glow(length(q)).rgb*i.c.a,0);} // comet tails and star flares
struct PO{float4 pos [[position]];float sz [[point_size]];float4 c [[flat]];float2 dir [[flat]];float hot [[flat]];float R [[flat]];float kd [[flat]];};
struct Bs{float4 a;float4 b;};
vertex PO farV(uint i [[vertex_id]],constant U&u [[buffer(0)]],device const Bs*st [[buffer(1)]]){float4 a=st[i].a,b=st[i].b,sk=u.sk;float2 p=a.xy-u.DG*.5;p=float2(p.x*sk.x-p.y*sk.y,p.x*sk.y+p.y*sk.x)+u.S*.5+sk.zw-u.va*(b.w>.5||a.z>1.?1.:fract(a.x*.137+a.y*.071))*(a.z>1.3?230.:150.);
 for(int k=0;k<u.nb;k++){float2 d=p-u.bh[k].xy;float r=length(d)+.01,E=u.bh[k].z;p+=d/r*(sqrt(r*r+4.*E*E)-r)*.5*exp(-r*r/(E*E*90.));}
 PO o;float s=length(sk.xy)*u.dpr;o.kd=b.w;float R=a.z*s,al=a.w;if(b.w<.5){if(R<.5){al*=R*R*4.;R=.5;}al*=1.-u.tw*.22*(.5+.5*sin(u.tm*(.6+fract(a.x*.37)*1.7)+a.y));}o.R=R;o.c=float4(b.rgb*al,al);o.sz=2.*R+2.;o.pos=float4(p.x/u.S.x*2.-1.,1.-p.y/u.S.y*2.,0,1);o.dir=0;o.hot=0;return o;}
vertex PO farNewV(uint i [[vertex_id]],constant U&u [[buffer(0)]],device const Bs*st [[buffer(7)]]){float4 a=st[i].a,b=st[i].b,sk=u.sk;float2 p=a.xy-u.DG*.5;p=float2(p.x*sk.x-p.y*sk.y,p.x*sk.y+p.y*sk.x)+u.S*.5+sk.zw-u.va*(b.w>.5||a.z>1.?1.:fract(a.x*.137+a.y*.071))*(a.z>1.3?230.:150.);
 for(int k=0;k<u.nb;k++){float2 d=p-u.bh[k].xy;float E=u.bh[k].z;if(dot(d,d)>E*E*700.)continue;float r=length(d)+.01;p+=d/r*(sqrt(r*r+4.*E*E)-r)*.5*exp(-r*r/(E*E*90.));}
 PO o;float s=length(sk.xy)*u.dpr;o.kd=b.w;float R=a.z*s,al=a.w;if(b.w<.5){if(R<.5){al*=R*R*4.;R=.5;}al*=1.-u.tw*.22*(.5+.5*sin(u.tm*(.6+fract(a.x*.37)*1.7)+a.y));}o.R=R;o.c=float4(b.rgb*al,al);o.sz=2.*R+2.;o.pos=float4(p.x/u.S.x*2.-1.,1.-p.y/u.S.y*2.,0,1);o.dir=0;o.hot=0;return o;}
fragment float4 farF(PO i [[stage_in]],float2 pc [[point_coord]]){float d=length(pc-.5)*(2.*i.R+2.);return i.c*(i.kd<.5?clamp(i.R-d+.5,0.,1.):pow(max(0.,1.-d/i.R),2.));}
static float3 sc(float ag){if(ag<0.)return float3(200,220,255)/255.;float a=min(1.,ag/100.);return a<.5?float3(170.+170.*a,200.+30.*a,255)/255.:float3(255.,245.-190.*(a-.5),225.-330.*(a-.5))/255.;}
vertex PO starVPrev(uint i [[vertex_id]],constant U&u [[buffer(0)]],device const Star*A [[buffer(1)]],device const Star*B [[buffer(2)]],constant Heavy&hv [[buffer(3)]]){
 float fade;float2 pp=between(A[i],B[i],u,fade);float4 a=float4(pp,B[i].a.zw),b=B[i].b;float dpr=u.dpr;bool fx=b.w>9e5;if(!fx&&fade==1.)b.z=mix(A[i].b.z,b.z,u.k);
 float am=abs(b.x),ag=b.y;float3 k=sc(ag);float al,s;
 if(fx){k=sc(b.z);al=.25+.5*fract(b.z*7.3);s=.55*dpr;al*=.75+.25*sin(b.z*91.+a.z);}
 else if(am<4.){k=mix(k,float3(205,195,235)/255.,.5);al=.35;s=.7*dpr;}else if(am<30.){al=.6;s=.9*dpr;}else{al=.95;s=(.45+pow(am,1./3.)*.22)*dpr;}
 float hh=0.;for(int j=0;j<u.nb;j++){float4 H=hv.h[63-j];float hz=hv.z[63-j],sz=szOf(H.z);
  if(!fx){float r=length(float3(a.xy-H.xy,b.z-hz));if(r<sz*12.){float hot=pow(smoothstep(sz*12.,sz,r),1.5);s=max(s,(.6+hot*.5)*dpr);float dop=1.+.9*dot(normalize(a.zw+1e-4),float2(.8,-.6));k=mix(k,mix(float3(1.,.55,.25),float3(1.,.93,.8),hot)*max(.2,dop),hot);al=max(al,hot*.9*max(.25,dop*.6));}
   if(b.z>hz&&distance(a.xy+b.z*u.va,H.xy+hz*u.va)<sz*.62)al=0.;}
  hh=max(hh,smoothstep(5.,1.5,length(float3(a.xy-H.xy,(fx?900.:b.z)-hz))/sz));}
 PO o;o.hot=hh;o.dir=normalize(float2(a.z,-a.w)+1e-5);s=max(s,1.6*dpr)*(1.+hh*.8);float z=fx?150.+250.*fract(b.z*3.7):b.z,zs=fx?1.:clamp(1.-z/620.,.55,1.7);s*=mix(1.,zs,.75);al*=mix(1.,zs,.8)*fade;
 float2 dv=a.xy+z*u.va-u.S*.5;dv-=u.S*floor(dv/u.S+.5);float2 p=dv+u.S*.5;o.pos=float4(p.x/u.S.x*2.-1.,1.-p.y/u.S.y*2.,0,1);al*=min(1.,s*s);o.c=float4(k*al,al);o.R=s<2.2?s*.5:0.;o.sz=s<2.2?3.2:s;o.kd=0;return o;}
vertex PO starV(uint i [[vertex_id]],constant U&u [[buffer(0)]],device const Star*A [[buffer(5)]],device const Star*B [[buffer(6)]],constant Heavy&hv [[buffer(3)]]){
 float fade;float2 pp=between(A[i],B[i],u,fade);float4 a=float4(pp,B[i].a.zw),b=B[i].b;float dpr=u.dpr;bool fx=b.w>9e5;if(!fx&&fade==1.)b.z=mix(A[i].b.z,b.z,u.k);
 float am=abs(b.x),ag=b.y;float3 k=sc(ag);float al,s;
 if(fx){k=sc(b.z);al=.25+.5*fract(b.z*7.3);s=.55*dpr;al*=.75+.25*sin(b.z*91.+a.z);}
 else if(am<4.){k=mix(k,float3(205,195,235)/255.,.5);al=.35;s=.7*dpr;}else if(am<30.){al=.6;s=.9*dpr;}else{al=.95;s=(.45+pow(am,1./3.)*.22)*dpr;}
 float hh=0.;for(int j=0;j<u.nb;j++){float4 H=hv.h[63-j];float hz=hv.z[63-j],sz=H.z;{float2 q=a.xy-H.xy;float far_=sz*12.+24.;if(dot(q,q)>far_*far_)continue;}
  if(!fx){float r=length(float3(a.xy-H.xy,b.z-hz));if(r<sz*12.){float hot=pow(smoothstep(sz*12.,sz,r),1.5);s=max(s,(.6+hot*.5)*dpr);float dop=1.+.9*dot(normalize(a.zw+1e-4),float2(.8,-.6));k=mix(k,mix(float3(1.,.55,.25),float3(1.,.93,.8),hot)*max(.2,dop),hot);al=max(al,hot*.9*max(.25,dop*.6));}
   if(b.z>hz&&distance(a.xy+b.z*u.va,H.xy+hz*u.va)<sz*.62)al=0.;}
  hh=max(hh,smoothstep(5.,1.5,length(float3(a.xy-H.xy,(fx?900.:b.z)-hz))/sz));}
 PO o;o.hot=hh;o.dir=normalize(float2(a.z,-a.w)+1e-5);s=max(s,1.6*dpr)*(1.+hh*.8);float z=fx?150.+250.*fract(b.z*3.7):b.z,zs=fx?1.:clamp(1.-z/620.,.55,1.7);s*=mix(1.,zs,.75);al*=mix(1.,zs,.8)*fade;
 float2 dv=a.xy+z*u.va-u.S*.5;dv-=u.S*floor(dv/u.S+.5);float2 p=dv+u.S*.5;o.pos=float4(p.x/u.S.x*2.-1.,1.-p.y/u.S.y*2.,0,1);al*=min(1.,s*s);o.c=float4(k*al,al);o.R=s<2.2?s*.5:0.;o.sz=s<2.2?3.2:s;o.kd=0;return o;}
// The smallest stars are about one pixel wide. Read at a single point they blink as they cross from pixel to pixel; this soft dot
// gives off the same total light wherever it sits, so they glide.
fragment float4 starF(PO i [[stage_in]],float2 pc [[point_coord]]){
 if(i.R>0.){float2 d=(pc-.5)*3.2;return max(float4(0),i.c*(1.+i.hot*.3)-.003)*(1.344*i.R*i.R*.7215)*max(0.,exp(-dot(d,d)*2.174)-.0067);}
float2 q=(pc-.5)*2.;q.y=-q.y;float e=1.+i.hot*1.2,d=length(float2(dot(q,i.dir),dot(q,float2(-i.dir.y,i.dir.x))*e));float4 c=i.c*smoothstep(1.,0.,d)*(1.+i.hot*.3);return max(float4(0),(c-.0098)*1.43);}
// ---- big stars, black holes, flashes, twinkles ----
struct Li{float4 rect,color,shape;};struct LO{float4 pos [[position]];float2 p;float4 color [[flat]];float4 shape [[flat]];};
vertex LO lightV(uint v [[vertex_id]],uint i [[instance_id]],constant U&u [[buffer(0)]],constant Li*it [[buffer(1)]]){Li l=it[i];LO o;o.color=l.color;o.shape=l.shape;o.p=(float2(v&1,v>>1)*2.-1.)*l.rect.z;float2 q=(l.rect.xy+o.p*l.rect.w)/u.S;o.pos=float4(q*float2(2,-2)+float2(-1,1),0,1);return o;}
static float spk(float ac,float al,float len,float w){if(al<0.||al>len)return 0.;float t=al/len,wid=w*(1.+t*1.5);return exp(-ac*ac/(wid*wid))*pow(1.-t,2.4)/(1.+al*.08);}
static float4 over(float4 a,float4 b){return a+(1.-a.a)*b;}
static float4 ring(float d,float width,float a){float t=clamp((d-.95)/(.3+width),0.,1.);float4 c=t<.25?mix(float4(255,200,130,0),float4(255,215,160,1),4.*t):t<.6?mix(float4(255,215,160,1),float4(255,150,70,.35),(t-.25)/.35):mix(float4(255,150,70,.35),float4(255,120,40,0),(t-.6)/.4);return float4(c.rgb*c.a/255.,c.a)*a;}
fragment float4 lightF(LO i [[stage_in]],constant U&u [[buffer(0)]]){float2 p=i.p;float4 color=i.color,shape=i.shape;float d=length(p),sz=shape.y,dx=fwidth(p.x),tm=u.tm;
 if(shape.x<0.){float edge=clamp((.75-abs(d-.8*sz))/dx+.5,0.,1.);return over(color*edge,glow(d/sz)*shape.w);}
 if(shape.x==2.){float2 q=p/sz;float r=length(q)/1.6,a=r<.45?mix(.97,.9,r/.45):r<.75?mix(.9,.4,(r-.45)/.3):.4*max(0.,(1.-r)*4.);float4 disk=float4(0,0,0,a);if(shape.z*.16>=.01)disk=over(ring(length(q),.9,shape.z*.16),disk);if(shape.z*.10>=.01)disk=over(ring(length(q+float2(.1*shape.w,0)),.6,shape.z*.1),disk);return disk*(color.a);}
 if(shape.x==1.){float2 c=clamp((.8-abs(p))/dx+.5,0.,1.);return color*c.x*c.y;}
 float4 halo=shape.z>0.?glow(d/shape.z)*shape.w:float4(0.);float cov=0.,lines=0.;for(int a=0;a<4;a++)for(int j=0;j<4;j++){float2 q=p+dx*((float2(a,j)+.5)*.25-.5);cov+=float(dot(q,q)<sz*sz);}
 if(shape.x>3.){float ph=dot(color.rgb,float3(37.,91.,53.))+sz*13.,br=.78+.14*sin(tm*1.1+ph)+.08*sin(tm*2.9+ph*1.7),L=shape.x*1.35*(.88+.12*sin(tm*.45+ph*.6));float2 b=abs(p);float w=max(.35,dx*.9);
  float s1=spk(b.x,b.y,L,w),s2=spk(abs(dot(b,float2(.8660254,-.5))),dot(b,float2(.5,.8660254)),L*.8,w),s3=spk(b.y,b.x,L*.35,w*.8)*.6,sh=.85+.15*sin(length(p)*.9-tm*2.+ph);lines=(s1+s2+s3)*br*sh*16.;}
 float4 core=color*(cov/16.);if(shape.x==3.)return min(float4(1.),core+halo);float4 s=float4(mix(color.rgb,float3(color.a),.45),color.a);return over(core,over(s*min(1.,.75*lines/16.),halo));}
