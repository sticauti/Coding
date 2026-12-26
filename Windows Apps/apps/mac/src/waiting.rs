//! What the window shows until the Mac's picture arrives: the curved screen from the settings, with the Mac's side lit.
use windows::{core::{w, Result, BOOL, PCWSTR}, Win32::{Foundation::{HWND, RECT}, Graphics::{Direct2D::{Common::*, *}, DirectWrite::*, Dxgi::Common::DXGI_FORMAT_UNKNOWN}, UI::{HiDpi::GetDpiForWindow, WindowsAndMessaging::*}}};
use windows_numerics::{Matrix3x2, Vector2};

pub struct Waiting { to: ID2D1HwndRenderTarget, screen: ID2D1PathGeometry, title: IDWriteTextFormat, detail: IDWriteTextFormat, pub moves: bool }

fn rgb(c: u32, a: f32) -> D2D1_COLOR_F { D2D1_COLOR_F { r: (c >> 16 & 255) as f32 / 255.0, g: (c >> 8 & 255) as f32 / 255.0, b: (c & 255) as f32 / 255.0, a } }
fn v(x: f32, y: f32) -> Vector2 { Vector2 { X: x, Y: y } }

impl Waiting {
    pub fn new(h: HWND) -> Result<Self> {
        unsafe {
            let f: ID2D1Factory = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, None)?;
            let mut r = RECT::default(); GetClientRect(h, &mut r)?;
            let dpi = GetDpiForWindow(h) as f32;
            let to = f.CreateHwndRenderTarget(&D2D1_RENDER_TARGET_PROPERTIES { pixelFormat: D2D1_PIXEL_FORMAT { format: DXGI_FORMAT_UNKNOWN, alphaMode: D2D1_ALPHA_MODE_UNKNOWN }, dpiX: dpi, dpiY: dpi, ..Default::default() },
                &D2D1_HWND_RENDER_TARGET_PROPERTIES { hwnd: h, pixelSize: D2D_SIZE_U { width: r.right as u32, height: r.bottom as u32 }, presentOptions: D2D1_PRESENT_OPTIONS_NONE })?;
            // The same outline the settings window draws.
            let screen = f.CreatePathGeometry()?;
            let s = screen.Open()?;
            let bend = |a: (f32, f32), b: (f32, f32)| s.AddQuadraticBezier(&D2D1_QUADRATIC_BEZIER_SEGMENT { point1: v(a.0, a.1), point2: v(b.0, b.1) });
            s.BeginFigure(v(24.0, 18.0), D2D1_FIGURE_BEGIN_FILLED);
            bend((440.0, 50.0), (856.0, 18.0)); bend((860.0, 18.0), (860.0, 24.0)); s.AddLine(v(860.0, 242.0));
            bend((860.0, 248.0), (854.0, 248.0)); bend((440.0, 216.0), (26.0, 248.0)); bend((20.0, 248.0), (20.0, 242.0)); s.AddLine(v(20.0, 24.0)); bend((20.0, 18.0), (24.0, 18.0));
            s.EndFigure(D2D1_FIGURE_END_CLOSED); s.Close()?;
            let d: IDWriteFactory = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED)?;
            let font = |name: PCWSTR, weight, size| -> Result<IDWriteTextFormat> {
                let t = d.CreateTextFormat(name, None, weight, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, size, w!("en-us"))?;
                t.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER)?; Ok(t)
            };
            let mut moves = BOOL(1);
            let _ = SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, Some(&mut moves as *mut _ as *mut _), SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0));
            Ok(Self { to, screen, title: font(w!("Segoe UI Variable Display"), DWRITE_FONT_WEIGHT_SEMI_BOLD, 28.0)?, detail: font(w!("Segoe UI Variable Text"), DWRITE_FONT_WEIGHT_NORMAL, 15.0)?, moves: moves.as_bool() })
        }
    }

    /// `beat` runs from 0 to 1 and back while it looks for the Mac.
    pub fn draw(&self, size: (u32, u32), right: bool, beat: f32, title: &str, detail: &str) -> Result<()> {
        unsafe {
            let t = &self.to;
            t.Resize(&D2D_SIZE_U { width: size.0, height: size.1 })?;
            let z = t.GetSize();
            let (mid, top) = (z.width / 2.0, z.height / 2.0 - 120.0);
            let scale = (z.width / 880.0 * 0.62).min(0.46);
            t.BeginDraw();
            t.Clear(Some(&rgb(0x0d0d11, 1.0)));
            let stops = |c: &[(f32, u32, f32)]| t.CreateGradientStopCollection(&c.iter().map(|c| D2D1_GRADIENT_STOP { position: c.0, color: rgb(c.1, c.2) }).collect::<Vec<_>>(), D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP);
            let to = Matrix3x2 { M11: scale, M12: 0.0, M21: 0.0, M22: scale, M31: mid - 440.0 * scale, M32: top - 133.0 * scale };
            t.SetTransform(&to);
            let x = if right { 740.0 } else { 140.0 };
            // Light on the desk below the Mac's side.
            let g = t.CreateRadialGradientBrush(&D2D1_RADIAL_GRADIENT_BRUSH_PROPERTIES { center: v(x, 268.0), gradientOriginOffset: v(0.0, 0.0), radiusX: 230.0, radiusY: 74.0 }, None, &stops(&[(0.0, 0x4b78e8, 0.55), (0.45, 0x4b78e8, 0.2), (1.0, 0x4b78e8, 0.0)])?)?;
            g.SetOpacity(0.35 + 0.65 * beat);
            t.FillEllipse(&D2D1_ELLIPSE { point: v(x, 268.0), radiusX: 230.0, radiusY: 74.0 }, &g);
            t.FillGeometry(&self.screen, &t.CreateSolidColorBrush(&rgb(0x15151b, 1.0), None)?, None);
            let (a, b) = if right { (20.0, 860.0) } else { (860.0, 20.0) };
            let l = t.CreateLinearGradientBrush(&D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES { startPoint: v(a, 0.0), endPoint: v(b, 0.0) }, None, &stops(&[(0.0, 0x1f3f8f, 0.0), (0.735, 0x1f3f8f, 0.0), (0.745, 0x2b4fae, 1.0), (1.0, 0x5b93ff, 1.0)])?)?;
            l.SetOpacity(0.3 + 0.7 * beat);
            t.FillGeometry(&self.screen, &l, None);
            t.DrawGeometry(&self.screen, &t.CreateSolidColorBrush(&rgb(0xffffff, 0.14), None)?, 1.5 / scale, None);
            t.SetTransform(&Matrix3x2::identity());
            let line = |text: &str, f: &IDWriteTextFormat, y: f32, tall: f32, a: f32| -> Result<()> {
                let c: Vec<u16> = text.encode_utf16().collect();
                t.DrawText(&c, f, &D2D_RECT_F { left: 48.0, top: y, right: z.width - 48.0, bottom: y + tall }, &t.CreateSolidColorBrush(&rgb(0xffffff, a), None)?, D2D1_DRAW_TEXT_OPTIONS_NONE, DWRITE_MEASURING_MODE_NATURAL);
                Ok(())
            };
            let y = top + 126.0 * scale + 58.0;
            line(title, &self.title, y, 40.0, 1.0)?;
            line(detail, &self.detail, y + 46.0, 70.0, 0.72)?;
            t.EndDraw(None, None)
        }
    }
}
