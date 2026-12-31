fn main() {
    println!("{} {} {} {}", env!("BASE"), lone::name(), renamed::name(), swapped::name());
}

#[test]
fn has_every_package() {
    assert_eq!(env!("BASE"), "base 0.3.1");
    assert_eq!(lone::name(), "LONE");
    assert_eq!(renamed::name(), "top 0.3.1 over base 0.3.1, built");
    assert_eq!(swapped::name(), "swapped");
    assert_eq!(tagged::NAME, "tagged");
}
