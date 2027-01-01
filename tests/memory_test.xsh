use builds
use test_arguments

const WRAPPER = r"""#!/bin/sh
printf 'start\n' >> "$MEMORY_TRACE"
sleep 0.25
"$@"
result=$?
printf 'end\n' >> "$MEMORY_TRACE"
exit "$result"
"""

const TESTS = r"""fn passes() { counted(); }

#[test]
fn second_passes() { counted(); }

fn counted() {
    use std::io::Write;
    let path = std::env::var("MEMORY_TRACE").unwrap();
    let mut file = std::fs::OpenOptions::new().create(true).append(true).open(path).unwrap();
    writeln!(file, "start").unwrap();
    std::thread::sleep(Duration::from_millis(300));
    writeln!(file, "end").unwrap();
}
"""

proc peak(file: Path) -> Result[Int, Error] {
  var active = 0
  var maximum = 0
  for line in file.read_text()?.lines() {
    if line == "start" { active += 1 } else if line == "end" { active -= 1 } else { fail "unexpected trace event" }
    test.ok(active >= 0, "balanced trace")?
    if active > maximum { maximum = active }
  }
  test.eq(active, 0, "all work completed")?
  Ok(maximum)
}

test memory_arguments_validate_and_only_reduce_limits {
  let unchanged = test_arguments.parse([])?
  test.eq(test_arguments.cap(unchanged, 7), 7)?
  let narrow = test_arguments.parse(["--memory-mib=100", "--job-memory-mib", "60"])?
  test.eq(narrow.memory_slots, 1)?
  test.eq(test_arguments.cap(narrow, 8), 1)?
  let larger = test_arguments.parse(["--job-memory-mib=100", "--memory-mib", "450"])?
  test.eq(larger.memory_slots, 4)?
  test.eq(test_arguments.cap(larger, 7), 4)?
  test.eq(test_arguments.cap(larger, 2), 2)?
  test.ok("--memory-mib" in larger.common and "--job-memory-mib" in larger.common, "replay preserves reservations")?
  let documentation = test_arguments.parse(["--doc", "--memory-mib", "400", "--job-memory-mib", "200"])?
  test.ok(documentation.doc, "documentation mode accepts reservations")?
  test.eq(test_arguments.cap(documentation, 3), 2)?
  for arguments in [
    ["--memory-mib", "1"], ["--job-memory-mib", "1"],
    ["--memory-mib", "0", "--job-memory-mib", "1"], ["--memory-mib", "1", "--job-memory-mib", "0"],
    ["--memory-mib", "1", "--job-memory-mib", "2"], ["--memory-mib", "-1", "--job-memory-mib", "1"],
    ["--memory-mib", "1.5", "--job-memory-mib", "1"], ["--memory-mib", "9223372036854775808", "--job-memory-mib", "1"],
    ["--memory-mib", "2", "--memory-mib=2", "--job-memory-mib", "1"],
    ["--memory-mib", "2", "--job-memory-mib", "1", "--job-memory-mib=1"],
  ] { test.ok(test_arguments.parse(arguments) is Err(_), arguments.join(" "))? }
}

test invalid_memory_arguments_do_not_create_a_target { |ctx|
  let project = builds.fixture(ctx, "testing")?
  for arguments in [["--memory-mib", "1"], ["--job-memory-mib", "1"], ["--memory-mib", "1", "--job-memory-mib", "2"]] {
    let command = builds.test_command(project, arguments)?[1..]
    let result = run.capture --text sh @command
    test.eq(result.status.shell_code()?, 2, result.stderr)?
    test.ok(! builds.target(project, "freight").exists()?, "invalid reservation has no build side effects")?
  }
}

test memory_reservations_cap_cold_compiler_jobs { |ctx|
  for {total, expected} in [{total: "64", expected: 1}, {total: "256", expected: 4}] {
    let project = builds.fixture(ctx, "testing")?
    let wrapper = project.base / "wrapper"
    let trace = project.base / "compiler-trace"
    wrapper.write(WRAPPER, mode: 0o755)
    env ({MEMORY_TRACE: trace.display()}) {
      let command = builds.test_command(project, ["--workspace", "--no-run", "--wrapper", wrapper.display(), "--build-jobs", "4", "--memory-mib", total, "--job-memory-mib", "64"])?[1..]
      let result = run.capture --text sh @command
      test.eq(result.status.shell_code()?, 0, result.stderr)?
      let observed = peak(trace)?
      test.ok(observed <= expected, f"compiler peak {observed} exceeds {expected}")?
      if expected == 4 { test.ok(observed > 1, "generous budget permits parallel compiler jobs")? }
    }?
  }
}

test memory_reservations_cap_warm_test_threads { |ctx|
  let project = builds.fixture(ctx, "outcomes")?
  builds.apply(project, builds.Edit(name: "measure concurrent tests", file: "cases/tests/failing.rs", old: "fn passes() {}", new: TESTS))?
  let trace = project.base / "test-trace"
  env ({MEMORY_TRACE: trace.display()}) {
    for {budget, expected} in [
      {budget: ["--memory-mib", "64", "--job-memory-mib", "64"], expected: 1},
      {budget: ["--memory-mib", "256", "--job-memory-mib", "64"], expected: 2},
      {budget: [], expected: 2},
    ] {
      trace.write("")
      let args = ["--format", "json", "--test", "failing", "-E", "test(passes)", "--test-threads", "2", "--build-jobs", "4", @budget, "--stress", "2"]
      let command = builds.test_command(project, args)?[1..]
      let result = run.capture --text sh @command
      test.eq(result.status.shell_code()?, 0, result.stderr)?
      let records = [json.decode(line)?.require(builds.RecordLine)? for line in result.stdout.lines()]
      let selected = [record.test ?? "" for record in records if record.kind == .Case] |> sort
      test.eq(selected, ["passes", "passes", "second_passes", "second_passes"], "both tests execute twice")?
      let observed = peak(trace)?
      test.eq(observed, expected, f"test thread peak with budget {budget.join(" ")}")?
    }
  }?
}

test memory_reservations_cap_documentation_threads { |ctx|
  let project = builds.fixture(ctx, "examples")?
  let source = project.root / "helper/src/lib.rs"
  let example = """/// ```
/// use std::io::Write;
/// let mut file = std::fs::OpenOptions::new().create(true).append(true).open(std::env::var("MEMORY_TRACE").unwrap()).unwrap();
/// writeln!(file, "start").unwrap();
/// std::thread::sleep(std::time::Duration::from_millis(300));
/// writeln!(file, "end").unwrap();
/// ```
"""
  source.write(f"{example}{example}pub fn expected() -> u32 {{ 42 }}\n")?
  let trace = project.base / "doc-trace"
  env ({MEMORY_TRACE: trace.display()}) {
    for {total, expected} in [{total: "64", expected: 1}, {total: "256", expected: 2}] {
      trace.write("")
      let args = ["--doc", "-p", "helper", "--test-threads", "2", "--memory-mib", total, "--job-memory-mib", "64"]
      let command = builds.test_command(project, args)?[1..]
      let result = run.capture --text sh @command
      test.eq(result.status.shell_code()?, 0, result.stderr)?
      test.eq(peak(trace)?, expected, f"documentation thread peak with budget {total}")?
    }
  }?
}
