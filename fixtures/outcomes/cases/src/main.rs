unsafe extern "C" {
    fn syscall(number: std::ffi::c_long, ...) -> std::ffi::c_long;
}

/// Ends the first thread and keeps another. The system then lists the process as a zombie.
fn lose_the_first_thread() {
    std::thread::spawn(|| std::thread::sleep(std::time::Duration::from_secs(600)));
    let exit = if cfg!(target_arch = "aarch64") { 93 } else { 60 };
    unsafe { syscall(exit, 0) };
}

fn main() {
    if std::env::args().nth(1).as_deref() == Some("stay") {
        lose_the_first_thread();
    }
    println!("{}", cases::answer());
}

#[test]
fn a_program_has_tests() {}
