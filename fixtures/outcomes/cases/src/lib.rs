pub fn answer() -> u32 {
    answer::answer!()
}

#[cfg(test)]
mod tests {
    #[test]
    fn expands() {
        assert_eq!(super::answer(), 42);
    }

    #[test]
    #[should_panic(expected = "expected")]
    fn panics_as_expected() {
        panic!("expected");
    }
}
