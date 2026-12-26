pub fn main() {
    println!("cargo:rerun-if-changed=app.ico");
    let name = match std::env::var("CARGO_PKG_NAME").unwrap().as_str() { "macsides" => "Mac Side Screens", "keyswitch" => "Key Switch", "nebula" => "Nebula", _ => "Game Center" };
    println!("cargo:rerun-if-changed=ui/index.html");
    let mut r = winresource::WindowsResource::new();
    r.set_icon("app.ico").set("ProductName", name).set("FileDescription", name).set_manifest(
        r#"<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
<trustInfo xmlns="urn:schemas-microsoft-com:asm.v3"><security><requestedPrivileges><requestedExecutionLevel level="asInvoker" uiAccess="false"/></requestedPrivileges></security></trustInfo>
<compatibility xmlns="urn:schemas-microsoft-com:compatibility.v1"><application><supportedOS Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}"/></application></compatibility>
<application xmlns="urn:schemas-microsoft-com:asm.v3"><windowsSettings><dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2</dpiAwareness></windowsSettings></application>
<dependency><dependentAssembly><assemblyIdentity type="win32" name="Microsoft.Windows.Common-Controls" version="6.0.0.0" processorArchitecture="*" publicKeyToken="6595b64144ccf1df" language="*"/></dependentAssembly></dependency></assembly>"#,
    );
    if std::path::Path::new("two.ico").exists() { r.set_icon_with_id("two.ico", "2"); }
    r.compile().expect("resources");
}
