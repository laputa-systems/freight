fn main() {
    println!("{} {}", env!("CARGO_BIN_NAME"), app::doubled());
}

#[test]
fn a_program_has_tests() {
    assert_eq!(app::doubled(), helper::expected());
}
