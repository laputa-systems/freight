pub fn name() -> String {
    assert!(!cfg!(feature = "missing"));
    format!("{} {} {}", inner::NAME, swapped::NAME, common::name())
}
