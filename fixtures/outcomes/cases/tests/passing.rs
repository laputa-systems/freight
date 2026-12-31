use std::path::Path;
use std::process::Command;

#[test]
fn runs_in_its_package() {
    assert!(Path::new("tests/passing.rs").exists());
    assert_eq!(std::env::var("CARGO_PKG_NAME").unwrap(), "cases");
    assert_eq!(std::env::var("NEXTEST").unwrap(), "1");
}

#[test]
fn finds_its_program() {
    let output = Command::new(env!("CARGO_BIN_EXE_cases")).output().unwrap();
    assert_eq!(output.stdout, b"42\n");
}

/// Passes on the second attempt when `FLAKY` names a directory.
#[test]
fn flaky() {
    let Ok(directory) = std::env::var("FLAKY") else { return };
    let mark = Path::new(&directory).join("attempted");
    let again = mark.exists();
    std::fs::write(&mark, "").unwrap();
    assert!(again, "first attempt");
}

/// Leaves three processes behind, two of them in a session of their own.
#[test]
fn leaves_children() {
    for program in [&["sleep", "600.5"][..], &["setsid", "sleep", "600.75"], &["setsid", env!("CARGO_BIN_EXE_cases"), "stay"]] {
        Command::new(program[0])
            .args(&program[1..])
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn()
            .unwrap();
    }
}

/// Waits for a process that it is not the parent of to disappear.
#[test]
fn sees_an_orphan_end() {
    let started = Command::new("sh").args(["-c", "sleep 0.2 >/dev/null 2>&1 & echo $!"]).output().unwrap();
    let orphan = String::from_utf8(started.stdout).unwrap();
    let exists = || Command::new("kill").args(["-0", orphan.trim()]).output().unwrap().status.success();
    assert!(exists());
    let limit = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while exists() {
        assert!(std::time::Instant::now() < limit, "still there");
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
}
