mod text;

fn main() {
    println!("{}", text::describe());
    println!("{} {}", env!("CARGO_PKG_VERSION_PRE"), env!("CARGO_PKG_AUTHORS"));
    println!("ambient {:?}", option_env!("FREIGHT_FIXTURE_AMBIENT"));
}
