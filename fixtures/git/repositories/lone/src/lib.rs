#[cfg(feature = "absent")]
compile_error!("the workspace turns the default features off");

pub fn name() -> &'static str {
    if cfg!(feature = "loud") { "LONE" } else { "lone" }
}
