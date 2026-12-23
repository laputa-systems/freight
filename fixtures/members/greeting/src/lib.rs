pub fn hello(name: &str) -> String {
    format!("hello {name} {}", numbers::add(1, 1))
}
