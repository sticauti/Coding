//! The Mac's picture: decoded by the graphics card and shown without ever passing through ordinary memory.
use std::mem::ManuallyDrop;
use windows::{core::{Interface, Result, GUID}, Win32::{Foundation::{E_FAIL, HMODULE, HWND, RECT}, Graphics::{Direct3D::D3D_DRIVER_TYPE_HARDWARE, Direct3D11::*, Dxgi::{Common::*, *}}, Media::MediaFoundation::*, System::Com::{CoCreateInstance, CLSCTX_INPROC_SERVER}}};

pub struct Screen { hwnd: HWND, dev: ID3D11Device, vdev: ID3D11VideoDevice, vctx: ID3D11VideoContext1, swap: IDXGISwapChain1, size: (u32, u32), hand: IMFDXGIDeviceManager }
pub struct Decoder { mft: IMFTransform, form: Option<Form>, draw: Option<(ID3D11VideoProcessorEnumerator, ID3D11VideoProcessor, (u32, u32))> }
#[derive(Clone, Copy)]
struct Form { coded: (u32, u32), shown: RECT, colour: DXGI_COLOR_SPACE_TYPE }

fn pair(v: u64) -> (u32, u32) { ((v >> 32) as u32, v as u32) }

impl Screen {
    pub fn new(hwnd: HWND, size: (u32, u32)) -> Result<Self> {
        unsafe {
            MFStartup(MF_VERSION, MFSTARTUP_LITE)?;
            let mut dev = None;
            D3D11CreateDevice(None::<&IDXGIAdapter>, D3D_DRIVER_TYPE_HARDWARE, HMODULE::default(), D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT, None, D3D11_SDK_VERSION, Some(&mut dev), None, None)?;
            let dev = dev.ok_or(E_FAIL)?;
            let ctx = dev.GetImmediateContext()?;
            let _ = ctx.cast::<ID3D11Multithread>()?.SetMultithreadProtected(true); // the decoder has threads of its own
            let factory: IDXGIFactory2 = dev.cast::<IDXGIDevice>()?.GetAdapter()?.GetParent()?;
            let desc = DXGI_SWAP_CHAIN_DESC1 { Width: size.0, Height: size.1, Format: DXGI_FORMAT_B8G8R8A8_UNORM, SampleDesc: DXGI_SAMPLE_DESC { Count: 1, Quality: 0 }, BufferUsage: DXGI_USAGE_RENDER_TARGET_OUTPUT, BufferCount: 2, SwapEffect: DXGI_SWAP_EFFECT_FLIP_DISCARD, Scaling: DXGI_SCALING_STRETCH, ..Default::default() };
            let swap = factory.CreateSwapChainForHwnd(&dev, hwnd, &desc, None, None::<&IDXGIOutput>)?;
            let _ = factory.MakeWindowAssociation(hwnd, DXGI_MWA_NO_WINDOW_CHANGES | DXGI_MWA_NO_ALT_ENTER);
            let (mut token, mut hand) = (0, None);
            MFCreateDXGIDeviceManager(&mut token, &mut hand)?;
            let hand = hand.ok_or(E_FAIL)?;
            hand.ResetDevice(&dev, token)?;
            Ok(Self { hwnd, vdev: dev.cast()?, vctx: ctx.cast()?, dev, swap, size, hand })
        }
    }

    pub fn decoder(&self) -> Result<Decoder> {
        unsafe {
            let mft: IMFTransform = CoCreateInstance(&CLSID_MSH264DecoderMFT, None, CLSCTX_INPROC_SERVER)?;
            mft.GetAttributes()?.SetUINT32(&CODECAPI_AVLowLatencyMode, 1)?; // each picture comes out as soon as it goes in
            mft.ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, self.hand.as_raw() as usize)?;
            let t = MFCreateMediaType()?;
            t.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)?;
            t.SetGUID(&MF_MT_SUBTYPE, &MFVideoFormat_H264)?;
            mft.SetInputType(0, &t, 0)?;
            let mut d = Decoder { mft, form: None, draw: None };
            d.choose()?;
            d.mft.ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0)?;
            d.mft.ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0)?;
            Ok(d)
        }
    }

    /// Decodes one message and shows the newest picture it gives. Returns how many came out.
    pub fn feed(&mut self, d: &mut Decoder, data: &[u8], ms: f64, window: (u32, u32)) -> Result<u32> {
        unsafe {
            let b = MFCreateMemoryBuffer(data.len() as u32)?;
            let mut p = std::ptr::null_mut();
            b.Lock(&mut p, None, None)?;
            std::ptr::copy_nonoverlapping(data.as_ptr(), p, data.len());
            b.Unlock()?;
            b.SetCurrentLength(data.len() as u32)?;
            let s = MFCreateSample()?;
            s.AddBuffer(&b)?;
            s.SetSampleTime((ms * 10_000.0) as i64)?;
            let (mut n, mut newest) = (0, None);
            if let Err(e) = d.mft.ProcessInput(0, &s, 0) {
                if e.code() != MF_E_NOTACCEPTING { return Err(e) }
                d.take(&mut newest, &mut n)?;
                d.mft.ProcessInput(0, &s, 0)?;
            }
            d.take(&mut newest, &mut n)?;
            if let Some(s) = newest { self.show(d, &s, window)? }
            Ok(n)
        }
    }

    unsafe fn show(&mut self, d: &mut Decoder, s: &IMFSample, window: (u32, u32)) -> Result<()> {
        let Some(f) = d.form else { return Ok(()) };
        if window.0 == 0 || window.1 == 0 { return Ok(()) }
        if window != self.size { self.swap.ResizeBuffers(0, window.0, window.1, DXGI_FORMAT_UNKNOWN, DXGI_SWAP_CHAIN_FLAG(0))?; self.size = window }
        if d.draw.as_ref().is_none_or(|x| x.2 != window) {
            let c = D3D11_VIDEO_PROCESSOR_CONTENT_DESC { InputFrameFormat: D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE, InputFrameRate: DXGI_RATIONAL { Numerator: 60, Denominator: 1 }, InputWidth: f.coded.0, InputHeight: f.coded.1, OutputFrameRate: DXGI_RATIONAL { Numerator: 60, Denominator: 1 }, OutputWidth: window.0, OutputHeight: window.1, Usage: D3D11_VIDEO_USAGE_PLAYBACK_NORMAL };
            let e = self.vdev.CreateVideoProcessorEnumerator(&c)?;
            let p = self.vdev.CreateVideoProcessor(&e, 0)?;
            self.vctx.VideoProcessorSetStreamAutoProcessingMode(&p, 0, false); // no driver "improvements" on text
            self.vctx.VideoProcessorSetStreamFrameFormat(&p, 0, D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE);
            self.vctx.VideoProcessorSetStreamSourceRect(&p, 0, true, Some(&f.shown));
            self.vctx.VideoProcessorSetStreamColorSpace1(&p, 0, f.colour);
            self.vctx.VideoProcessorSetOutputColorSpace1(&p, DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709);
            d.draw = Some((e, p, window));
        }
        let Some((e, p, _)) = &d.draw else { return Ok(()) };
        let b: IMFDXGIBuffer = s.GetBufferByIndex(0)?.cast()?;
        let mut raw = std::ptr::null_mut();
        b.GetResource(&ID3D11Texture2D::IID, &mut raw)?;
        let tex = ID3D11Texture2D::from_raw(raw);
        let mut vd = D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC { ViewDimension: D3D11_VPIV_DIMENSION_TEXTURE2D, ..Default::default() };
        vd.Anonymous.Texture2D.ArraySlice = b.GetSubresourceIndex()?;
        let (mut from, mut to) = (None, None);
        self.vdev.CreateVideoProcessorInputView(&tex, e, &vd, Some(&mut from))?;
        let back: ID3D11Texture2D = self.swap.GetBuffer(0)?;
        self.vdev.CreateVideoProcessorOutputView(&back, e, &D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC { ViewDimension: D3D11_VPOV_DIMENSION_TEXTURE2D, ..Default::default() }, Some(&mut to))?;
        let mut st = [D3D11_VIDEO_PROCESSOR_STREAM { Enable: true.into(), pInputSurface: ManuallyDrop::new(from), ..Default::default() }];
        let r = self.vctx.VideoProcessorBlt(p, to.as_ref(), 0, &st);
        ManuallyDrop::drop(&mut st[0].pInputSurface);
        r?;
        self.swap.Present(0, DXGI_PRESENT(0)).ok()?;
        self.dev.GetDeviceRemovedReason()?;
        let _ = self.hwnd;
        Ok(())
    }
}

impl Decoder {
    /// Picks the format the graphics card decodes to, and learns the picture's real size and colours.
    unsafe fn choose(&mut self) -> Result<()> {
        for i in 0.. {
            let t = self.mft.GetOutputAvailableType(0, i)?;
            if t.GetGUID(&MF_MT_SUBTYPE)? != MFVideoFormat_NV12 { continue }
            self.mft.SetOutputType(0, &t, 0)?;
            let coded = pair(t.GetUINT64(&MF_MT_FRAME_SIZE).unwrap_or(0));
            let mut a = MFVideoArea::default();
            let whole = RECT { left: 0, top: 0, right: coded.0 as i32, bottom: coded.1 as i32 };
            let area = std::slice::from_raw_parts_mut(&mut a as *mut _ as *mut u8, size_of::<MFVideoArea>());
            let shown = if t.GetBlob(&MF_MT_MINIMUM_DISPLAY_APERTURE, area, None).is_ok() && a.Area.cx > 0 { let (x, y) = (a.OffsetX.value as i32, a.OffsetY.value as i32); RECT { left: x, top: y, right: x + a.Area.cx, bottom: y + a.Area.cy } } else { whole };
            let is = |k: &GUID, v: i32| t.GetUINT32(k).is_ok_and(|x| x == v as u32);
            let colour = match (is(&MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_0_255.0), is(&MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT601.0)) {
                (false, false) => DXGI_COLOR_SPACE_YCBCR_STUDIO_G22_LEFT_P709, (true, false) => DXGI_COLOR_SPACE_YCBCR_FULL_G22_LEFT_P709,
                (false, true) => DXGI_COLOR_SPACE_YCBCR_STUDIO_G22_LEFT_P601, (true, true) => DXGI_COLOR_SPACE_YCBCR_FULL_G22_LEFT_P601,
            };
            (self.form, self.draw) = (Some(Form { coded, shown, colour }), None);
            return Ok(());
        }
        Ok(())
    }
    unsafe fn take(&mut self, newest: &mut Option<IMFSample>, n: &mut u32) -> Result<()> {
        loop {
            let mut o = [MFT_OUTPUT_DATA_BUFFER::default()];
            let mut status = 0;
            let r = self.mft.ProcessOutput(0, &mut o, &mut status);
            let s = ManuallyDrop::take(&mut o[0].pSample);
            ManuallyDrop::drop(&mut o[0].pEvents);
            match r {
                Ok(()) => if s.is_some() { *newest = s; *n += 1 },
                Err(e) if e.code() == MF_E_TRANSFORM_NEED_MORE_INPUT => return Ok(()),
                Err(e) if e.code() == MF_E_TRANSFORM_STREAM_CHANGE => self.choose()?,
                Err(e) => return Err(e),
            }
        }
    }
    pub fn size(&self) -> (i32, i32) { self.form.map_or((0, 0), |f| (f.shown.right - f.shown.left, f.shown.bottom - f.shown.top)) }
}
