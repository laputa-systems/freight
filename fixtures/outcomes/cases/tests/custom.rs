//! A test program with its own main, which lists and runs tests as libtest does.
fn main() {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    let has = |name: &str| arguments.iter().any(|argument| argument == name);
    if has("--list") {
        // Tells a test of the runner that it was asked.
        if let Ok(file) = std::env::var("ASKED") {
            std::fs::write(file, "").unwrap();
        }
        if !has("--ignored") {
            println!("own::first: test");
            println!("own::second: test");
        }
        return;
    }
    let at = arguments.iter().position(|argument| argument == "--exact").unwrap();
    println!("ran {}", arguments[at + 1]);
    if arguments[at + 1] == "own::second" {
        std::process::exit(3);
    }
}
