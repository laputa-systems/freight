pub fn expected() -> u32 {
    assert!(cfg!(feature = "loud"));
    app::doubled()
}
