use proc_macro::TokenStream;

/// ```
/// assert_eq!(macros::answer!(), 42);
/// ```
#[proc_macro]
pub fn answer(_: TokenStream) -> TokenStream {
    "42".parse().unwrap()
}
