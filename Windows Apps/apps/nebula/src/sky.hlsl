// The whole picture and its gravity, brought over from the Mac's Metal version. Same maths, same numbers.
struct Star{float4 a;float4 b;};            // a = place, speed | b = mass, age, depth, depth speed (b.w>9e5: fixed far star)
cbuffer U:register(b0){ // k = how far between two gravity steps
 float2 S,G;float2 va,drift;float4 sk;float dpr,DG,tm,tw;float kk,T,bgMix,br;
 float dt,Gc;uint seed;int NH;int NR,NB,nb,nHalo;float4 grab;float2 gthrow;float gk,clk;
 float4 rip[4],cl[5],bu[4],bv[4],gal,gal2,gal3,gal4,bh[9],halo[4],halo2[4];};
cbuffer Heavy:register(b1){float4 hv_h[64];float4 hv_z[16];};
struct Sp{float4 q,c,k;};
cbuffer Clouds:register(b2){Sp clouds[10];};
cbuffer BG:register(b3){float g_DG,SO,LST,NHs,SPAN,SC,g1,g2;float4 C1[7],C2[7];};
Texture2D<float4> A:register(t0);Texture2D<float4> B:register(t1);Texture2D<float> Nz:register(t2);Texture2DArray<float4> Ct:register(t3);Texture2D<float> Hash:register(t4);
StructuredBuffer<Star> S0:register(t5);StructuredBuffer<Star> S1:register(t6);StructuredBuffer<float4> F:register(t7);StructuredBuffer<int> Gi:register(t8);
RWStructuredBuffer<Star> Out:register(u0);RWStructuredBuffer<int> Grid:register(u1);RWStructuredBuffer<float4> Fo:register(u2);RWStructuredBuffer<uint> Lit:register(u3);
SamplerState sm:register(s0);SamplerState wr:register(s1);
float zOf(int i){return hv_z[(uint)i>>2][(uint)i&3];}
uint hu(uint x){x^=x>>16;x*=0x7feb352du;x^=x>>15;x*=0x846ca68bu;x^=x>>16;return x;}
float szOf(float m){return .7+pow(max(m,0.),1./3.)*.42;}
float2 gmod(float2 a,float2 b){return a-b*floor(a/b);}
#define rnd(n) (float(hu(ID*0x9E3779B9u^hu(uint(n)*0x85ebca6bu+seed)))*(1./4294967296.))
float3 fieldAt(float2 p){int gx=int(G.x);float2 q=p/(S/G)-.5,i0=floor(q),f=q-i0;int2 a=int2(clamp(i0,0.,G-1.)),b=int2(clamp(i0+1.,0.,G-1.));
 return lerp(lerp(F[a.y*gx+a.x].xyz,F[a.y*gx+b.x].xyz,f.x),lerp(F[b.y*gx+a.x].xyz,F[b.y*gx+b.x].xyz,f.x),f.y);}
// place between two gravity steps, following the curve of the path
float2 between(Star s0,Star s1,out float fade){float2 d=s1.a.xy-s0.a.xy;d-=S*round(d/S);fade=1.;float2 v0=(s0.a.zw+drift)*T,v1=(s1.a.zw+drift)*T;
 float k2=kk*kk,k3=k2*kk;float2 r=s0.a.xy+d*(3.*k2-2.*k3)+v0*(k3-2.*k2+kk)+v1*(k3-k2);
 if(s1.b.w>9e5)r=s1.a.xy-d*(1.-kk);else if(length(d-v1)>12.){fade=kk;r=s1.a.xy-v1*(1.-kk);}
 return r;}
[numthreads(64,1,1)]void bake(uint i:SV_DispatchThreadID){float f;Star o=S0[i],s=Out[i];float2 p=between(o,s,f);s.a.xy=gmod(p,S);if(s.b.w<9e5){s.a.zw=lerp(o.a.zw,s.a.zw,kk);s.b.z=lerp(o.b.z,s.b.z,kk);}Out[i]=s;}
// The Mac adds the stars up on its processor. Here they stay on the card: whole numbers, so many stars can add to one cell at once.
#define FX 256.
[numthreads(64,1,1)]void splat(uint i:SV_DispatchThreadID){Star s=S1[i];if(s.b.w>9e5||!(s.a.x>=0.&&s.a.y>=0.))return;uint n,st;S1.GetDimensions(n,st);float2 cs=S/G;int2 c=min(int2(G)-1,int2(s.a.xy/cs));float m=abs(s.b.x)*10000./float(n)*FX;float2 o=s.a.xy-(float2(c)+.5)*cs;int j=(c.y*int(G.x)+c.x)*3;
 InterlockedAdd(Grid[j],int(m+.5));InterlockedAdd(Grid[j+1],int(round(m*o.x)));InterlockedAdd(Grid[j+2],int(round(m*o.y)));}
[numthreads(8,6,1)]void field(uint2 c:SV_DispatchThreadID){int gx=int(G.x),n=gx*int(G.y);float2 cs=S/G,ca=(float2(c)+.5)*cs,acc=0;int me=int(c.y)*gx+int(c.x);
 [loop]for(int j=0;j<n;j++){int m=Gi[j*3];if(m<=0||j==me)continue;float2 d=(float2(j%gx,j/gx)+.5)*cs+float2(Gi[j*3+1],Gi[j*3+2])/float(m)-ca;float q=rsqrt(dot(d,d)+400.);acc+=d*(m/FX*q*q*q);}
 Fo[me]=float4(acc*Gc,Gi[me*3]/FX/(cs.x*cs.y),0);}
[numthreads(64,1,1)]void stepStars(uint ID:SV_DispatchThreadID){
 const float ZR=320.;Star I=S1[ID],O=I;float4 a=I.a,b=I.b;float2 p=a.xy,v=a.zw,off=b.zw;float am=abs(b.x),ag=b.y;float2 cc=float2(ID%1024,ID/1024);
 if(b.w>9e5){float2 q=a.xy-S*.5;float w=dt*2e-5;q=float2(cos(w)*q.x-sin(w)*q.y,sin(w)*q.x+cos(w)*q.y);O.a=float4(gmod(q+S*.5,S),a.zw);Out[ID]=O;return;}
 if(gal.z>0.&&am<=10.&&rnd(1)<gal.z){float t=rnd(2),r=12.+pow(t,.75)*gal.w,arms=gal2.y,w=gal2.z,th;
  if(rnd(3)<.22){th=rnd(4)*6.2832;r=4.+gal.w*.18*sqrt(-2.*log(max(rnd(13),1e-4)))*.6;t=.05;}else if(rnd(14)<.25)th=rnd(4)*6.2832;else th=gal2.w+floor(rnd(5)*arms)/arms*6.2832+w*log(r/10.)*1.7+(rnd(6)-.5)*.55*(1.-t*.4);
  r*=1.+(rnd(7)-.5)*.1;float2 d=float2(cos(th),sin(th));float ox=d.x*r,oy=d.y*r;p=gal.xy+gal4.xy*ox+float2(-gal4.y,gal4.x)*oy*gal4.z;off.x=oy*sqrt(1.-gal4.z*gal4.z)+gal4.w+(rnd(18)-.5)*r*.07;float s2=r*r+100.,ac=Gc*2.*gal2.x*r/(s2*sqrt(s2))+Gc*gal3.x*t*r/pow(r*r+900.,1.5);
  float vv=sqrt(ac*r);float2 pv=float2(-d.y,d.x)*vv*w*(.95+.08*rnd(15))+(float2(rnd(16),rnd(17))-.5)*vv*.16;v=gal4.xy*pv.x+float2(-gal4.y,gal4.x)*pv.y*gal4.z+gal3.yz;off.y=pv.y*sqrt(1.-gal4.z*gal4.z);am=gal3.w>0.?(rnd(8)<.1?30.+rnd(9)*60.:(rnd(10)<.65?4.+rnd(11)*6.:1.)):(rnd(8)<.06?30.+rnd(9)*60.:(rnd(10)<.25?4.+rnd(11)*6.:1.));ag=rnd(12)*(t*70.+5.);
  O.a=float4(gmod(p,S),v);O.b=float4(am,ag,off);Out[ID]=O;return;}
 int k;[loop]for(k=0;k<NB;k++){if(am<=4.&&rnd(20+k)<bu[k].w){float an=rnd(30+k)*6.2832,s=.8+rnd(40+k)*4.;float2 d=float2(cos(an),sin(an));float uz=rnd(51)*2.-1.;p=bu[k].xy+d*bu[k].z*rnd(50);v=bv[k].xy+d*s*sqrt(1.-uz*uz);off=float2(bv[k].z,uz*s);ag=0.;}}
 [loop]for(k=0;k<NR;k++){float2 d=p-rip[k].xy;float r=length(d)+1.,e=r-rip[k].z;if(abs(e)<40.)v+=d/r*sin(e/40.*3.1416)*rip[k].w*.4*dt;}
 bool dive=frac(sin(dot(cc,float2(12.9898,78.233)))*43758.5453)<.1;float3 fd=fieldAt(p);float2 acc=fd.xy*.55*clamp(1.-fd.z/.03,-.6,1.);float az=0.;bool near=false,dead=false;float sp=szOf(am);
 // your hand: a light, steady pull
 if(grab.x>0.){float2 d=grab.yz-p;d-=S*round(d/S);float r2=dot(d,d),R=grab.w,c2=R*R*.12;acc+=d*(gk*R*R/((r2+c2)*sqrt(r2+c2)));float q=exp(-r2/(R*R*4.));acc+=(gthrow-v)*.05*sqrt(gk/.55)*q;near=near||r2<R*R*9.;}
 // slow gathering: a faint, invisible well of gravity that stars settle into, turning, until it looks like a small galaxy
 bool held=false;[loop]for(k=0;k<nHalo;k++){float4 h=halo[k],o=halo2[k];if(h.w<=0.)continue;float2 d=p-h.xy;d-=S*round(d/S);float R=h.z,ci=o.z,si=sqrt(1.-ci*ci);float dd=length(d);if(dd>R*9.)continue;
  float own=float(hu(ID*77u+uint(k)*1013u+7u))*(1./4294967296.);if(own>.62*h.w)continue;uint hj=hu(ID*131u+uint(k)*17u);float j1=float(hj&1023u)/1023.,j2=float((hj>>10)&1023u)/1023.,j3=float((hj>>20)&1023u)/1023.;d-=(float2(j1,j2)-.5)*R*.16;float2 q=float2(dot(d,o.xy),dot(d,float2(-o.y,o.x))/ci);float r=length(q)+1e-3;if(r>R*2.1){if(own<.17*h.w)p-=d/max(dd,1e-3)*.07*dt;continue;}
  float u1=float(hu(ID*31u+uint(k)*7u))*(1./4294967296.),rt=R*(.04+1.35*pow(u1,1.7)),th=atan2(q.y,q.x),w1=o.w<0.?-1.:1.,V0=.52*(.72+.56*j3)*r/(r+R*.16);
  float ph=2.*(th+w1*log(max(r,4.)/R)*2.1-w1*clk*.0011),lin=1.-.46*cos(ph);float2 er=q/r,et=float2(-er.y,er.x)*w1;
  float2 w=et*V0*lin+er*clamp((rt-r)*.006,-.22,.22);float2 want=o.xy*w.x+float2(-o.y,o.x)*w.y*ci;float zt=(o.w<0.?-o.w:o.w)-200.+q.y*si;
  float hand=0.;if(grab.x>0.){float2 e=grab.yz-p;hand=exp(-dot(e,e)/(grab.w*grab.w*6.));}float hold_=lerp(.004,.16,smoothstep(2.,1.3,r/R))*(1.-hand),g=smoothstep(2.1,1.7,r/R)*hold_*dt;float2 cp=-er*(V0*lin)*(V0*lin)/r*smoothstep(2.,1.3,r/R)*(1.-hand);v+=(want-v)*min(1.,g)+(o.xy*cp.x+float2(-o.y,o.x)*cp.y*ci)*dt;off.y+=(clamp((zt-off.x)*.006,-.5,.5)-off.y)*min(1.,g);acc=0.;held=true;break;}
 [loop]for(k=0;k<NH;k++){float4 h=hv_h[k];float2 d=h.xy-p;float dz=zOf(k)-off.x;float hs=szOf(h.z),r2=dot(d,d)+dz*dz,rr=(h.w==1.?hs*.8:hs)+sp*.3;
  if(r2<rr*rr){dead=true;break;}
  if(held&&h.w!=1.)continue;
  float s2=r2+(h.w==1.?25.:100.);float f=Gc*(h.w==1.?2.:1.)*h.z/(s2*sqrt(s2));if(h.w!=1.&&r2<90000.)f+=Gc*h.z*.0035/s2;if(h.w==1.){float q=r2/(hs*hs*676.);f/=1.+q*q;}acc+=d*f;az+=dz*f;if(h.w==1.&&r2<6400.)near=true;
  if(h.w==1.&&!dive){float RR=hs*10.,r=sqrt(r2);if(r<RR){float3 n=float3(d,dz)/r,w=float3(v,off.y);float s=length(w)+1e-4,vr=dot(w,n);if(vr>0.){float3 tg=w-n*vr;float tl=length(tg);float3 ax;if(tl>.03*s)ax=tg/tl;else ax=normalize(cross(n,normalize(float3(.3,.5,1.)+frac(h.z*.013))));float want=smoothstep(RR,RR*.28,r)*.995;if(tl<want*s){tl=lerp(tl,want*s,min(1.,dt*s/r*8.));w=ax*tl+n*sqrt(max(0.,s*s-tl*tl));v=w.xy;off.y=w.z;}}}}
  if(h.w==1.&&dive){float R=hs*4.;if(r2<R*R){float q=1.-sqrt(r2)/R;acc+=d/(length(d)+1e-4)*.002*q*length(v)+(float2(rnd(80+k),rnd(90+k))-.5)*.06*q;v*=1.-.003*q*dt;off.y*=1.-.003*q*dt;}}}
 if(dead){if(rnd(60)<.6){int c=min(4,int(rnd(61)*5.));float an=rnd(62)*6.2832,dd=sqrt(rnd(63))*cl[c].z*.7;p=gmod(cl[c].xy+float2(cos(an),sin(an))*dd,S);v=0;off=float2((rnd(71)*2.-1.)*ZR,0);am=rnd(64)<.04?30.+rnd(65)*80.:1.;ag=0.;}
  else{off=float2((rnd(71)*2.-1.)*ZR,0);p=float2(rnd(66),rnd(67))*S;v=(float2(rnd(68),rnd(69))-.5)*.3;am=1.;ag=rnd(70)*60.;}}
 else{
  // currents: broad, slowly shifting swirls that only turn a star, so paths wander and swoop
  if(!held&&!near){float2 t=p/S*6.2831853;float c=clk*.0011,z=off.x*.0045;float w=sin(3.*t.x+t.y+z+c)+sin(-2.*t.x+2.*t.y+1.7*z-2.*c+1.3)+.8*sin(5.*t.x-t.y-z+3.*c+4.1)+.6*sin(4.*t.x+3.*t.y+2.*z-c+2.2);w*=.013*dt;float cs=cos(w),sn=sin(w);v=float2(cs*v.x-sn*v.y,sn*v.x+cs*v.y);}
  v+=acc*dt;float cap=near?18.:8.;if(grab.x>0.)cap=max(cap,22.*sqrt(gk/.55));float s=length(v);if(s>cap)v*=cap/s;p=gmod(p+(v+drift)*dt,S);off.y+=az*dt;off.y=clamp(off.y,-cap,cap);off.x+=off.y*dt;if(abs(off.x)>ZR&&off.x*off.y>0.)off.y*=-1.;
  ag+=dt*sqrt(am)/(am<30.?4000.:400.);if(ag>100.){if(am>=30.){am=max(4.,am*.3);ag=-1e4;}else ag=0.;}}
 O.a=float4(p,v);O.b=float4(am,ag,off);Out[ID]=O;}
// ---- backdrop ----
float4 full(uint i:SV_VertexID):SV_Position{return float4(float2((i<<1)&2,i&2)*2.-1.,0,1);}
float n_(float2 p){float2 f0=floor(p),t=p-f0;int2 c=int2(f0)&255;float4 g=Hash.GatherRed(wr,(float2(c)+1.)/256.);t=t*t*(3.-2.*t);return lerp(lerp(g.w,g.z,t.x),lerp(g.x,g.y,t.x),t.y);}
float f(float2 p,int oc){float t=0.,a=.5;[loop]for(int k=0;k<oc;k++){t+=a*n_(p);p=p*2.03+float2(3.1,1.7);a*=.5;}return t;}
float pq(float2 u){float q=f(float2(u.x*1.3+f(u*3.1,3)*.5,u.y*.55+7.),5);return smoothstep(0.,1.,(q-.49)*3.5);}
float4 backdrop(float4 pos:SV_Position):SV_Target{const float D=0.017453292519943295;float DG=g_DG;float2 P=pos.xy*SC-.5,u=P/DG*5.+SO*float2(1.,.7);
 float dx=(P.x-DG/2.)*NHs,dy=P.y-DG/2.,r=length(float2(dx,dy)),d=(90.-r/(DG/2.)*SPAN)*NHs*D,a=LST*D-atan2(dx,dy),AG=192.85948*D,G=27.12825*D;
 float sb=sin(d)*sin(G)+cos(d)*cos(G)*cos(a-AG),b=asin(clamp(sb,-1.,1.))/D,l=122.93192-atan2(cos(d)*sin(a-AG),sin(d)*cos(G)-cos(d)*sin(G)*cos(a-AG))/D;l=l+180.;l=l-360.*floor(l/360.)-180.;
 float wv=1.+.35*sin(l*D*3.);float bd=exp(-b*b/(242.*wv)),gb=.35+2.2*exp(-l*l/1568.);
 float wq=f(u+1.4*float2(f(u+float2(1.3,0),4),f(u+float2(0,2.1),4)),6),gr=f(u*9.,3),gr2=f(u*22.+float2(3,0),2);
 float mw=pow(bd,1.6)*(.25+.9*max(0.,wq-.35))*(.55+.8*gr*gr2),core=pow(bd,4.)*.3*gb;float3 c=mw*float3(.62,.56,.6)+core*float3(1.,.85,.65);
 [loop]for(int k=0;k<7;k++){float2 e=(P-C1[k].xy)/C1[k].z;float e2=dot(e,e);if(e2>4.)continue;float env=exp(-e2*1.3),s=C2[k].w,O=C1[k].w;float nv=f(u*s+O+float2(wq*1.2,0),6),fil=1.-abs(f(u*s*2.3+float2(O,0),5)*2.-1.);c+=C2[k].rgb*env*(pow(max(0.,nv-.38),1.4)*2.6+pow(max(0.,fil),10.)*.18*env);}
 float l1=1.-abs(f(u*2.1+float2(9,0),6)*2.-1.),l2=f(u*4.5+float2(30,0),5),dust=min(.95,pow(max(0.,l1-.55),1.2)*3.5*(.4+bd)+max(0.,l2-.58)*2.2);c*=1.-dust;
 float Pd=pq(u),Pl=pq(u+float2(-.01,.018)),rim=min(1.,max(0.,Pd-Pl)*2.4),gl=min(1.,(c.r+c.g+c.b)*1.4)+.15,sh=.35+.65*f(u*6.+float2(5,0),3);
 c=c*(1.-Pd*.95)+Pd*float3(.2,.11,.05)*sh*gl+rim*float3(.9,.62,.3)*gl;return float4(float3(.85,.85,.9)*(1.-exp(-c*1.1)),1.);}
// each 32-pixel cell's brightest value
[numthreads(8,4,1)]void lit(uint2 c:SV_DispatchThreadID){uint w,h;A.GetDimensions(w,h);uint cn=uint(ceil(DG/32.));if(c.x>=cn||c.y>=cn)return;int n=int(32./SC),pad=2;int2 a=int2(c)*n;float m=0;[loop]for(int y=max(0,a.y-pad);y<min(int(h),a.y+n+pad);y++)[loop]for(int x=max(0,a.x-pad);x<min(int(w),a.x+n+pad);x++){float3 t=A[uint2(x,y)].rgb;m=max(m,max(t.r,max(t.g,t.b)));}Lit[c.y*cn+c.x]=uint(m*255.+.5);}
// ---- the picture: only tiles that hold light ----
struct SK{float4 pos:SV_Position;float2 uv:TEXCOORD0;};
float4 ndc(float2 p){return float4(p.x/S.x*2.-1.,1.-p.y/S.y*2.,0,1);}
float3 back(float2 uv){float3 c=A.SampleLevel(sm,uv,0).rgb;
#ifdef MIX
 c=lerp(c,B.SampleLevel(sm,uv,0).rgb,bgMix);
#endif
 return c;}
float4 tone(float3 c,float2 px){float3 h=saturate(saturate(c*1.2-.1)*br);float l=dot(h,float3(.2126,.7152,.0722));return float4(saturate(h*1.25-l*.25)+(Nz[uint2(px)&255u]-.5)/255.,1.);}
float4 skyF(SK i):SV_Target{return tone(back(i.uv),i.pos.xy);}
SK tileV(uint v:SV_VertexID,float4 t:I0){float2 q=float2(v&1?t.z:t.x,v&2?t.w:t.y),d=q-DG*.5,p=float2(d.x*sk.x-d.y*sk.y,d.x*sk.y+d.y*sk.x)+S*.5+sk.zw;SK o;o.uv=q/DG;o.pos=ndc(p);return o;}
SK bendV(uint v:SV_VertexID,float4 t:I0){float4 b=bh[int(t.x)];float2 p=b.xy+(float2(t.y+float(v&1),t.z+float(v>>1))/12.*2.-1.)*b.z*18.35;SK o;o.pos=ndc(p);
 float2 q=p-S*.5-sk.zw;q=float2(q.x*sk.x+q.y*sk.y,q.y*sk.x-q.x*sk.y)/dot(sk.xy,sk.xy)+DG*.5;o.uv=q/DG;return o;}
float4 lensF(SK i):SV_Target{float2 p=i.pos.xy/dpr,s=0;[loop]for(int k=0;k<nb;k++){float2 d=p-bh[k].xy;float r2=dot(d,d),R=bh[k].z,R2=R*R;if(r2<R2*336.7)s-=d*(R2/(r2+R2*.12)*exp(-r2/(R2*90.)));}
 float2 q=i.uv+float2(s.x*sk.x+s.y*sk.y,s.y*sk.x-s.x*sk.y)/(dot(sk.xy,sk.xy)*DG);return tone(back(q),i.pos.xy);}
struct PU{float4 pos:SV_Position;float2 uv:TEXCOORD0;nointerpolation float a:TEXCOORD1;nointerpolation uint s:TEXCOORD2;};
PU puffV(uint v:SV_VertexID,uint4 t:I0){Sp s=clouds[t.x];float2 uv=float2(t.y+(v&1),t.z+(v>>1))/16.,c=uv*2.-1.;PU o;o.uv=uv;float2 ax=s.q.zw,p=s.q.xy+ax*c.x*s.k.x+float2(-ax.y,ax.x)*c.y*s.k.y;o.pos=ndc(p);o.a=s.c.a;o.s=t.w;return o;}
float4 puffF(PU i):SV_Target{return Ct.SampleLevel(sm,float3(i.uv,i.s),0)*i.a;}
struct SO_{float4 pos:SV_Position;float2 uv:TEXCOORD0;nointerpolation float4 c:TEXCOORD1;nointerpolation float4 k:TEXCOORD2;};
SO_ spriteV(uint v:SV_VertexID,float4 q:I0,float4 col:I1,float4 k:I2){float2 c=float2(v&1,v>>1)*2.-1.;SO_ o;o.uv=c*.5+.5;float2 ax=q.zw,p=q.xy+ax*c.x*k.x+float2(-ax.y,ax.x)*c.y*k.y;o.pos=ndc(p);o.c=col;o.k=k;return o;}
float4 glow(float d){if(d>=1.)return 0.;float4 c=d<.2?lerp(float4(255,250,240,1),float4(220,225,255,.4),d*5.):lerp(float4(220,225,255,.4),float4(150,170,255,0),(d-.2)*1.25);return float4(c.rgb*c.a/255.,c.a);}
float4 blobF(SO_ i):SV_Target{float2 q=i.uv*2.-1.;if(i.k.z>.5)return float4(i.c.rgb*i.c.a*(1.-i.uv.x)*smoothstep(1.,.2,abs(q.y)),0);return float4(glow(length(q)).rgb*i.c.a,0);} // comet tails and star flares
struct PO{float4 pos:SV_Position;float2 pc:TEXCOORD0;nointerpolation float4 c:TEXCOORD1;nointerpolation float4 d:TEXCOORD2;}; // d = direction, heat, radius (or kind, radius)
float4 corner(float2 p,uint v,float sz,out float2 pc){float2 c=float2(v&1,v>>1);pc=c;return ndc(p+(c-.5)*sz/dpr);}
PO farNewV(uint v:SV_VertexID,float4 a:I0,float4 b:I1){float2 p=a.xy-DG*.5;p=float2(p.x*sk.x-p.y*sk.y,p.x*sk.y+p.y*sk.x)+S*.5+sk.zw-va*(b.w>.5||a.z>1.?1.:frac(a.x*.137+a.y*.071))*(a.z>1.3?230.:150.);
 [loop]for(int k=0;k<nb;k++){float2 d=p-bh[k].xy;float E=bh[k].z;if(dot(d,d)>E*E*700.)continue;float r=length(d)+.01;p+=d/r*(sqrt(r*r+4.*E*E)-r)*.5*exp(-r*r/(E*E*90.));}
 PO o;float s=length(sk.xy)*dpr;float R=a.z*s,al=a.w;if(b.w<.5){if(R<.5){al*=R*R*4.;R=.5;}al*=1.-tw*.22*(.5+.5*sin(tm*(.6+frac(a.x*.37)*1.7)+a.y));}o.c=float4(b.rgb*al,al);o.pos=corner(p,v,2.*R+2.,o.pc);o.d=float4(0,0,b.w,R);return o;}
float4 farF(PO i):SV_Target{float R=i.d.w,d=length(i.pc-.5)*(2.*R+2.);return i.c*(i.d.z<.5?clamp(R-d+.5,0.,1.):pow(max(0.,1.-d/R),2.));}
float3 sc(float ag){if(ag<0.)return float3(200,220,255)/255.;float a=min(1.,ag/100.);return a<.5?float3(170.+170.*a,200.+30.*a,255)/255.:float3(255.,245.-190.*(a-.5),225.-330.*(a-.5))/255.;}
PO starV(uint v:SV_VertexID,uint i:SV_InstanceID){
 Star s0=S0[i],s1=S1[i];float fade;float2 pp=between(s0,s1,fade);float4 a=float4(pp,s1.a.zw),b=s1.b;bool fx=b.w>9e5;if(!fx&&fade==1.)b.z=lerp(s0.b.z,b.z,kk);
 float am=abs(b.x);float3 k=sc(b.y);float al,s;
 if(fx){k=sc(b.z);al=.25+.5*frac(b.z*7.3);s=.55*dpr;al*=.75+.25*sin(b.z*91.+a.z);}
 else if(am<4.){k=lerp(k,float3(205,195,235)/255.,.5);al=.35;s=.7*dpr;}else if(am<30.){al=.6;s=.9*dpr;}else{al=.95;s=(.45+pow(am,1./3.)*.22)*dpr;}
 float hh=0.;[loop]for(int j=0;j<nb;j++){float4 H=hv_h[63-j];float hz=zOf(63-j),sz=H.z;float2 q=a.xy-H.xy;float far_=sz*12.+24.;if(dot(q,q)>far_*far_)continue;
  if(!fx){float r=length(float3(q,b.z-hz));if(r<sz*12.){float hot=pow(smoothstep(sz*12.,sz,r),1.5);s=max(s,(.6+hot*.5)*dpr);float dop=1.+.9*dot(normalize(a.zw+1e-4),float2(.8,-.6));k=lerp(k,lerp(float3(1.,.55,.25),float3(1.,.93,.8),hot)*max(.2,dop),hot);al=max(al,hot*.9*max(.25,dop*.6));}
   if(b.z>hz&&distance(a.xy+b.z*va,H.xy+hz*va)<sz*.62)al=0.;}
  hh=max(hh,smoothstep(5.,1.5,length(float3(q,(fx?900.:b.z)-hz))/sz));}
 PO o;s=max(s,1.6*dpr)*(1.+hh*.8);float z=fx?150.+250.*frac(b.z*3.7):b.z,zs=fx?1.:clamp(1.-z/620.,.55,1.7);s*=lerp(1.,zs,.75);al*=lerp(1.,zs,.8)*fade;
 float2 dv=a.xy+z*va-S*.5;dv-=S*floor(dv/S+.5);al*=min(1.,s*s);o.c=float4(k*al,al);bool tiny=s<2.2;o.pos=corner(dv+S*.5,v,tiny?3.2:s,o.pc);if(al<=0.)o.pos=float4(-9,-9,0,1);o.d=float4(normalize(float2(a.z,-a.w)+1e-5),hh,tiny?s*.5:0.);return o;}
// The smallest stars are about one pixel wide. This soft dot gives off the same total light wherever it sits, so they glide instead of blinking.
float4 starF(PO i):SV_Target{
 if(i.d.w>0.){float2 d=(i.pc-.5)*3.2;return max(0.,i.c*(1.+i.d.z*.3)-.003)*(1.344*i.d.w*i.d.w*.7215)*max(0.,exp(-dot(d,d)*2.174)-.0067);}
 float2 q=(i.pc-.5)*2.;q.y=-q.y;float e=1.+i.d.z*1.2,d=length(float2(dot(q,i.d.xy),dot(q,float2(-i.d.y,i.d.x))*e));float4 c=i.c*smoothstep(1.,0.,d)*(1.+i.d.z*.3);return max(0.,(c-.0098)*1.43);}
// ---- big stars, black holes, flashes, twinkles ----
struct LO{float4 pos:SV_Position;float2 p:TEXCOORD0;nointerpolation float4 color:TEXCOORD1;nointerpolation float4 shape:TEXCOORD2;};
LO lightV(uint v:SV_VertexID,float4 rect:I0,float4 color:I1,float4 shape:I2){LO o;o.color=color;o.shape=shape;o.p=(float2(v&1,v>>1)*2.-1.)*rect.z;o.pos=ndc(rect.xy+o.p*rect.w);return o;}
float spk(float ac,float al,float len,float w){if(al<0.||al>len)return 0.;float t=al/len,wid=w*(1.+t*1.5);return exp(-ac*ac/(wid*wid))*pow(max(0.,1.-t),2.4)/(1.+al*.08);}
float4 over(float4 a,float4 b){return a+(1.-a.a)*b;}
float4 ring(float d,float width,float a){float t=clamp((d-.95)/(.3+width),0.,1.);float4 c=t<.25?lerp(float4(255,200,130,0),float4(255,215,160,1),4.*t):t<.6?lerp(float4(255,215,160,1),float4(255,150,70,.35),(t-.25)/.35):lerp(float4(255,150,70,.35),float4(255,120,40,0),(t-.6)/.4);return float4(c.rgb*c.a/255.,c.a)*a;}
float4 lightF(LO i):SV_Target{float2 p=i.p;float4 color=i.color,shape=i.shape;float d=length(p),sz=shape.y,dx=fwidth(p.x);
 if(shape.x<0.){float edge=clamp((.75-abs(d-.8*sz))/dx+.5,0.,1.);return over(color*edge,glow(d/sz)*shape.w);}
 if(shape.x==2.){float2 q=p/sz;float r=length(q)/1.6,a=r<.45?lerp(.97,.9,r/.45):r<.75?lerp(.9,.4,(r-.45)/.3):.4*max(0.,(1.-r)*4.);float4 disk=float4(0,0,0,a);if(shape.z*.16>=.01)disk=over(ring(length(q),.9,shape.z*.16),disk);if(shape.z*.10>=.01)disk=over(ring(length(q+float2(.1*shape.w,0)),.6,shape.z*.1),disk);return disk*color.a;}
 if(shape.x==1.){float2 c=clamp((.8-abs(p))/dx+.5,0.,1.);return color*c.x*c.y;}
 float4 ha=0.;if(shape.z>0.)ha=glow(d/shape.z)*shape.w;float cov=0.,lines=0.;[unroll]for(int a=0;a<4;a++)[unroll]for(int j=0;j<4;j++){float2 q=p+dx*((float2(a,j)+.5)*.25-.5);cov+=dot(q,q)<sz*sz?1.:0.;}
 if(shape.x>3.){float ph=dot(color.rgb,float3(37.,91.,53.))+sz*13.,br_=.78+.14*sin(tm*1.1+ph)+.08*sin(tm*2.9+ph*1.7),L=shape.x*1.35*(.88+.12*sin(tm*.45+ph*.6));float2 b=abs(p);float w=max(.35,dx*.9);
  float s1=spk(b.x,b.y,L,w),s2=spk(abs(dot(b,float2(.8660254,-.5))),dot(b,float2(.5,.8660254)),L*.8,w),s3=spk(b.y,b.x,L*.35,w*.8)*.6,sh=.85+.15*sin(length(p)*.9-tm*2.+ph);lines=(s1+s2+s3)*br_*sh*16.;}
 float4 core=color*(cov/16.);if(shape.x==3.)return min(1.,core+ha);float4 s=float4(lerp(color.rgb,color.aaa,.45),color.a);return over(core,over(s*min(1.,.75*lines/16.),ha));}
