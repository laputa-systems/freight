fn main() {
    let _ = std::fs::metadata("/");
    println!("{} {} {} {} {} {}", swapped_directly::NAME, apart::name(), common::name(), outer::name(), twin::VERSION, twin_private::VERSION);
}
