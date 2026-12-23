use proc_macro::TokenStream;

#[proc_macro]
pub fn define_answer(_: TokenStream) -> TokenStream {
    format!("fn answer() -> &'static str {{ \"macro {}\" }}", shared::sides()).parse().unwrap()
}
