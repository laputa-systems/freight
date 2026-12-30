#[unsafe(no_mangle)]
pub extern "C" fn archived() -> u32 {
    app::doubled()
}
