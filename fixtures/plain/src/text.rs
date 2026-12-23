pub fn describe() -> String {
    let volume = if cfg!(feature = "loud") { "loud" } else { "quiet" };
    format!("{} {} {}", env!("CARGO_PKG_NAME"), env!("CARGO_PKG_VERSION"), volume)
}
