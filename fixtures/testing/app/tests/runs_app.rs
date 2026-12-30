use std::process::Command;

#[test]
fn the_program_is_built() {
    let output = Command::new(env!("CARGO_BIN_EXE_app")).output().unwrap();
    assert_eq!(output.stdout, b"app 84\n");
    assert_eq!(std::env::var("CARGO_BIN_EXE_app").unwrap(), env!("CARGO_BIN_EXE_app"));
}

#[test]
fn it_runs_where_cargo_runs_it() {
    assert_eq!(std::env::current_dir().unwrap().to_str().unwrap(), env!("CARGO_MANIFEST_DIR"));
    assert_eq!(std::env::var("CARGO_MANIFEST_DIR").unwrap(), env!("CARGO_MANIFEST_DIR"));
    assert_eq!(std::env::var("APP_STAMP").unwrap(), "stamped");
    assert_eq!(std::env::var("CONFIGURED").unwrap(), "by the configuration");
    std::fs::write(concat!(env!("CARGO_TARGET_TMPDIR"), "/written"), "").unwrap();
}
