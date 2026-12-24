fn main() {
    println!("{} {}", native::answer(), env!("NATIVE_VERSION"));
    println!("{} {}", native::generated(), native::mode());
    println!("{}", whole::settings());
}
