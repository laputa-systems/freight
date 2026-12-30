pub fn three() -> u32 {
    3
}

#[cfg(test)]
fn main() {
    assert_eq!(three(), 3);
}
