fn main() {
    println!("{} {}", greeting::hello(env!("CARGO_BIN_NAME")), sums::add(20, 3));
}
