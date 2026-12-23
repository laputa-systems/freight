include!(concat!(env!("OUT_DIR"), "/generated.rs"));

unsafe extern "C" {
    fn freight_answer() -> u32;
}

pub fn answer() -> u32 {
    unsafe { freight_answer() }
}

pub fn generated() -> &'static str {
    NAMES
}

pub fn mode() -> &'static str {
    if cfg!(special) { "special" } else { "ordinary" }
}
