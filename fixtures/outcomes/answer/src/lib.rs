use proc_macro::TokenStream;

#[proc_macro]
pub fn answer(_: TokenStream) -> TokenStream {
    text().parse().unwrap()
}

fn text() -> &'static str {
    "42"
}

#[test]
fn text_is_the_answer() {
    assert_eq!(text(), "42");
}
