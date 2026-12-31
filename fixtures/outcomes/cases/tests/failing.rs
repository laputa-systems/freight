//! Each way a test can fail. The ones that wait would outlast the profile's limit.
use std::process::Command;
use std::time::Duration;

#[test]
fn passes() {}

#[test]
fn panics() {
    println!("printed before the panic");
    panic!("the reason");
}

#[test]
fn aborts() {
    std::process::abort();
}

#[test]
fn exits() {
    std::process::exit(7);
}

#[test]
fn kills_itself() {
    let me = std::process::id().to_string();
    Command::new("kill").args(["-KILL", &me]).status().unwrap();
    std::thread::sleep(Duration::from_secs(600));
}

#[test]
fn outlasts_the_limit() {
    let _child = Command::new("sleep").arg("600.25").spawn().unwrap();
    std::thread::sleep(Duration::from_secs(600));
}

#[test]
#[ignore]
fn ignored_and_fails() {
    panic!("ignored");
}

#[test]
#[ignore = "slow"]
fn ignored_and_passes() {}
