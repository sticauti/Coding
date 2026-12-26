#[path = "../shared/build-app.rs"] mod app;
use windows::{core::PCSTR, Win32::Graphics::Direct3D::{Fxc::*, ID3DBlob, D3D_SHADER_MACRO}};
/// The shaders are turned into the card's language here, so the app has nothing to compile when it starts.
fn main() {
    app::main();
    println!("cargo:rerun-if-changed=src/sky.hlsl"); println!("cargo:rerun-if-changed=build.rs"); println!("cargo:rerun-if-changed=../shared/build-app.rs");
    let text = std::fs::read("src/sky.hlsl").unwrap();
    let out = std::env::var("OUT_DIR").unwrap();
    for (name, kind) in [("bake", "cs"), ("splat", "cs"), ("field", "cs"), ("stepStars", "cs"), ("lit", "cs"), ("full", "vs"), ("backdrop", "ps"), ("tileV", "vs"), ("bendV", "vs"), ("skyF", "ps"), ("lensF", "ps"), ("skyF+", "ps"), ("lensF+", "ps"), ("puffV", "vs"), ("puffF", "ps"), ("spriteV", "vs"), ("blobF", "ps"), ("farNewV", "vs"), ("farF", "ps"), ("starV", "vs"), ("starF", "ps"), ("lightV", "vs"), ("lightF", "ps")] {
        let entry = format!("{}\0", name.trim_end_matches('+'));
        let model = format!("{kind}_5_0\0");
        let mix = [D3D_SHADER_MACRO { Name: PCSTR(c"MIX".as_ptr() as _), Definition: PCSTR(c"1".as_ptr() as _) }, D3D_SHADER_MACRO::default()];
        let (mut code, mut said): (Option<ID3DBlob>, Option<ID3DBlob>) = (None, None);
        unsafe {
            let bytes = |b: &ID3DBlob| std::slice::from_raw_parts(b.GetBufferPointer() as *const u8, b.GetBufferSize()).to_vec();
            let r = D3DCompile(text.as_ptr() as _, text.len(), None, name.ends_with('+').then_some(mix.as_ptr()), None, PCSTR(entry.as_ptr()), PCSTR(model.as_ptr()), D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, &mut code, Some(&mut said));
            if r.is_err() { panic!("{name}: {}", said.map(|b| String::from_utf8_lossy(&bytes(&b)).to_string()).unwrap_or_default()) }
            std::fs::write(format!("{out}/{}.cso", name.replace('+', "2")), bytes(&code.unwrap())).unwrap();
        }
    }
}
