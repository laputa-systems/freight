##! Builds and runs a workspace's tests without Cargo and nextest.
use discovery
use filterset
use history
use nextest
use planner
use replay
use report
use running
use test_arguments
use tests as test_programs
use workspace_build

# The exit statuses of nextest.
const TESTS_FAILED = 100
const NO_TESTS = 4
# As every command says that it was called wrongly.
const REFUSED = 2

const USAGE = """
  usage: freight test [ARGUMENT...] [NAME...]

  Builds the tests of the workspace in the current directory and runs each in a process of its own.

    -p PKG, --workspace, --lib, --bins, --tests, --test NAME, --bin NAME   build and run these only
    NAME                              run tests whose name contains it
    -E FILTER                         run what package(), binary() and test() take
    --failed                          run what failed last time
    --run-ignored only|all            run ignored tests
    --partition slice:INDEX/COUNT     run one of several shards
    --release, --cargo-profile NAME   build with another of Cargo's profiles
    --profile NAME, --retries N, --test-threads N, --no-fail-fast, --failure-output WHEN   as in nextest
    --stress N                        run the selection N times
    --list, --no-run                  list the tests, or only build them
    --format json                     print one JSON object for each test
    --project DIR, --toolchain DIR, --target-dir DIR, --wrapper PROGRAM, --build-jobs N   build with these

  Ctrl-C kills the running tests and keeps the record for --failed.

  example: freight test -p my-crate -E 'test(parses)' --no-fail-fast
  """

# What ran before this program took over its process, such as a job of the shell that started it.
let BEFORE = running.children()?

# Kill what the tests started. The run has its result already, so a failure is only reported.
proc clean_up() [process, time, io, error] {
  if let Err(problem) = running.stop_all(BEFORE) {
    eprint f"freight test: could not look for what the tests left running: {problem.message}"
  }
}

# Die by the signal itself, so that a caller sees a cancelled run and not a failed one.
proc cancel(signal: Str) [process, time, io, error] {
  eprint f"freight test: cancelled by SIG{signal}. Run again with --failed for what has failed so far."
  clean_up()
  process.set_signal_action(signal, "default")?
  process.kill(process.current_pid()?, signal:)?
}

on HUP [process, time, io, error] { cancel("HUP") }

on INT [process, time, io, error] { cancel("INT") }

on QUIT [process, time, io, error] { cancel("QUIT") }

on TERM [process, time, io, error] { cancel("TERM") }

proc toolchain_of(project: Path) -> Result[Path, Error] {
  cd (project) {
    let sysroot = run.text rustc --print sysroot
    Path(sysroot.trim())
  }?
}

proc threads_of() -> Result[Int, Error] {
  let count = if system.uname()?.sysname == "Linux" { run.text nproc } else { run.text getconf _NPROCESSORS_ONLN }
  count.trim().parse_uint()?
}

# The names of the tests that failed and have not passed since.
proc failures(file: Path) -> Result[List[Str], Error] {
  if ! file.exists()? {
    return Ok([])
  }
  [name for name in set.from(file.read_text()?.lines())] |> sort
}

# What a run remembers only makes the next one faster, so not being able to is no failure.
proc remember(file: Path, news: history.History) {
  if let Err(problem) = history.store(file, news) {
    eprint f"freight test: cannot write {file}: {problem.message}"
  }
}

# Every wanted test in every round, and of these only the shard's.
pure narrowed(found: discovery.Selection, request: test_arguments.Request, before: List[Str]) -> discovery.Selection {
  var tests: List[discovery.Test] = []
  for index in range(found.tests.len()) {
    continue when request.only_failed and report.name(found, index) not in before
    if let shard = request.shard {
      continue when index % shard.count != shard.index - 1
    }
    tests += [found.tests[index]]
  }
  {...found, tests: tests, skipped: found.skipped + found.tests.len() - tests.len()}
}

# Longer than any test, in nanoseconds.
const FOREVER = 1000000000000000

# The soonest news first: tests that failed last time, then those of programs that changed, then the longest, so that none of these is left over at the end. A test without a time can be long.
pure sorted_by_history(
  selection: discovery.Selection, before: List[Str], changed: Map[history.Listing], times: Map[Int],
) -> discovery.Selection {
  let ranked = range(selection.tests.len()) |> sort-by { |index|
    let name = report.name(selection, index)
    let rank = if name in before { 0 } else if selection.programs[selection.tests[index].program].id in changed { 1 } else { 2 }
    rank * 2 * FOREVER - (times.get(name) ?? FOREVER)
  }
  {...selection, tests: [selection.tests[index] for index in ranked]}
}

type Ready = {request: test_arguments.Request, project: Path, profile: nextest.Profile, standing: filterset.Filter, asked: filterset.Filter?}

# What the arguments and the settings come to. An error here is the caller's.
proc prepared(words: List[Str]) -> Result[Ready, Error] {
  let request = test_arguments.parse(words)?
  let _ = planner.arguments(request.build, true)?
  let project = path.absolute(Path(if request.project == "" { "." } else { request.project }))?
  let settings = nextest.profile(project, request.profile)?
  let profile = {
    ...settings, retries: request.retries ?? settings.retries, fail_fast: request.fail_fast ?? settings.fail_fast,
    failure_output: request.failure_output ?? settings.failure_output,
  }
  let asked: filterset.Filter? = if request.filters.is_empty() {
    null
  } else {
    filterset.either([filterset.parse(text)? for text in request.filters])
  }
  Ready(request:, project:, profile:, standing: filterset.parse(profile.filter)?, asked:)
}

proc refuse(why: Str) {
  eprint f"freight test: {why}\nSee freight test --help."
  exit REFUSED
}

## Do what `cargo nextest run` does for the workspace in the current directory or in `--project`. The [README](../README.md) lists the arguments.
proc main(...argv: List[Str]) {
  if "--help" in argv or "-h" in argv {
    print (USAGE)
    return
  }
  let ready = prepared(argv)
  if let Err(problem) = ready {
    refuse(problem.message)
  }
  let {request, project, profile, standing, asked} = ready?
  let target = Path(
    if request.target_dir != "" { request.target_dir } else { e"CARGO_TARGET_DIR" ?? (project / "target").display() },
  )
  let toolchain = if request.toolchain == "" { toolchain_of(project)? } else { Path(request.toolchain) }
  let cpus = threads_of()?
  # Held until the tests have ended: another build would replace the programs.
  let _lock = fs.lock(replay.lock_file(target)?)?
  let built = workspace_build.carry_out(
    workspace_build.Build(
      toolchain:, project:, target_dir: target, jobs: request.jobs ?? cpus, wrapper: request.wrapper, crates: request.crates,
      tests: true, arguments: request.build,
    ),
    workspace_build.Mode(plan: false, report_units: false, quiet: true),
  )?
  let programs = test_programs.executables(built)?
  if request.no_run {
    for {command} in programs {
      print (command[command.len() - 1])
    }
    return
  }

  let ambient = replay.testing_env(target)?
  let threads = request.threads ?? profile.threads ?? cpus
  let state = path.absolute(target)? / ".freight/test-run"
  state.mkdir(parents: true)?
  let before = failures(state / "failed")?
  let known = [filterset.Subject(package: program.package, binary: program.target, test: "") for program in programs]
  if let filter = asked {
    if let nothing = filterset.unmatched(filter, known) {
      refuse(f"no test program of this build matches {nothing}")
    }
  }
  if test_arguments.whole_workspace(request) {
    if let nothing = filterset.unmatched(standing, known) {
      refuse(f"no test program of the workspace matches {nothing}, which the profile's default-filter names")
    }
  }
  # From here on what a program leaves behind comes back to this process, and nothing stays when it ends.
  unix.pid1_setup([], subreaper: system.uname()?.sysname == "Linux", allow_non_pid1: true)?
  defer { clean_up() }
  let filter = if let extra = asked { filterset.all_of([standing, extra]) } else { standing }
  let remembered = history.load(state / "history.db")
  let found = discovery.select(
    [discovery.program(program, ambient) for program in programs], filter, request.names, request.ignored, threads,
    remembered.listings,
  )?
  remember(state / "history.db", history.History(listings: found.new, times: {}))
  let once = narrowed(found.selection, request, before)
  if request.list {
    for index in range(once.tests.len()) {
      let test = once.tests[index]
      let id = once.programs[test.program].id
      if request.form == .Json { print (json.encode({kind: "listed", id: id, test: test.name})?) } else { print f"{id} {test.name}" }
    }
    return
  }
  if once.tests.is_empty() {
    eprint "no tests to run"
    exit NO_TESTS
  }
  let round = sorted_by_history(once, before, found.new, remembered.times)
  let selection = {...round, tests: [test for _ in range(request.rounds) for test in round.tests]}

  let outputs = state / "output"
  outputs.remove()?
  outputs.mkdir()?
  let started = time.monotonic()?
  let results = running.carry_out(
    selection, running.Limits(profile:, threads:, outputs:, failed: state / "failed", form: request.form, common: request.common),
  )?
  let nanoseconds = time.monotonic()? - started

  let totals = report.Totals(
    results:, skipped: selection.skipped, unstarted: selection.tests.len() - results.len(), nanoseconds:,
  )
  if request.form == .Json { report.summarize_json(totals)? } else { report.summarize(selection, totals, profile, request.common)? }
  if let junit = profile.junit {
    report.junit(selection, totals, target / "nextest" / request.profile / junit)?
  }
  let passed = [report.name(selection, result.index) for result in results if result.passed]
  let failed = set.from([report.name(selection, result.index) for result in results if ! result.passed])
  # Also what failed only once, when the run ended before its next attempt.
  let recorded = failures(state / "failed")?
  let after = [failure for failure in set.from([@recorded, @[name for name in failed]]) if failure in failed or failure not in passed] |> sort
  if after != recorded {
    (state / "failed").write_atomic([f"{name}\n" for name in after].join(""))?
  }
  remember(
    state / "history.db",
    history.History(listings: {}, times: {[report.name(selection, result.index)]: result.nanoseconds for result in results}),
  )
  exit TESTS_FAILED when ! failed.is_empty()
}
