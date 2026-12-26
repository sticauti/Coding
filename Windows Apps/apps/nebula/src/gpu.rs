//! Everything that touches the graphics card. Dropping this gives all of the card's memory back.
use crate::scene::{Job, Lists, Quad, Scene, CELL, GX, GY};
use windows::{core::{Interface, Result, PCSTR}, Win32::{Foundation::{HANDLE, HMODULE, HWND, RECT}, Graphics::{Direct3D::*, Direct3D11::*, Dxgi::{Common::*, *}}}};

pub const TILES: usize = 17000;
const LENS: usize = 9 * 144;
const FAR: usize = 16000;
/// The soft backdrop is kept at half size: a quarter of the memory, and no visible difference.
pub const SC: usize = 2;

macro_rules! code { ($n:literal) => { include_bytes!(concat!(env!("OUT_DIR"), "/", $n, ".cso")) } }

struct Kind { vs: ID3D11VertexShader, ps: ID3D11PixelShader, layout: Option<ID3D11InputLayout>, blend: usize }
struct Readback { buf: ID3D11Buffer, waiting: bool }

pub struct Gpu {
    dev: ID3D11Device, ctx: ID3D11DeviceContext1, swap: Option<IDXGISwapChain2>, target: ID3D11RenderTargetView, size: (u32, u32), pub wait: HANDLE,
    cs: [ID3D11ComputeShader; 5], kinds: [Kind; 9], bg: (ID3D11VertexShader, ID3D11PixelShader), blends: [Option<ID3D11BlendState>; 2], raster: ID3D11RasterizerState,
    cbs: [ID3D11Buffer; 4], stars: [(ID3D11Buffer, ID3D11ShaderResourceView, ID3D11UnorderedAccessView); 2], np: usize,
    grid: (ID3D11Buffer, ID3D11ShaderResourceView, ID3D11UnorderedAccessView), fld: (ID3D11Buffer, ID3D11ShaderResourceView, ID3D11UnorderedAccessView), fld_back: Readback,
    sky: [(ID3D11ShaderResourceView, ID3D11RenderTargetView); 2], grain: ID3D11ShaderResourceView, clouds: ID3D11ShaderResourceView, hash: ID3D11ShaderResourceView, sm: [Option<ID3D11SamplerState>; 2],
    lit_buf: (ID3D11Buffer, ID3D11ShaderResourceView, ID3D11UnorderedAccessView), lit_back: [Readback; 2], pub lit: [Option<Vec<u32>>; 2],
    vb: [ID3D11Buffer; 5], npuff: u32, pub field: Vec<[f32; 4]>, pub skip: u32,
}

fn bytes<T>(v: &[T]) -> &[u8] { unsafe { std::slice::from_raw_parts(v.as_ptr() as *const u8, size_of_val(v)) } }

fn buffer(d: &ID3D11Device, size: usize, stride: usize, bind: D3D11_BIND_FLAG, usage: D3D11_USAGE, cpu: u32, data: Option<&[u8]>) -> Result<ID3D11Buffer> {
    let desc = D3D11_BUFFER_DESC { ByteWidth: size.next_multiple_of(16) as u32, Usage: usage, BindFlags: bind.0 as u32, CPUAccessFlags: cpu, MiscFlags: if stride > 0 { D3D11_RESOURCE_MISC_BUFFER_STRUCTURED.0 as u32 } else { 0 }, StructureByteStride: stride as u32 };
    let init = data.map(|d| D3D11_SUBRESOURCE_DATA { pSysMem: d.as_ptr() as _, ..Default::default() });
    let mut b = None;
    unsafe { d.CreateBuffer(&desc, init.as_ref().map(|i| i as *const _), Some(&mut b))?; }
    Ok(b.unwrap())
}
/// A list both shaders and steps can use.
fn list(d: &ID3D11Device, count: usize, stride: usize) -> Result<(ID3D11Buffer, ID3D11ShaderResourceView, ID3D11UnorderedAccessView)> {
    let b = buffer(d, count * stride, stride, D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS, D3D11_USAGE_DEFAULT, 0, None)?;
    let (mut s, mut u) = (None, None);
    unsafe { d.CreateShaderResourceView(&b, None, Some(&mut s))?; d.CreateUnorderedAccessView(&b, None, Some(&mut u))?; }
    Ok((b, s.unwrap(), u.unwrap()))
}
fn staging(d: &ID3D11Device, size: usize) -> Result<Readback> { Ok(Readback { buf: buffer(d, size, 0, D3D11_BIND_FLAG(0), D3D11_USAGE_STAGING, D3D11_CPU_ACCESS_READ.0 as u32, None)?, waiting: false }) }
fn texture(d: &ID3D11Device, w: usize, h: usize, f: DXGI_FORMAT, layers: &[&[u8]], pitch: usize, bind: D3D11_BIND_FLAG) -> Result<ID3D11Texture2D> {
    let desc = D3D11_TEXTURE2D_DESC { Width: w as u32, Height: h as u32, MipLevels: 1, ArraySize: layers.len().max(1) as u32, Format: f, SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 }, Usage: D3D11_USAGE_DEFAULT, BindFlags: bind.0 as u32, ..Default::default() };
    let init: Vec<_> = layers.iter().map(|l| D3D11_SUBRESOURCE_DATA { pSysMem: l.as_ptr() as _, SysMemPitch: pitch as u32, SysMemSlicePitch: 0 }).collect();
    let mut t = None;
    unsafe { d.CreateTexture2D(&desc, (!init.is_empty()).then_some(init.as_ptr()), Some(&mut t))?; }
    Ok(t.unwrap())
}
fn view(d: &ID3D11Device, t: &ID3D11Texture2D) -> Result<ID3D11ShaderResourceView> { let mut v = None; unsafe { d.CreateShaderResourceView(t, None, Some(&mut v))?; } Ok(v.unwrap()) }

impl Gpu {
    /// With a window it draws to the screen; without one, to a picture that can be read back.
    pub fn new(hwnd: Option<HWND>, s: &Scene, adapter: Option<IDXGIAdapter>) -> Result<Gpu> {
        unsafe {
            let (mut dev, mut ctx) = (None, None);
            let kind = if adapter.is_some() { D3D_DRIVER_TYPE_UNKNOWN } else { D3D_DRIVER_TYPE_HARDWARE };
            D3D11CreateDevice(adapter.as_ref(), kind, HMODULE::default(), D3D11_CREATE_DEVICE_SINGLETHREADED | D3D11_CREATE_DEVICE_PREVENT_INTERNAL_THREADING_OPTIMIZATIONS, Some(&[D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0]), D3D11_SDK_VERSION, Some(&mut dev), None, Some(&mut ctx))?;
            let (dev, ctx) = (dev.unwrap(), ctx.unwrap().cast::<ID3D11DeviceContext1>()?);
            let _ = dev.cast::<IDXGIDevice>()?.SetGPUThreadPriority(-7); // anything else on the PC goes first
            let size = (s.w as u32, s.h as u32);
            let (mut swap, mut wait) = (None, HANDLE::default());
            let pic: ID3D11Texture2D = if let Some(h) = hwnd {
                let factory: IDXGIFactory2 = dev.cast::<IDXGIDevice>()?.GetAdapter()?.GetParent()?;
                let d = DXGI_SWAP_CHAIN_DESC1 { Width: size.0, Height: size.1, Format: DXGI_FORMAT_B8G8R8A8_UNORM, SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 }, BufferUsage: DXGI_USAGE_RENDER_TARGET_OUTPUT, BufferCount: 3, SwapEffect: DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL, Scaling: DXGI_SCALING_STRETCH, AlphaMode: DXGI_ALPHA_MODE_IGNORE, Flags: DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT.0 as u32, ..Default::default() };
                let sc: IDXGISwapChain2 = factory.CreateSwapChainForHwnd(&dev, h, &d, None, None::<&IDXGIOutput>)?.cast()?;
                let _ = factory.MakeWindowAssociation(h, DXGI_MWA_NO_WINDOW_CHANGES | DXGI_MWA_NO_ALT_ENTER);
                sc.SetMaximumFrameLatency(2)?; wait = sc.GetFrameLatencyWaitableObject();
                let t = sc.GetBuffer(0)?; swap = Some(sc); t
            } else { texture(&dev, size.0 as usize, size.1 as usize, DXGI_FORMAT_B8G8R8A8_UNORM, &[], 0, D3D11_BIND_RENDER_TARGET)? };
            let mut target = None; dev.CreateRenderTargetView(&pic, None, Some(&mut target))?;

            let cs = |c: &[u8]| -> Result<ID3D11ComputeShader> { let mut o = None; dev.CreateComputeShader(c, None, Some(&mut o))?; Ok(o.unwrap()) };
            let vs = |c: &[u8]| -> Result<ID3D11VertexShader> { let mut o = None; dev.CreateVertexShader(c, None, Some(&mut o))?; Ok(o.unwrap()) };
            let ps = |c: &[u8]| -> Result<ID3D11PixelShader> { let mut o = None; dev.CreatePixelShader(c, None, Some(&mut o))?; Ok(o.unwrap()) };
            // n parts per item, each four numbers
            let kind = |v: &[u8], p: &[u8], n: u32, f: DXGI_FORMAT, blend: usize| -> Result<Kind> {
                let e: Vec<_> = (0..n).map(|i| D3D11_INPUT_ELEMENT_DESC { SemanticName: PCSTR(c"I".as_ptr() as _), SemanticIndex: i, Format: f, InputSlot: 0, AlignedByteOffset: D3D11_APPEND_ALIGNED_ELEMENT, InputSlotClass: D3D11_INPUT_PER_INSTANCE_DATA, InstanceDataStepRate: 1 }).collect();
                let mut layout = None; if n > 0 { dev.CreateInputLayout(&e, v, Some(&mut layout))?; }
                Ok(Kind { vs: vs(v)?, ps: ps(p)?, layout, blend })
            };
            let (f4, u4) = (DXGI_FORMAT_R32G32B32A32_FLOAT, DXGI_FORMAT_R16G16B16A16_UINT);
            let kinds = [
                kind(code!("tileV"), code!("skyF"), 1, f4, 0)?, kind(code!("tileV"), code!("skyF2"), 1, f4, 0)?, kind(code!("bendV"), code!("lensF"), 1, f4, 0)?, kind(code!("bendV"), code!("lensF2"), 1, f4, 0)?,
                kind(code!("puffV"), code!("puffF"), 1, u4, 2)?, kind(code!("farNewV"), code!("farF"), 2, f4, 1)?, kind(code!("lightV"), code!("lightF"), 3, f4, 1)?, kind(code!("starV"), code!("starF"), 0, f4, 1)?, kind(code!("spriteV"), code!("blobF"), 3, f4, 1)?,
            ];
            let blend = |to: D3D11_BLEND| -> Result<Option<ID3D11BlendState>> {
                let mut d = D3D11_BLEND_DESC::default();
                d.RenderTarget[0] = D3D11_RENDER_TARGET_BLEND_DESC { BlendEnable: true.into(), SrcBlend: D3D11_BLEND_ONE, DestBlend: to, BlendOp: D3D11_BLEND_OP_ADD, SrcBlendAlpha: D3D11_BLEND_ONE, DestBlendAlpha: D3D11_BLEND_ONE, BlendOpAlpha: D3D11_BLEND_OP_ADD, RenderTargetWriteMask: 15 };
                let mut o = None; dev.CreateBlendState(&d, Some(&mut o))?; Ok(o)
            };
            let sampler = |a: D3D11_TEXTURE_ADDRESS_MODE| -> Result<Option<ID3D11SamplerState>> { let mut o = None; dev.CreateSamplerState(&D3D11_SAMPLER_DESC { Filter: D3D11_FILTER_MIN_MAG_MIP_LINEAR, AddressU: a, AddressV: a, AddressW: a, ComparisonFunc: D3D11_COMPARISON_NEVER, MaxLOD: D3D11_FLOAT32_MAX, ..Default::default() }, Some(&mut o))?; Ok(o) };
            let mut raster = None; dev.CreateRasterizerState(&D3D11_RASTERIZER_DESC { FillMode: D3D11_FILL_SOLID, CullMode: D3D11_CULL_NONE, ScissorEnable: true.into(), DepthClipEnable: true.into(), ..Default::default() }, Some(&mut raster))?;

            let half = s.dg / SC;
            let sky = || -> Result<_> { let t = texture(&dev, half, half, DXGI_FORMAT_R10G10B10A2_UNORM, &[], 0, D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET)?; let mut r = None; dev.CreateRenderTargetView(&t, None, Some(&mut r))?; Ok((view(&dev, &t)?, r.unwrap())) };
            let grain: Vec<u8> = (0..65536u32).map(|i| { let v = ((((i & 255) as f64 + 0.5) * 12.9898 + ((i >> 8) as f64 + 0.5) * 78.233).sin() * 43758.5453).rem_euclid(1.0); (v * 255.0) as u8 }).collect();
            let (pics, puffs) = s.make_clouds();
            let layers: Vec<&[u8]> = pics.iter().map(|p| p.as_slice()).collect();
            let cell = GX * GY;
            let dynamic = |n: usize| buffer(&dev, n, 0, D3D11_BIND_VERTEX_BUFFER, D3D11_USAGE_DYNAMIC, D3D11_CPU_ACCESS_WRITE.0 as u32, None);
            let constant = |n: usize| buffer(&dev, n, 0, D3D11_BIND_CONSTANT_BUFFER, D3D11_USAGE_DEFAULT, 0, None);
            Ok(Gpu {
                size, wait, target: target.unwrap(), swap,
                cs: [cs(code!("bake"))?, cs(code!("splat"))?, cs(code!("field"))?, cs(code!("stepStars"))?, cs(code!("lit"))?], kinds, bg: (vs(code!("full"))?, ps(code!("backdrop"))?),
                blends: [blend(D3D11_BLEND_INV_SRC_ALPHA)?, blend(D3D11_BLEND_INV_SRC_COLOR)?], raster: raster.unwrap(),
                cbs: [constant(752)?, constant(1280)?, constant(480)?, constant(size_of::<Job>())?], stars: [list(&dev, s.np, 32)?, list(&dev, s.np, 32)?], np: s.np,
                grid: list(&dev, cell * 3, 4)?, fld: list(&dev, cell, 16)?, fld_back: staging(&dev, cell * 16)?,
                sky: [sky()?, sky()?], grain: view(&dev, &texture(&dev, 256, 256, DXGI_FORMAT_R8_UNORM, &[&grain], 256, D3D11_BIND_SHADER_RESOURCE)?)?, clouds: view(&dev, &texture(&dev, 256, 256, DXGI_FORMAT_R8G8B8A8_UNORM, &layers, 1024, D3D11_BIND_SHADER_RESOURCE)?)?,
                hash: view(&dev, &texture(&dev, 256, 256, DXGI_FORMAT_R32_FLOAT, &[bytes(&s.hash)], 1024, D3D11_BIND_SHADER_RESOURCE)?)?, sm: [sampler(D3D11_TEXTURE_ADDRESS_MIRROR)?, sampler(D3D11_TEXTURE_ADDRESS_WRAP)?],
                lit_buf: list(&dev, s.cn * s.cn, 4)?, lit_back: [staging(&dev, s.cn * s.cn * 4)?, staging(&dev, s.cn * s.cn * 4)?], lit: [None, None],
                vb: [dynamic(TILES * 16)?, dynamic(LENS * 16)?, dynamic(FAR * 32)?, dynamic(160 * 48)?, buffer(&dev, puffs.len() * 8, 0, D3D11_BIND_VERTEX_BUFFER, D3D11_USAGE_DEFAULT, 0, Some(bytes(&puffs)))?],
                npuff: puffs.len() as u32, field: vec![[0.0; 4]; cell], skip: 0, dev, ctx,
            })
        }
    }
    fn set(&self, b: &ID3D11Buffer, d: &[u8]) { unsafe { self.ctx.UpdateSubresource(b, 0, None, d.as_ptr() as _, 0, 0) } }
    fn fill(&self, b: &ID3D11Buffer, d: &[u8]) {
        unsafe {
            let mut m = D3D11_MAPPED_SUBRESOURCE::default();
            if self.ctx.Map(b, 0, D3D11_MAP_WRITE_DISCARD, 0, Some(&mut m)).is_ok() { std::ptr::copy_nonoverlapping(d.as_ptr(), m.pData as *mut u8, d.len()); self.ctx.Unmap(b, 0) }
        }
    }
    fn read<T: Copy>(&self, b: &ID3D11Buffer, n: usize, wait: bool) -> Option<Vec<T>> {
        unsafe {
            let mut m = D3D11_MAPPED_SUBRESOURCE::default();
            self.ctx.Map(b, 0, D3D11_MAP_READ, if wait { 0 } else { D3D11_MAP_FLAG_DO_NOT_WAIT.0 as u32 }, Some(&mut m)).ok()?;
            let v = std::slice::from_raw_parts(m.pData as *const T, n).to_vec(); self.ctx.Unmap(b, 0); Some(v)
        }
    }
    /// One step on the card: what it reads (from slot t5 up), what it writes (from slot u0 up).
    fn run(&self, which: usize, reads: [Option<&ID3D11ShaderResourceView>; 4], writes: [Option<&ID3D11UnorderedAccessView>; 4], groups: (usize, usize)) {
        unsafe {
            let c = &self.ctx;
            c.CSSetShader(&self.cs[which], None);
            c.CSSetConstantBuffers(0, Some(&[Some(self.cbs[0].clone()), Some(self.cbs[1].clone()), None, Some(self.cbs[3].clone())]));
            c.CSSetShaderResources(5, Some(&reads.map(|r| r.cloned())));
            let w = writes.map(|w| w.cloned());
            c.CSSetUnorderedAccessViews(0, 4, Some(w.as_ptr()), None);
            c.Dispatch(groups.0 as u32, groups.1 as u32, 1);
            c.CSSetUnorderedAccessViews(0, 4, Some([const { None }; 4].as_ptr()), None);
            c.CSSetShaderResources(5, Some(&[const { None }; 4]));
        }
    }
    pub fn step(&mut self, s: &Scene, field: bool) {
        self.set(&self.cbs[0], bytes(&s.u)); self.set(&self.cbs[1], bytes(&s.heavy));
        let n = self.np.div_ceil(64);
        unsafe { self.ctx.VSSetShaderResources(5, Some(&[None, None])) } // drawn from last time
        if field {
            unsafe { self.ctx.ClearUnorderedAccessViewUint(&self.grid.2, &[0; 4]) }
            self.run(1, [None, Some(&self.stars[1].1), None, None], [None, Some(&self.grid.2), None, None], (n, 1));
            self.run(2, [None, None, None, Some(&self.grid.1)], [None, None, Some(&self.fld.2), None], (GX / 8, GY / 6));
            unsafe { self.ctx.CopyResource(&self.fld_back.buf, &self.fld.0) } self.fld_back.waiting = true;
        }
        self.run(3, [None, Some(&self.stars[1].1), Some(&self.fld.1), None], [Some(&self.stars[0].2), None, None, None], (n, 1));
        self.stars.swap(0, 1);
    }
    pub fn bake(&mut self, s: &Scene) {
        self.set(&self.cbs[0], bytes(&s.u));
        unsafe { self.ctx.VSSetShaderResources(5, Some(&[None, None])) }
        self.run(0, [Some(&self.stars[0].1), None, None, None], [Some(&self.stars[1].2), None, None, None], (self.np.div_ceil(64), 1));
    }
    pub fn no_field(&mut self) { self.field.fill([0.0; 4]); unsafe { self.ctx.ClearUnorderedAccessViewFloat(&self.fld.2, &[0.0; 4]) } self.fld_back.waiting = false }
    pub fn field_soon(&mut self) { if self.fld_back.waiting { if let Some(v) = self.read(&self.fld_back.buf, GX * GY, false) { self.field = v; self.fld_back.waiting = false } } }
    pub fn field_now(&mut self) { if let Some(v) = self.read(&self.fld_back.buf, GX * GY, true) { self.field = v; self.fld_back.waiting = false } }
    pub fn put_stars(&self, v: &[f32]) { for s in &self.stars { self.set(&s.0, bytes(v)) } }
    pub fn get_stars(&self, np: usize) -> Vec<f32> {
        let Ok(r) = staging(&self.dev, np * 32) else { return vec![] };
        unsafe { self.ctx.CopyResource(&r.buf, &self.stars[1].0) } self.read(&r.buf, np * 8, true).unwrap_or_default()
    }

    // ---- the backdrop ----
    fn view_of(&self, w: u32, h: u32) { unsafe { self.ctx.RSSetViewports(Some(&[D3D11_VIEWPORT { Width: w as f32, Height: h as f32, MaxDepth: 1.0, ..Default::default() }])); self.ctx.RSSetState(&self.raster) } }
    /// Draws `n` rows of a backdrop, counted in full-size pixels.
    pub fn backdrop(&self, slot: usize, job: &Job, row: usize, n: usize) {
        let (mut j, half) = (*job, (j_size(job) / SC) as u32); j.h[5] = SC as f32;
        self.set(&self.cbs[3], bytes(std::slice::from_ref(&j)));
        unsafe {
            let c = &self.ctx;
            c.PSSetShaderResources(0, Some(&[None, None])); c.VSSetShader(&self.bg.0, None); c.PSSetShader(&self.bg.1, None); c.IASetInputLayout(None); c.IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST); c.OMSetBlendState(None, None, u32::MAX);
            c.PSSetConstantBuffers(3, Some(&[Some(self.cbs[3].clone())])); c.PSSetShaderResources(4, Some(&[Some(self.hash.clone())])); c.PSSetSamplers(0, Some(&self.sm));
            self.view_of(half, half); c.OMSetRenderTargets(Some(&[Some(self.sky[slot].1.clone())]), None);
            // in bands, so a whole one never holds up the rest of the PC
            let (mut y, end) = ((row / SC) as i32, (((row + n) / SC) as u32).min(half) as i32);
            while y < end { let to = (y + 128).min(end); c.RSSetScissorRects(Some(&[RECT { left: 0, top: y, right: half as i32, bottom: to }])); c.Draw(3, 0); if end - y > 128 { c.Flush() } y = to }
            c.OMSetRenderTargets(None, None);
        }
    }
    /// Has the card note each cell's brightest value; the answer arrives a moment later.
    pub fn note(&mut self, slot: usize) {
        let cn = ((self.lit_len() as f64).sqrt()) as usize;
        let u: [f32; 16] = std::array::from_fn(|i| if i == 13 { (cn * CELL) as f32 } else { 0.0 });
        let mut all = [0.0f32; 188]; all[..16].copy_from_slice(&u); self.set(&self.cbs[0], bytes(&all));
        unsafe { self.ctx.CSSetShaderResources(0, Some(&[Some(self.sky[slot].0.clone())])) }
        self.run(4, [None; 4], [None, None, None, Some(&self.lit_buf.2)], (cn.div_ceil(8), cn.div_ceil(4)));
        unsafe { self.ctx.CSSetShaderResources(0, Some(&[None])); self.ctx.CopyResource(&self.lit_back[slot].buf, &self.lit_buf.0) } self.lit_back[slot].waiting = true; self.lit[slot] = None;
    }
    fn lit_len(&self) -> usize { let mut d = D3D11_BUFFER_DESC::default(); unsafe { self.lit_buf.0.GetDesc(&mut d) } d.ByteWidth as usize / 4 }
    pub fn lit_soon(&mut self) { for i in 0..2 { if self.lit_back[i].waiting { if let Some(v) = self.read(&self.lit_back[i].buf, self.lit_len(), false) { self.lit[i] = Some(v); self.lit_back[i].waiting = false } } } }

    // ---- one picture ----
    /// Draws it all, or only the given parts of the screen (which never overlap).
    pub fn draw(&mut self, s: &mut Scene, parts: &[RECT]) {
        let all = [RECT { left: 0, top: 0, right: self.size.0 as i32, bottom: self.size.1 as i32 }];
        let areas = if parts.is_empty() { &all[..] } else { parts };
        let l: &mut Lists = &mut s.lists;
        if std::mem::take(&mut l.new_sky) { self.fill(&self.vb[0], bytes(&l.sky)); l.far.truncate(FAR); self.fill(&self.vb[2], bytes(&l.far)) }
        if std::mem::take(&mut l.new_lens) { l.lens.truncate(LENS); self.fill(&self.vb[1], bytes(&l.lens)) }
        self.fill(&self.vb[3], bytes(&l.quads)); self.set(&self.cbs[2], bytes(&l.clouds)); self.set(&self.cbs[0], bytes(&s.u)); self.set(&self.cbs[1], bytes(&s.heavy));
        let (l, mix) = (&s.lists, (s.bg_fade > 0.0) as usize);
        unsafe {
            let c = &self.ctx;
            c.OMSetRenderTargets(Some(&[Some(self.target.clone())]), None);
            c.ClearView(&self.target, &[0.0, 0.0, 0.0, 1.0], Some(areas));
            self.view_of(self.size.0, self.size.1); c.IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP);
            let cb = [Some(self.cbs[0].clone()), Some(self.cbs[1].clone()), Some(self.cbs[2].clone())]; c.VSSetConstantBuffers(0, Some(&cb)); c.PSSetConstantBuffers(0, Some(&cb));
            c.PSSetShaderResources(0, Some(&[Some(self.sky[s.bg_a].0.clone()), Some(self.sky[1 - s.bg_a].0.clone()), Some(self.grain.clone()), Some(self.clouds.clone())]));
            c.VSSetShaderResources(5, Some(&[Some(self.stars[0].1.clone()), Some(self.stars[1].1.clone())])); c.PSSetSamplers(0, Some(&self.sm));
            let quad = size_of::<Quad>() as u32;
            let (h, n, q) = (l.holes as u32, l.lights as u32, l.quads.len() as u32);
            // what, its list, bytes per item, how many, from which
            for (k, vb, stride, count, from) in [(mix, 0, 16, l.sky.len() as u32, 0), (2 + mix, 1, 16, l.lens.len() as u32, 0), (4, 4, 8, self.npuff, 0), (5, 2, 32, l.far.len() as u32, 0), (6, 3, quad, h, 0), (7, 3, quad, self.np as u32, 0), (6, 3, quad, n - h, h), (8, 3, quad, q - n, n)] {
                if count == 0 || self.skip >> k & 1 == 1 { continue }
                let kind = &self.kinds[k];
                c.VSSetShader(&kind.vs, None); c.PSSetShader(&kind.ps, None); c.IASetInputLayout(kind.layout.as_ref());
                c.IASetVertexBuffers(0, 1, Some(&Some(self.vb[vb].clone())), Some(&stride), Some(&0));
                c.OMSetBlendState(if kind.blend > 0 { self.blends[kind.blend - 1].as_ref() } else { None }, None, u32::MAX);
                for a in areas { c.RSSetScissorRects(Some(&[*a])); c.DrawInstanced(4, count, 0, from) }
            }
        }
    }
    /// Hands the picture to Windows, to be shown for `every` refreshes of the monitor.
    pub fn show(&self, every: u32, parts: &[RECT]) -> Result<()> {
        let mut r = parts.to_vec();
        let p = DXGI_PRESENT_PARAMETERS { DirtyRectsCount: r.len() as u32, pDirtyRects: if r.is_empty() { std::ptr::null_mut() } else { r.as_mut_ptr() }, ..Default::default() };
        if let Some(s) = &self.swap { unsafe { s.Present1(every, DXGI_PRESENT(0), &p).ok()? } } Ok(())
    }
    /// The finished picture, for the settings window and the tests.
    pub fn picture(&self) -> Result<Vec<u8>> {
        unsafe {
            let t: ID3D11Texture2D = self.target.GetResource()?.cast()?;
            let mut d = D3D11_TEXTURE2D_DESC::default(); t.GetDesc(&mut d); (d.Usage, d.BindFlags, d.CPUAccessFlags, d.MiscFlags) = (D3D11_USAGE_STAGING, 0, D3D11_CPU_ACCESS_READ.0 as u32, 0);
            let mut c = None; self.dev.CreateTexture2D(&d, None, Some(&mut c))?; let c = c.unwrap(); self.ctx.CopyResource(&c, &t);
            let mut m = D3D11_MAPPED_SUBRESOURCE::default(); self.ctx.Map(&c, 0, D3D11_MAP_READ, 0, Some(&mut m))?;
            let v = (0..d.Height as usize).flat_map(|y| std::slice::from_raw_parts((m.pData as *const u8).add(y * m.RowPitch as usize), d.Width as usize * 4)).copied().collect(); self.ctx.Unmap(&c, 0); Ok(v)
        }
    }
}
fn j_size(j: &Job) -> usize { j.h[0] as usize }
impl Drop for Gpu { fn drop(&mut self) { unsafe { self.ctx.ClearState(); self.ctx.Flush(); if !self.wait.is_invalid() { let _ = windows::Win32::Foundation::CloseHandle(self.wait); } } } }

#[cfg(test)]
pub mod tests {
    use super::*;
    use crate::scene::Tune;
    fn picture(g: &Gpu) -> Vec<u8> { g.picture().unwrap() }
    pub fn bmp(name: &str, w: usize, h: usize, v: &[u8]) {
        let mut o = b"BM".to_vec(); for x in [(54 + v.len()) as u32, 0, 54, 40, w as u32, (-(h as i32)) as u32, 1 | 32 << 16, 0, v.len() as u32, 0, 0, 0, 0] { o.extend(x.to_le_bytes()) } o.extend(v);
        std::fs::write(std::env::temp_dir().join(name), o).unwrap();
    }
    fn timed(g: &Gpu, f: impl FnOnce()) -> f64 {
        unsafe {
            let q = |k| { let mut o = None; g.dev.CreateQuery(&D3D11_QUERY_DESC { Query: k, MiscFlags: 0 }, Some(&mut o)).unwrap(); o.unwrap() };
            let (d, a, b) = (q(D3D11_QUERY_TIMESTAMP_DISJOINT), q(D3D11_QUERY_TIMESTAMP), q(D3D11_QUERY_TIMESTAMP));
            g.ctx.Begin(&d); g.ctx.End(&a); f(); g.ctx.End(&b); g.ctx.End(&d);
            let (mut x, mut y, mut j) = (0u64, 0u64, D3D11_QUERY_DATA_TIMESTAMP_DISJOINT::default());
            for (q, p, n) in [(&a, &mut x as *mut u64 as *mut _, 8), (&b, &mut y as *mut u64 as *mut _, 8), (&d, &mut j as *mut _ as *mut std::ffi::c_void, 16)] { while { g.ctx.GetData(q, Some(p), n, 0).unwrap(); j.Frequency == 0 && n == 16 || n == 8 && *(p as *const u64) == 0 } {} }
            (y - x) as f64 / j.Frequency as f64 * 1000.0
        }
    }
    /// Draws one minute of sky without a window: a picture to look at, what each layer costs, and that the scene survives being put away.
    #[test] fn looks_and_costs() {
        let pick: Option<IDXGIAdapter> = std::env::var("CARD").ok().and_then(|n| unsafe { CreateDXGIFactory1::<IDXGIFactory1>().unwrap().EnumAdapters(n.parse().unwrap()).ok() });
        let seed = std::env::var("SEED").ok().and_then(|s| s.parse().ok()).unwrap_or(11);
        let mut s = Scene::new(5120, 1440, Tune::default(), seed);
        let t = std::time::Instant::now(); let mut g = Gpu::new(None, &s, pick).unwrap(); println!("card ready in {:?}", t.elapsed());
        s.wake(&mut g); println!("first moments done at {:?}, bodies {:?}", t.elapsed(), s.check());
        let frame = |s: &mut Scene, g: &mut Gpu| { s.go(g, 1.0 / 60.0, 1.0); s.prepare(g); g.draw(s, &[]) };
        for _ in 0..3600 { frame(&mut s, &mut g); unsafe { g.ctx.Flush() } }
        let v = picture(&g); bmp("nebula-shot.bmp", 5120, 1440, &v);
        let lit = v.as_chunks::<4>().0.iter().filter(|p| p[0] as u32 + p[1] as u32 + p[2] as u32 > 24).count() as f64 / (5120.0 * 1440.0);
        println!("bodies {:?}, lit {:.1}%, tiles {}, bent {}, puffs {}, far {}", s.check(), lit * 100.0, s.lists.sky.len(), s.lists.lens.len(), g.npuff, s.lists.far.len());
        assert!(lit > 0.02 && lit < 0.95);
        for (name, skip) in [("all", 0), ("no backdrop", 3), ("no bent light", 12), ("no clouds", 16), ("no far stars", 32), ("no big stars", 64), ("no stars", 128), ("nothing", 511)] {
            g.skip = skip; let mut t: Vec<f64> = (0..60).map(|_| { s.go(&mut g, 1.0 / 60.0, 1.0); s.prepare(&mut g); let p = &mut g as *mut Gpu; let q = &mut s as *mut Scene; timed(&g, || unsafe { (*p).draw(&mut *q, &[]) }) }).collect(); t.sort_by(f64::total_cmp); println!("{name}: {:.3} ms", t[30]);
        }
        g.skip = 0;
        let c = std::time::Instant::now(); for _ in 0..600 { frame(&mut s, &mut g) } println!("processor per frame {:.3} ms", c.elapsed().as_secs_f64() * 1000.0 / 600.0);
        // put away and brought back: the very same picture
        s.rest(&mut g); let _ = s.go(&mut g, 0.0, 0.0); s.wake(&mut g); s.prepare(&mut g); g.draw(&mut s, &[]); let a = picture(&g); drop(g);
        let mut g = Gpu::new(None, &s, None).unwrap(); s.wake(&mut g); s.prepare(&mut g); g.draw(&mut s, &[]); let b = picture(&g);
        let off = a.iter().zip(&b).filter(|(a, b)| a.abs_diff(**b) > 3).count(); println!("different after coming back: {off}"); assert!(off < 20000);
        // and through a file
        let f = s.save(); let mut n = Scene::new(5120, 1440, Tune::default(), 5); assert!(n.load(&f).is_some()); assert_eq!(n.check(), s.check());
        assert!(Scene::new(5120, 1440, Tune { bh: 1, ..Tune::default() }, 5).load(&f).is_none()); assert!(n.load(&f[..99]).is_none());
        // a comet, a pull, a hole and a galaxy
        s.comet(); s.down(2000.0, 700.0, 10.0, false); for i in 0..90 { s.pull(2000.0 + i as f32 * 4.0, 700.0); frame(&mut s, &mut g) } s.up(); let before = s.check().1;
        s.down(900.0, 400.0, 20.0, false); s.up(); s.down(902.0, 400.0, 20.2, false); s.down(4200.0, 900.0, 30.0, true); assert_eq!(s.check().1, before + 2);
        for _ in 0..240 { frame(&mut s, &mut g) } bmp("nebula-busy.bmp", 5120, 1440, &picture(&g));
    }
}
