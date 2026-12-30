fn main() {
    println!("cargo::rerun-if-changed=build.rs");
    println!("cargo::rustc-env=APP_STAMP=stamped");
    println!("cargo::rustc-env=CARGO_PKG_NAME=not-this");
    println!("cargo::rustc-link-search=native={}/native", std::env::var("OUT_DIR").unwrap());
    println!("cargo::rustc-link-arg-tests=-Wl,--build-id=none");
    println!("cargo::rustc-link-arg-examples=-Wl,--build-id=none");
    println!("cargo::rustc-link-arg-bins=-Wl,--build-id=none");
}
