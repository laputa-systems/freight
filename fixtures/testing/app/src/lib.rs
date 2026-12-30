//! ```
//! assert_eq!(app::doubled(), 84);
//! ```

pub fn doubled() -> u32 {
    answer_macro::answer!() * 2
}

pub const STAMP: &str = env!("APP_STAMP");

#[cfg(test)]
mod tests {
    #[test]
    fn helper_agrees() {
        assert_eq!(super::doubled(), helper::expected());
    }
}
