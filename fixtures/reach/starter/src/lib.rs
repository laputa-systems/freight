#[test]
fn names_the_program_of_another_package() {
    let program = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tool");
    assert_eq!(program.file_name().unwrap(), "tool");
}
