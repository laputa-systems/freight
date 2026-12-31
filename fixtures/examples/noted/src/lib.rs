//! ```
//! assert_eq!(noted::answer(), helper::expected());
//! ```

/// ```
/// #[cfg(not(built))]
/// compile_error!("the build script's cfg is missing");
/// assert_eq!(env!("STAMP"), "stamped");
/// assert_eq!(std::fs::read_to_string("data.txt").unwrap(), "read\n");
/// ```
///
/// ```
/// println!("said");
/// eprintln!("warned");
/// assert_eq!(noted::answer(), 0);
/// ```
pub fn answer() -> u32 {
    macros::answer!()
}

/// ```ignore
/// assert!(false);
/// ```
///
/// ```no_run
/// loop {}
/// ```
///
/// ```compile_fail
/// let number: u32 = "";
/// ```
///
/// ```should_panic
/// panic!();
/// ```
///
/// ```standalone_crate
/// assert!(std::env::var("CARGO_MANIFEST_DIR").unwrap().ends_with("noted"));
/// ```
pub struct Ways;

#[cfg(feature = "extra")]
/// ```
/// noted::extra();
/// ```
pub fn extra() {}

include!(concat!(env!("OUT_DIR"), "/generated.rs"));
