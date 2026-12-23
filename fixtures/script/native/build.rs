use std::path::PathBuf;
use std::process::Command;
use std::{env, fs};

fn main() {
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    println!("cargo::rerun-if-changed=answer.rs");
    println!("cargo::rerun-if-changed=data");
    println!("cargo::rerun-if-env-changed=FREIGHT_FIXTURE_MODE");
    let status = Command::new(env::var_os("RUSTC").unwrap())
        .args(["--crate-type=lib", "--crate-name=answer", "--emit=obj", "-Cpanic=abort", "-Copt-level=1"])
        .args(["--target", &env::var("TARGET").unwrap(), "answer.rs", "-o"])
        .arg(out.join("answer.o"))
        .status()
        .unwrap();
    assert!(status.success());
    let status = Command::new("ar").arg("rcs").arg(out.join("libfreightnative.a")).arg(out.join("answer.o")).status().unwrap();
    assert!(status.success());
    let mut names: Vec<_> = fs::read_dir("data").unwrap().map(|entry| entry.unwrap().file_name().into_string().unwrap()).collect();
    names.sort();
    fs::write(out.join("generated.rs"), format!("pub const NAMES: &str = {:?};\n", names.join(","))).unwrap();
    println!("cargo::rustc-link-search=native={}", out.display());
    println!("cargo::rustc-link-lib=static=freightnative");
    println!("cargo::rustc-check-cfg=cfg(special)");
    if env::var("FREIGHT_FIXTURE_MODE").as_deref() == Ok("special") {
        println!("cargo::rustc-cfg=special");
    }
    println!("cargo:version=7.1");
}
