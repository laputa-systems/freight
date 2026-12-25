pub fn name() -> String {
    format!("apart {} {}", env!("CARGO_PKG_VERSION"), common::name())
}
