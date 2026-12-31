fn not_used() {}

pub fn name() -> String {
    format!("base {}", env!("CARGO_PKG_VERSION"))
}
