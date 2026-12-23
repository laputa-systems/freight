fn main() {
    println!("cargo::rerun-if-changed=build.rs");
    println!("cargo::rustc-env=NATIVE_VERSION={}", std::env::var("DEP_FREIGHTNATIVE_VERSION").unwrap());
    println!("cargo::rustc-link-arg-bins=-Wl,--defsym=freight_marker=0x2a");
}
