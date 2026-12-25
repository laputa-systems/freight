pub fn name() -> &'static str {
    if cfg!(all(feature = "plain", feature = "loud")) { "loud and plain" } else { "other" }
}
