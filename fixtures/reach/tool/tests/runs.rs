#[test]
fn is_built() {
    assert!(std::path::Path::new(env!("CARGO_BIN_EXE_tool")).exists());
}
