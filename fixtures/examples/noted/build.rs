fn main() {
    println!("cargo::rerun-if-changed=build.rs");
    println!("cargo::rustc-check-cfg=cfg(built)");
    println!("cargo::rustc-cfg=built");
    println!("cargo::rustc-env=STAMP=stamped");
    println!("cargo::rustc-link-arg=-Wl,--build-id=none");
    let out = std::env::var("OUT_DIR").unwrap();
    std::fs::write(format!("{out}/generated.rs"), "pub const GENERATED: u32 = 42;\n").unwrap();
    println!("cargo::rustc-link-search=native={out}");
}
