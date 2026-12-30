fn main() {
    assert!(cfg!(test));
    println!("own loop {}", app::doubled());
}
