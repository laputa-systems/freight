fn main() {
    println!("cargo::rustc-env=WHOLE_SETTINGS={}", std::fs::read_to_string("settings.txt").unwrap().trim());
}
