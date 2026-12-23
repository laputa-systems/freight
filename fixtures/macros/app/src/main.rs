answer_macro::define_answer!();

fn main() {
    println!("{} host={} target={}", answer(), env!("HOST_SIDE"), shared::sides());
}
