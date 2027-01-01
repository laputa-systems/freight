use beside
use discovery
use filterset
use graph
use history
use jobserver
use nextest
use running
use selecting

const FIRST = r"""#!/bin/sh
set -eu
printf 'started\n' > "$ROOT/started"
# EOF releases the test. In the early case the builder holds this FIFO until exit.
cat "$ROOT/release" > /dev/null
test ! -e "$ROOT/listed"
: > "$ROOT/ended"
"""

const LISTED = r"""#!/bin/sh
set -eu
case " $* " in
  *" --list "*)
    if test ! -e "$ROOT/ended"; then
      : > "$ROOT/premature"
      exit 1
    fi
    : > "$ROOT/listed"
    case " $* " in
      *" --ignored "*)
        if test "$FINISH_EARLY" = 0; then timeout 30 sh -c 'printf "listed\n" > "$ROOT/listed_fifo"'; fi
        exit 0 ;;
    esac
    printf 'new_case: test\n' ;;
esac
"""

const BUILD = r"""#!/bin/sh
set -eu
read -r started < "$ROOT/started"
test "$started" = started
printf 'ready\n' > "$ROOT/finished"
exec 3> "$ROOT/release"
if test "$FINISH_EARLY" = 1; then exit 0; fi
exec 3>&-
read -r listed < "$ROOT/listed_fifo"
test "$listed" = listed
"""

proc probe(ctx: TestContext, finish_early: Bool) -> Result[Unit, Error] {
  let root = test.temp_dir(ctx)?
  let watchdog = f"{process.which("timeout")?}"
  let first = root / "first"
  let listing = root / "listing"
  let builder = root / "builder"
  let finished = root / "finished"
  let output = root / "output"
  first.write(FIRST, mode: 0o755)
  listing.write(LISTED, mode: 0o755)
  builder.write(BUILD, mode: 0o755)
  finished.write("")
  output.mkdir()
  fs.mkfifo(root / "started", 0o600)?
  fs.mkfifo(root / "release", 0o600)?
  fs.mkfifo(root / "listed_fifo", 0o600)?
  let pool = root / "pool"
  jobserver.create(pool, 1)?
  let process = spawn process.command_argv(watchdog, [watchdog, "30", builder.display()], env: {ROOT: root.display(), FINISH_EARLY: if finish_early { "1" } else { "0" }})?
  let program = graph.TestProgram(package: "sample", kind: "test", target: "later", executable: listing.display(), arguments: [], runner: [], cwd: root.display(), env: {ROOT: root.display(), FINISH_EARLY: if finish_early { "1" } else { "0" }}, defaults: {}, scripts: [], searched: [], root: root.display(), library_dirs: [], scratch: "", own_main: true, needs: ["ready"], reach: [])
  let build = beside.Build(handle: process, finished:, pool:, waiting: [program])
  let initial = discovery.Program(id: "initial", package: "initial", binary: "initial", selection: [], command: [watchdog, "30", first.display()], cwd: root, env: {ROOT: bytes.from_text(root.display())}, own_main: false)
  let found = discovery.Found(selection: {programs: [initial], tests: [{program: 0, name: "first", ignored: false}], skipped: 0}, new: {})
  let wanted = selecting.Wanted(filter: filterset.parse("all()")?, names: [], ignored: .Skip, only_failed: false, shard: null, failed: [], remembered: history.History(listings: {}, times: {}), ambient: {}, jobs: 4)
  let limits = running.Limits(profile: nextest.profile(root, "default")?, threads: 1, outputs: output, failed: root / "failed", form: .Json, common: [])
  let outcome = running.carry_out(found, [0], wanted, limits, build)?
  test.ok(outcome.built, "build completes")?
  test.eq(outcome.results.len(), 2, "both tests run")?
  test.ok([result for result in outcome.results if ! result.passed].is_empty(), "no discovery runs while the token is held")?
  test.ok((root / "ended").exists()?, "the first test reached its end marker")?
  test.ok((root / "listed").exists()?, "the ready program was listed")?
  test.ok(! (root / "premature").exists()?, "listing before the end marker was rejected")?
}

test discovery_batch_respects_capacity { |_ctx|
  test.eq(running.available(3, true, 0, 4, 0), 0, "no held token during the build")?
  test.eq(running.available(3, true, 2, 4, 2), 0, "all held tokens in use")?
  test.eq(running.available(3, false, 0, 2, 2), 0, "all threads in use after the build")?
  test.eq(running.available(1, true, 4, 4, 1), 1, "pending programs cap the batch")?
  let first = running.available(7, true, 3, 8, 1)
  test.eq(first, 2, "free held tokens cap the first batch")?
  let second = running.available(7 - first, true, 3, 8, 1)
  test.eq(second, 2, "remaining programs get the next fair batch")?
  let third = running.available(7 - first - second, true, 3, 8, 1)
  test.eq(third, 2, "further batches keep making progress")?
  test.eq(running.available(7 - first - second - third, false, 0, 3, 1), 1, "last pending program is not padded")?
  test.eq(running.available(7, false, 0, 3, 1), 2, "thread limit caps the batch after the build")?
  test.eq(running.available(0, false, 0, 3, 1), 0, "no pending programs")?
}

test discovery_waits_for_the_running_test_token { |ctx| probe(ctx, false)? }
test discovery_waits_for_a_thread_after_the_build { |ctx| probe(ctx, true)? }
