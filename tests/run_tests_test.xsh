use builds
use filterset
use nextest

type Told = {kind: Str, id: Str?, test: Str?, outcome: Str?, attempts: Int?, code: Int?, signal: Str?, panic: Str?}

type Selected = {arguments: List[Str], tests: List[Str]}

type Run = {code: Int, records: List[Told], stdout: Str, stderr: Str}
type Remembered = {test: Str}

proc run_tests(project: builds.Project, arguments: List[Str]) -> Result[Run, Error] {
  let command = builds.test_command(project, ["--format", "json", @arguments])?[1..]
  let done = run.capture --text sh @command
  let records = [json.decode(line)?.require(Told)? for line in done.stdout.lines()]
  Run(
    code: done.status.shell_code()?, records: [record for record in records if record.kind != "summary"], stdout: done.stdout,
    stderr: done.stderr,
  )
}

pure outcomes(done: Run) -> List[Str] {
  [f"{record.id ?? ""} {record.test ?? ""}: {record.outcome ?? ""}" for record in done.records] |> sort
}

test every_way_to_end_is_reported_as_nextest_does { |ctx|
  let project = builds.fixture(ctx, "outcomes")?
  let done = run_tests(project, [])?
  test.eq(done.code, 100, done.stderr)?
  # The outcomes of cargo-nextest 0.9.146 for the same workspace.
  test.eq(outcomes(done), [
    "answer text_is_the_answer: passed", "cases tests::expands: passed", "cases tests::panics_as_expected: passed",
    "cases::bin/cases a_program_has_tests: passed", "cases::custom own::first: passed", "cases::custom own::second: failed",
    "cases::failing aborts: failed", "cases::failing exits: failed", "cases::failing kills_itself: failed",
    "cases::failing outlasts_the_limit: timed-out", "cases::failing panics: failed", "cases::failing passes: passed",
    "cases::passing finds_its_program: passed", "cases::passing flaky: passed", "cases::passing leaves_children: passed",
    "cases::passing runs_in_its_package: passed", "cases::passing sees_an_orphan_end: passed",
  ], "outcomes")?
  let how = {[record.test ?? ""]: record for record in done.records}
  test.eq([how["exits"].code, how["own::second"].code, how["panics"].code], [7, 3, 101], "exit statuses")?
  test.eq([how["aborts"].signal, how["kills_itself"].signal], ["SIGABRT", "SIGKILL"], "signals")?
  test.eq(how["panics"].panic, "cases/tests/failing.rs:11:5", "place of the panic")?
  test.eq(builds.left_behind(project)?, [], "processes that outlived the run")?

  let again = run_tests(project, ["--failed"])?
  test.eq(again.records.len(), 6, "only what failed runs again")?
  let _ = (builds.target(project, "freight") / ".freight/test-run/failed").remove()?
  let cut = run_tests(project, ["--fail-fast", "--retries", "1", "--test-threads", "2", "-E", "test(=panics) | test(outlasts)"])?
  test.eq([record.test ?? "" for record in cut.records], ["panics"], "the slow test does not get its second attempt")?
  let unfinished = run_tests(project, ["--failed", "--list"])?
  test.eq([record.test ?? "" for record in unfinished.records], ["outlasts_the_limit", "panics"], "its first attempt failed")?
  let shown = builds.test_command(project, ["panics"])?[1..]
  let text = run.capture --text sh @shown
  for part in ["exit status 101", "the reason", "again:  freight test --project ", " --offline -p cases --test failing -E 'test(=panics)'", "1 failed"] {
    test.ok(part in text.stderr, f"a person sees {part}: {text.stderr}")?
  }
}

test a_run_takes_what_its_arguments_select { |ctx|
  let project = builds.fixture(ctx, "outcomes")?
  let cases: List[Selected] = [
    {arguments: ["-p", "answer"], tests: ["text_is_the_answer"]},
    {arguments: ["-E", "binary(custom) | test(/^tests::e/)"], tests: ["own::first", "own::second", "tests::expands"]},
    {arguments: ["-E", "package(cases) and not (test(s) + binary(=cases))"], tests: ["flaky"]},
    {arguments: ["-E", "test(=flaky)", "-E", "test(=aborts)"], tests: ["aborts", "flaky"]},
    {arguments: ["--run-ignored", "only"], tests: ["ignored_and_fails", "ignored_and_passes"]},
    {arguments: ["--run-ignored", "all", "ignored", "expands"], tests: ["ignored_and_fails", "ignored_and_passes", "tests::expands"]},
  ]
  for {arguments, tests} in cases {
    let listed = run_tests(project, ["--list", @arguments])?
    test.eq([record.test ?? "" for record in listed.records] |> sort, tests, arguments.join(" "))?
  }
  let listed = run_tests(project, ["--list"])?.records
  let all = [f"{record.id ?? ""} {record.test ?? ""}" for record in listed]
  var programs: List[Str] = []
  for record in listed {
    let id = record.id ?? ""
    programs += [id] when id not in programs
  }
  test.eq(programs, ["answer", "cases", "cases::custom", "cases::failing", "cases::passing", "cases::bin/cases"], "nextest's order")?
  var shards: List[Str] = []
  for shard in [1, 2, 3] {
    shards += [f"{record.id ?? ""} {record.test ?? ""}" for record in run_tests(project, ["--list", "--partition", f"slice:{shard}/3"])?.records]
  }
  test.eq(shards |> sort, all |> sort, "the shards together")?
  test.eq(run_tests(project, ["nothing_has_this_name"])?.code, 4, "no tests")?
  for {arguments, message} in [
    {arguments: ["-E", "package(answr) | test(flaky)"], message: "package(answr)"},
    {arguments: ["-E", "all() - binary(=x)"], message: "- binary(=x)"},
    {arguments: ["--bogus"], message: "--bogus"}, {arguments: ["--list=no"], message: "--list takes no value"}, {arguments: ["--profile", "nightly"], message: "profile.nightly"},
    {arguments: ["-P", "ci", "--profile=default"], message: "--profile is given twice"},
  ] {
    let refused = run_tests(project, arguments)?
    test.eq(refused.code, 2, f"{arguments.join(" ")}: {refused.stderr}")?
    test.ok(message in refused.stderr, refused.stderr)?
  }
}

# The tests of a program after its remembered ones were replaced. The invented name shows that it was not asked.
proc invented(project: builds.Project, history: Path) -> Result[List[Str], Error] {
  with db = sqlite.open(history)? {
    test.eq(db.execute("UPDATE listing SET cases = ? WHERE program = ?", [json.encode([{name: "invented", ignored: false}])?, "cases::failing"])?, 1)?
  }?
  listed(project, "failing")?
}

proc listed(project: builds.Project, binary: Str) -> Result[List[Str], Error] {
  let done = run_tests(project, ["--list", "-E", f"binary(={binary})"])?
  test.eq(done.code, 0, done.stderr)?
  order(done.records)
}

test a_program_is_asked_for_its_tests_again_when_it_or_its_environment_changed { |ctx|
  let project = builds.fixture(ctx, "outcomes")?
  let history = builds.target(project, "freight") / ".freight/test-run/history.db"
  let own = listed(project, "failing")?
  test.ok("panics" in own, "the first time")?
  test.eq(invented(project, history)?, ["invented"], "nothing changed")?
  env ({ANOTHER: "variable"}) { test.eq(invented(project, history)?, own, "another environment")? }?
  builds.apply(project, builds.Edit(name: "a new exit status", file: "cases/tests/failing.rs", old: "exit(7)", new: "exit(8)"))?
  test.eq(invented(project, history)?, own, "another program")?
  history.write("not a database, but long enough to be taken for a damaged one")?
  test.eq(listed(project, "failing")?, own, "a damaged history")?
  test.eq(invented(project, history)?, ["invented"], "the history that replaces it")?

  test.eq(listed(project, "custom")?, ["own::first", "own::second"], "a program with its own main")?
  (project.root / "cases/more-tests").write("own::third: test\n")?
  test.eq(listed(project, "custom")?, ["own::first", "own::second", "own::third"], "a file that this program reads")?

  # Another writer keeps the run from remembering anything.
  with db = sqlite.open(history)? {
    let _ = db.execute("BEGIN IMMEDIATE")?
    let done = run_tests(project, ["-E", "binary(=custom)"])?
    test.eq(done.code, 100, f"a history that cannot be written: {done.stderr}")?
    test.ok("database is locked" in done.stderr, f"exit {done.code}: {done.stderr}")?
  }?
}

pure order(records: List[Told]) -> List[Str] {
  [record.test ?? "" for record in records]
}

test a_run_starts_with_what_failed_and_with_what_takes_long { |ctx|
  let project = builds.fixture(ctx, "outcomes")?
  let arguments = ["--test-threads", "1", "--no-fail-fast", "-E", "test(=panics) | test(=passes) | test(=expands) | test(=flaky) | test(sees_an_orphan)"]
  # The tests of a program that is built early start early.
  let build = builds.test_command(project, ["--no-run"])?[1..]
  run sh @build
  test.eq(order(run_tests(project, arguments)?.records), ["panics", "passes", "flaky", "sees_an_orphan_end"], "nextest's order without a history")?
  test.eq(order(run_tests(project, arguments)?.records)[0..2], ["panics", "sees_an_orphan_end"], "a failure, then the longest")?
  builds.apply(project, builds.Edit(name: "a new exit status", file: "cases/tests/failing.rs", old: "fn passes() {}", new: "fn passes() { assert!(true) }"))?
  run sh @build
  let unmatched = [@build, "-E", "binary(nope)"]
  test.eq((run.capture --text sh @unmatched).status.shell_code()?, 2, "a filter that matches nothing, also with --no-run")?
  test.eq(order(run_tests(project, arguments)?.records)[0..3], ["panics", "passes", "sees_an_orphan_end"], "a changed program before what takes long")?

  let failing = ["--test-threads", "1", "--no-fail-fast", "-E", "test(=aborts) | test(=exits) | test(=panics)"]
  let _ = run_tests(project, failing)?
  with db = sqlite.open(builds.target(project, "freight") / ".freight/test-run/history.db")? {
    for index, name in ["panics", "exits", "aborts"] {
      let _ = db.execute(f"UPDATE time SET nanoseconds = {index + 1} WHERE test LIKE '%{name}'")?
    }
  }?
  test.eq(order(run_tests(project, failing)?.records), ["panics", "exits", "aborts"], "the quickest failure first")?
}

# Holds the compile of the test program `passing` until a test of another program has failed, or for longer than any test here lasts.
const HOLDING_WRAPPER = r"""#!/bin/sh
set -eu
case " $* " in *" --crate-name passing "*) ;; *) exec "$@" ;; esac
case "$HOLD" in
  forever) echo held > "$HELD"; exec sleep 100 ;;
  until-failure)
    tries=0
    until grep -q own::second "$FAILED" 2>/dev/null; do
      tries=$((tries + 1))
      test "$tries" -lt 600 || { echo "no test ran during the build" >&2; exit 1; }
      sleep 0.1
    done ;;
esac
exec "$@"
"""

type Holding = {project: builds.Project, options: List[Str], failed: Path, held: Path}

proc holding(ctx: TestContext) -> Result[Holding, Error] {
  let project = builds.fixture(ctx, "outcomes")?
  let wrapper = project.base / "wrapper.sh"
  wrapper.write(HOLDING_WRAPPER, mode: 0o755)?
  Holding(
    project:, options: ["--wrapper", wrapper.display()], failed: builds.target(project, "freight") / ".freight/test-run/failed",
    held: project.base / "held",
  )
}

test tests_run_while_other_programs_are_built { |ctx|
  let {project, options, failed} = holding(ctx)?
  env ({HOLD: "until-failure", FAILED: failed.display()}) {
    let done = run_tests(project, [@options, "--no-fail-fast", "-E", "binary(custom) | binary(passing)"])?
    test.eq(done.code, 100, done.stderr)?
    test.eq(outcomes(done), [
      "cases::custom own::first: passed", "cases::custom own::second: failed", "cases::passing finds_its_program: passed",
      "cases::passing flaky: passed", "cases::passing leaves_children: passed", "cases::passing runs_in_its_package: passed",
      "cases::passing sees_an_orphan_end: passed",
    ], "every test runs once")?
    test.eq(builds.left_behind(project)?, [], "processes that outlived the run")?
    test.eq(run_tests(project, [@options, "nothing_has_this_name"])?.code, 4, "no tests")?
  }?
}

test what_ends_a_run_ends_its_build { |ctx|
  let {project, options, failed, held} = holding(ctx)?
  env ({HOLD: "forever", HELD: held.display()}) {
    let done = run_tests(project, [@options, "--fail-fast", "-E", "binary(custom) | binary(passing)"])?
    test.eq(done.code, 100, done.stderr)?
    test.ok("cases::custom own::second: failed" in outcomes(done), done.stdout)?
    test.eq(builds.left_behind(project)?, [], "processes that outlived the failure")?

    held.remove()?
    failed.remove()?
    let command = builds.test_command(project, [@options, "--no-fail-fast"])?
    let handle = spawn process.command_argv(command[0], command, stdin: p"/dev/null", stderr: project.base / "cancelled")?
    for _ in range(600) {
      break when held.exists()? and failed.exists()?
      time.sleep(50ms)
    }
    test.ok(held.exists()? and failed.exists()?, "a compile and a test have started")?
    process.kill(handle.pid, signal: "TERM")?
    test.eq((wait handle?).signal_number()?, 15, "what the cancelled run died of")?
    let left = builds.left_behind(project)?
    test.eq(left, [], f"processes that outlived the cancelled run: {left.join(", ")}")?
  }?
  env ({HOLD: "never"}) {
    test.eq(run_tests(project, [@options, "-E", "binary(passing)"])?.code, 0, "the next run completes the build")?
  }?
}

test no_test_starts_after_the_build_has_failed { |ctx|
  let {project, options} = holding(ctx)?
  env ({HOLD: "never"}) {
    builds.apply(project, builds.Edit(name: "a type error", file: "cases/tests/failing.rs", old: "exit(7)", new: "exit(\"7\")"))?
    let done = run_tests(project, [@options, "--no-fail-fast", "-E", "binary(failing) | binary(custom)"])?
    test.eq(done.code, 3, done.stderr)?
    test.ok("mismatched types" in done.stderr and "the build failed" in done.stderr, done.stderr)?
    test.eq([record.id ?? "" for record in done.records if record.id != "cases::custom"], [], "tests of a program that was not built")?
    test.eq(builds.left_behind(project)?, [], "processes that outlived the run")?
  }?
}

test a_run_and_a_build_of_one_directory_take_turns { |ctx|
  let project = builds.fixture(ctx, "outcomes")?
  test.eq(run_tests(project, ["--list"])?.code, 0, "the build works")?
  let command = builds.test_command(project, ["-E", "test(outlasts)"])?
  let handle = spawn process.command_argv(command[0], command, stdin: p"/dev/null", stderr: project.base / "first")?
  for _ in range(100) {
    break when ! builds.left_behind(project)?.is_empty()
    time.sleep(50ms)
  }
  test.ok(! builds.left_behind(project)?.is_empty(), "the test runs")?
  test.eq(run_tests(project, ["--list"])?.code, 0, "the second one's exit status")?
  test.eq(builds.left_behind(project)?, [], "the first one's processes after the second one's build")?
  test.eq(wait handle?.shell_code()?, 100, "the first one's exit status")?
  let same = project.base / "same"
  let target = builds.target(project, "freight")
  same.symlink(to: target)?
  let nested = [if word == target.display() { same.display() } else { word } for word in builds.test_command(project, ["--list"])?[1..]]
  env ({FREIGHT_TESTING: target.resolve()?.display()}) {
    let inner = run.capture --text sh @nested
    test.ok(! inner.status.ok and "a test cannot build" in inner.stderr, inner.stderr)?
  }?
}

test a_run_leaves_the_jobs_of_its_shell_alone { |ctx|
  let project = builds.fixture(ctx, "outcomes")?
  test.eq(run_tests(project, ["--list"])?.code, 0, "the build works")?
  let command = builds.test_command(project, ["-E", "test(outlasts)"])?
  # The second job ends during the run and leaves a process.
  let script = "sleep 599.5 >/dev/null 2>&1 & echo $!; { sleep 1; sleep 599.75 & echo $!; } 2>/dev/null & exec \"$@\""
  let output = project.base / "jobs"
  let handle = spawn process.command_argv("sh", ["sh", "-c", script, "sh", @command], stdin: p"/dev/null", stdout: output)?
  test.eq(wait handle?.shell_code()?, 100, "the run")?
  let jobs = [line.parse_uint()? for line in output.read_text()?.lines()]
  let alive = [job for job in jobs if process.kill(job, signal: "KILL") is Ok(_)]
  test.eq(alive.len(), 2, "jobs that are still there")?
}

test a_test_that_passes_again_is_flaky { |ctx|
  let project = builds.fixture(ctx, "outcomes")?
  env ({FLAKY: project.base.display()}) {
    let done = run_tests(project, ["--profile", "ci", "-E", "binary(passing)"])?
    test.eq(done.code, 0, done.stderr)?
    test.eq([[record.outcome ?? "", f"{record.attempts ?? 0}"] for record in done.records if record.test == "flaky"], [["flaky", "2"]], "flaky")?
  }?
  let junit = (builds.target(project, "freight") / "nextest/ci/junit.xml").read_text()?
  test.ok("tests=\"5\" failures=\"0\"" in junit and "flakyFailure" in junit, junit)?
}

test a_cancelled_run_leaves_nothing { |ctx|
  let project = builds.fixture(ctx, "outcomes")?
  test.eq(run_tests(project, ["--list"])?.code, 0, "the build works")?
  for {signal, number} in [{signal: "TERM", number: 15}, {signal: "INT", number: 2}, {signal: "HUP", number: 1}, {signal: "QUIT", number: 3}] {
    let command = builds.test_command(project, ["-E", "test(outlasts) | test(leaves) | test(=panics)"])?
    let failed = builds.target(project, "freight") / ".freight/test-run/failed"
    failed.remove()?
    let handle = spawn process.command_argv(command[0], command, stdin: p"/dev/null", stderr: project.base / "cancelled")?
    var started = false
    for _ in range(100) {
      started = builds.left_behind(project)?.len() >= 2 and failed.exists()?
      break when started
      time.sleep(50ms)
    }
    test.ok(started, "the tests run")?
    process.kill(handle.pid, signal:)?
    test.eq((wait handle?).signal_number()?, number, f"{signal}: what it died of")?
    test.eq(builds.left_behind(project)?, [], f"{signal}: processes that outlived the run")?
    let again = run_tests(project, ["--failed", "--list"])?
    test.eq([record.test ?? "" for record in again.records], ["panics"], f"{signal}: what failed before")?
  }
}

test interruption_stops_a_live_test_descendant_without_remembering_success { |ctx|
  let project = builds.fixture(ctx, "outcomes")?
  builds.apply(project, builds.Edit(
    name: "a live child", file: "cases/tests/failing.rs",
    old: "fn passes() {}",
    new: r"""fn passes() {
    let _child = Command::new("sh").args(["-c", "printf '%s\\n' \"$$\" > \"$CHILD_MARK.tmp\" && mv \"$CHILD_MARK.tmp\" \"$CHILD_MARK\"; exec sleep 600"]).spawn().unwrap();
    std::thread::sleep(Duration::from_secs(600));
}""",
  ))?
  let mark = project.base / "child-pid"
  let database = builds.target(project, "freight") / ".freight/test-run/history.db"
  env ({CHILD_MARK: mark.display()}) {
    test.eq(run_tests(project, ["--list", "-E", "binary(=failing) & test(=passes)"])?.code, 0, "the selected test is listed")?
    test.ok(database.exists()?, "the test inventory is remembered")?
    let command = builds.test_command(project, ["-E", "binary(=failing) & test(=passes)"])?
    let handle = spawn process.command_argv(command[0], command, stdin: p"/dev/null", stderr: project.base / "cancelled")?
    var running = true
    defer {
      if running {
        if let Err(problem) = process.kill(handle.pid, signal: "INT") { eprint f"could not interrupt runner: {problem.message}" }
        if let Err(problem) = wait handle { eprint f"could not wait for runner: {problem.message}" }
      }
    }
    for _ in range(600) {
      break when mark.exists()
      time.sleep(50ms)
    }
    assert mark.exists()?, "the test descendant reported its PID"
    let child = mark.read_text()?.trim() as UInt
    assert child > 1, "the test descendant reported a valid PID"
    assert (p"/proc" / f"{child}").exists()?, "the test descendant started before interruption"
    process.kill(handle.pid, signal: "INT")
    let status = wait handle?
    running = false
    test.eq(status.signal_number()?, 2, "the run reports interruption")?
    for _ in range(100) {
      break unless (p"/proc" / f"{child}").exists()?
      time.sleep(50ms)
    }
    test.ok(! (p"/proc" / f"{child}").exists()?, "the test descendant ended")?
    with db = sqlite.open(database, mode: .ReadOnly)? {
      test.eq(sqlite.rows(db, "SELECT test FROM time")?.require(List[Remembered])?, [], "no completed test was remembered")?
    }?
  }?
}

test settings_that_are_not_understood_are_errors { |ctx|
  let root = test.temp_dir(ctx, name: "settings")?
  (root / ".config").mkdir()?
  let cases = [
    {text: "[profile.default]\nslow-timeout = { period = \"60s\", grace-period = \"1s\" }\n", message: "grace-period"},
    {text: "[profile.default]\nleak-timeout = \"1s\"\n", message: "leak-timeout"},
    {text: "[test-groups]\none = { max-threads = 1 }\n", message: "test-groups"},
  ]
  for {text, message} in cases {
    (root / ".config/nextest.toml").write(text)
    if let Err(problem) = nextest.profile(root, "default") {
      test.ok(message in problem.message, problem.message)?
    } else {
      test.fail(f"{message} is accepted")?
    }
  }
  for text in ["test(", "test(a) test(b)", "kind(lib)", "test(#a*)", "nothing()", "test(/a/i)", "test(a, b)", "test(=a\\)", "package(=)"] {
    test.ok(filterset.parse(text) is Err(_), f"{text} is an error")?
  }
}
