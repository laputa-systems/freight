##! Builds and runs a workspace's tests without Cargo and nextest.
use affected
use beside
use discovery
use doctests
use filterset
use history
use kept
use nextest
use planner
use replay
use report
use running
use selecting
use test_arguments
use tests as test_programs
use workspace_build

# The exit statuses of nextest.
const TESTS_FAILED = 100
const NO_TESTS = 4
# As when XSH stops at an error.
const BUILD_FAILED = 3
# As every command says that it was called wrongly.
const REFUSED = 2

const USAGE = """
  usage: freight test [ARGUMENT...] [NAME...]

  Builds the tests of the workspace in the current directory and runs each in a process of its own.

    -p PKG, --workspace, --lib, --bins, --tests, --test NAME, --bin NAME   build and run these only
    NAME                              run tests whose name contains it
    -E FILTER                         run what package(), binary() and test() take
    --failed                          run what failed last time
    --doc                             run the examples in the documentation of the libraries instead
    --affected [--base REV]           run what the changes since REV can reach, by default since origin/HEAD
    --run-ignored only|all            run ignored tests
    --partition slice:INDEX/COUNT     run one of several shards
    --release, --cargo-profile NAME   build with another of Cargo's profiles
    -Z build-std[=CRATES] [-Z build-std-features=FEATURES]   build the standard library too, with --target
    --profile NAME, --retries N, --test-threads N, --no-fail-fast, --failure-output WHEN   as in nextest
    --stress N                        run the selection N times
    --memory-mib TOTAL --job-memory-mib RESERVATION   cap build and test concurrency by reserved MiB per job
    --list, --no-run                  list the tests, or only build them
    --format json                     print one JSON object for each test
    --project DIR, --toolchain DIR, --target-dir DIR, --wrapper PROGRAM, --build-jobs N   build with these

  Ctrl-C kills the running tests. Except with --doc, it keeps the record for --failed.
  Memory reservations bound scheduling; run under agent-admit for a hard memory limit.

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
  eprint f"freight test: cancelled by SIG{signal}. Except with --doc, --failed now runs what has failed so far."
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

# Leaves out of a build what no change can reach, if the caller wants that.
proc affected_by_changes(
  build: workspace_build.Prepared, project: Path, request: test_arguments.Request,
) -> Result[workspace_build.Prepared, Error] {
  return Ok(build) unless request.affected

  let {programs, base, everything} = affected.programs(project, request.base, kept.plan(build.kept))?
  let why = if everything == null { "" } else { f", because {everything}" }
  eprint f"affected since {base[0..12]}: {programs.len()} of {build.kept.programs.len()} test programs{why}"
  workspace_build.narrowed(build, programs)?
}

proc list(selection: discovery.Selection, form: running.Form) -> Result[Unit, Error] {
  for test in selection.tests {
    let id = selection.programs[test.program].id
    if form == .Json { print (json.encode({kind: "listed", id: id, test: test.name})?) } else { print f"{id} {test.name}" }
  }
}

# Do what `cargo test --doc` does with a build of the libraries.
proc test_examples(
  build: workspace_build.Prepared, request: test_arguments.Request, profile: nextest.Profile, threads: Int, target: Path, state: Path,
) -> Result[Bool, Error] {
  let ambient = replay.testing_env(target)?
  let outputs = fresh(state / "output")?
  let started = time.monotonic()?
  let {selection, results} = doctests.carry_out(
    [discovery.program(program, ambient) for program in test_programs.executables(build.kept.programs)?],
    doctests.Limits(
      names: request.names, ignored: request.ignored, list: request.list, threads:, profile:, outputs:, form: request.form,
      common: request.common,
    ),
  )?
  if request.list {
    list(selection, request.form)?
    return Ok(true)
  }
  let totals = report.Totals(results:, skipped: selection.skipped, unstarted: 0, nanoseconds: time.monotonic()? - started)
  if request.form == .Json { report.summarize_json(totals)? } else { report.summarize(selection, totals, profile, request.common)? }
  Ok(false not in [result.passed for result in results])
}

proc fresh(outputs: Path) -> Result[Path, Error] {
  outputs.remove()?
  outputs.mkdir()?
  outputs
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
  let jobs = test_arguments.cap(request, request.jobs ?? cpus)
  let quiet = workspace_build.Mode(plan: false, report_units: false, quiet: true)
  let planned = workspace_build.prepare(
    workspace_build.Build(
      toolchain:, project:, target_dir: target, jobs:, wrapper: request.wrapper, crates: request.crates, tests: true,
      arguments: request.build,
    ),
    true,
  )?
  let whole_build = if request.doc { workspace_build.for_examples(planned) } else { planned }
  let known = [
    filterset.Subject(package: program.package, binary: program.target, test: "") for program in whole_build.kept.programs
  ]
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
  let found = affected_by_changes(whole_build, project, request)
  if let Err(problem) = found {
    refuse(problem.message) when problem is affected.AffectedError.NoBase
  }
  let build = found?
  let programs = build.kept.programs
  return when programs.is_empty() and request.affected
  if request.no_run {
    workspace_build.complete(build, jobs, quiet)?
    for {executable} in programs {
      print (executable)
    }
    return
  }

  # From here on what a program leaves behind comes back to this process, and nothing stays when it ends.
  unix.pid1_setup([], subreaper: system.uname()?.sysname == "Linux", allow_non_pid1: true)?
  defer { clean_up() }
  let threads = test_arguments.cap(request, request.threads ?? profile.threads ?? cpus)
  let state = path.absolute(target)? / ".freight/test-run"
  state.mkdir(parents: true)?
  if request.doc {
    workspace_build.complete(build, jobs, quiet)?
    exit TESTS_FAILED unless test_examples(build, request, profile, threads, target, state)?
    return
  }
  let remembered = history.load(state / "history.db")
  let wanted = selecting.Wanted(
    filter: if let extra = asked { filterset.all_of([standing, extra]) } else { standing }, names: request.names,
    ignored: request.ignored, only_failed: request.only_failed, shard: request.shard, failed: failures(state / "failed")?, remembered:,
    ambient: replay.testing_env(target)?, jobs: threads,
  )
  # Only the whole list says which tests a shard has and what another round repeats.
  let whole = request.list or request.shard != null or request.rounds > 1
  let changed = workspace_build.out_of_date(build)?
  workspace_build.complete(build, jobs, quiet)? when changed and whole
  let running_build: beside.Build? = if changed and ! whole { beside.start(build, jobs)? } else { null }
  let first = selecting.choose(if running_build == null { programs } else { [] }, wanted)?
  remember(state / "history.db", history.History(listings: first.new, times: {}))
  if request.list {
    list(first.selection, request.form)?
    return
  }

  let outputs = fresh(state / "output")?
  let started = time.monotonic()?
  let count = first.selection.tests.len()
  let order = selecting.ordered(first, [index for index in range(count)], wanted)
  let repeated = [test for _ in range(request.rounds) for test in first.selection.tests]
  let {selection, new, results, built} = running.carry_out(
    {...first, selection: {...first.selection, tests: repeated}}, [round * count + index for round in range(request.rounds) for index in order], wanted,
    running.Limits(profile:, threads:, outputs:, failed: state / "failed", form: request.form, common: request.common),
    running_build,
  )?
  let nanoseconds = time.monotonic()? - started
  if built and selection.tests.is_empty() {
    eprint "no tests to run"
    exit NO_TESTS
  }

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
    history.History(listings: new, times: {[report.name(selection, result.index)]: result.nanoseconds for result in results}),
  )
  exit TESTS_FAILED when built and ! failed.is_empty()
  if ! built {
    eprint "freight test: the build failed"
    exit BUILD_FAILED
  }
}
