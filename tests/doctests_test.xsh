use builds

# A line of the report.
type Line = {kind: Str, id: Str?, test: Str?, outcome: Str?, passed: Int?, failed: Int?, skipped: Int?}

const CARGO_LINE = rx"^test (.*\(line [0-9]+\)).* \.\.\. (ok|FAILED|ignored)$"

# How each example ends when Cargo runs it, one line for each.
proc by_cargo(project: builds.Project, arguments: List[Str]) -> Result[List[Str], Error] {
  let done = env ({
    RUSTC: (project.toolchain / "bin/rustc").display(), RUSTDOC: (project.toolchain / "bin/rustdoc").display(),
    CARGO_BUILD_RUSTC_WRAPPER: "", CARGO_TARGET_DIR: builds.target(project, "cargo").display(),
  }) {
    cd (project.root) {
      let cargo = project.toolchain / "bin/cargo"
      run.capture --text $cargo test --offline --locked --doc --no-fail-fast @arguments
    }?
  }
  let ends = [CARGO_LINE.captures(line) for line in done.stdout.lines()]
  [f"{parts[1]} {parts[2]}" for parts in ends if ! parts.is_empty() and parts[2] != "ignored"] |> sort
}

proc by_freight(project: builds.Project, arguments: List[Str]) -> Result[List[Line], Error] {
  let command = builds.test_command(project, ["--doc", "--format", "json", @arguments])?[1..]
  let done = run.capture --text sh @command
  [json.decode(line)?.require(Line)? for line in done.stdout.lines()]
}

pure ends(results: List[Line]) -> List[Str] {
  [f"{result.test ?? ""} {if result.outcome == "passed" { "ok" } else { "FAILED" }}" for result in results if result.kind == "test"] |> sort
}

test examples_end_as_with_cargo { |ctx|
  let project = builds.fixture(ctx, "examples")?
  let cases = [
    ["--workspace"], ["--workspace", "--release"], ["-p", "noted", "--features", "extra"], ["--workspace", "--target", project.host],
  ]
  for arguments in cases {
    let theirs = by_cargo(project, arguments)?
    let ours = by_freight(project, ["--no-fail-fast", @arguments])?
    let label = arguments.join(" ")
    test.ok("noted/src/lib.rs - answer (line 5) ok" in theirs, f"{label}: {theirs.join("; ")}")?
    test.eq(ends(ours), theirs, f"{label}: {ends(ours).join("; ")}, and Cargo has {theirs.join("; ")}")?
    test.eq(ours[ours.len() - 1].skipped, 1, f"{label}: what is ignored counts as skipped")?
  }
}

test a_run_takes_the_examples_that_its_arguments_select { |ctx|
  let project = builds.fixture(ctx, "examples")?
  let listed = by_freight(project, ["--workspace", "--list"])?
  test.eq(listed.len(), 10, "every example that is not ignored")?
  test.eq([result.test ?? "" for result in by_freight(project, ["--workspace", "--list", "--run-ignored", "only"])?], ["noted/src/lib.rs - Ways (line 21)"], "ignored ones")?

  let first = by_freight(project, ["--workspace"])?
  test.eq(first[first.len() - 1].failed, 1, "the run ends with the first library that has a failure")?
  let named = by_freight(project, ["-p", "noted", "Ways"])?
  test.eq(ends(named), [
    "noted/src/lib.rs - Ways (line 25) ok", "noted/src/lib.rs - Ways (line 29) ok", "noted/src/lib.rs - Ways (line 33) ok",
    "noted/src/lib.rs - Ways (line 37) ok",
  ], ends(named).join("; "))?

  let refusals = [["--failed"], ["-E", "all()"], ["--partition", "slice:1/2"], ["--stress", "2"], ["--retries", "1"], ["--no-run"], ["--lib"], ["with a space"]]
  for arguments in refusals {
    let command = builds.test_command(project, ["--doc", @arguments])?[1..]
    let refused = run.capture --text sh @command
    test.eq(refused.status.shell_code()?, 2, f"{arguments.join(" ")}: {refused.stderr}")?
  }
  let flags = env ({RUSTDOCFLAGS: "--cfg other"}) {
    let command = builds.test_command(project, ["--doc"])?[1..]
    run.capture --text sh @command
  }
  test.ok(! flags.status.ok and "RUSTDOCFLAGS" in flags.stderr, flags.stderr)?

  let command = builds.test_command(project, ["--doc", "-p", "quiet"])?[1..]
  let none = run.capture --text sh @command
  test.eq(none.status.shell_code()?, 0, f"a library without examples: {none.stderr}")?

  let config = project.root / ".cargo/config.toml"
  config.parent().mkdir(parents: true)?
  config.write((config.read_text() ?? "") + "\n[build]\nrustdocflags = [\"--cfg\", \"other\"]\n")?
  let configured = run.capture --text sh @command
  test.ok(! configured.status.ok and "rustdocflags" in configured.stderr, configured.stderr)?
}

test a_cancelled_run_leaves_no_example_running { |ctx|
  let project = builds.fixture(ctx, "examples")?
  let started = project.base / "started"
  let source = project.root / "helper/src/lib.rs"
  let example = f"std::fs::write(\"{started}\", \"\").unwrap();\n/// std::thread::sleep(std::time::Duration::from_secs(100));"
  let body = "{}"
  source.write(f"/// ```\n/// {example}\n/// ```\npub fn waits() {body}\n")?
  let command = builds.test_command(project, ["--doc", "-p", "helper"])?
  let handle = spawn process.command_argv(command[0], command, stdin: p"/dev/null", stderr: project.base / "cancelled")?
  for _ in range(600) {
    break when started.exists()?
    time.sleep(50ms)
  }
  test.ok(started.exists()?, "the example runs")?
  process.kill(handle.pid, signal: "TERM")?
  test.eq((wait handle?).signal_number()?, 15, "what the run died of")?
  test.eq(builds.left_behind(project)?, [], "what outlived the run")?
}

test documentation_that_rustdoc_cannot_read_is_an_error { |ctx|
  let project = builds.fixture(ctx, "examples")?
  # Rustc takes it, because only rustdoc has this cfg.
  let source = project.root / "helper/src/lib.rs"
  source.write(source.read_text()? + "\n#[cfg(doctest)]\ncompile_error!(\"not for rustdoc\");\n")?
  let command = builds.test_command(project, ["--doc", "--workspace"])?[1..]
  let done = run.capture --text sh @command
  test.ok(done.status.shell_code()? not in [0, 100], done.stderr)?
  test.ok("could not test the documentation of helper" in done.stderr and "not for rustdoc" in done.stderr, done.stderr)?
}
