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
: > "$ROOT/started"
i=0
while test ! -e "$ROOT/ready"; do
  i=$((i + 1)); test "$i" -lt 100 || exit 2
  sleep 0.05
done
i=0
while test "$i" -lt 20; do
  test ! -e "$ROOT/listed" || exit 1
  i=$((i + 1))
  sleep 0.05
done
"""

const LISTED = r"""#!/bin/sh
set -eu
case " $* " in
  *" --list "*)
    : > "$ROOT/listed"
    case " $* " in *" --ignored "*) exit 0 ;; esac
    printf 'new_case: test\n' ;;
esac
"""

const BUILD = r"""#!/bin/sh
set -eu
i=0
while test ! -e "$ROOT/started"; do
  i=$((i + 1)); test "$i" -lt 100 || exit 2
  sleep 0.05
done
printf 'ready\n' > "$ROOT/finished"
: > "$ROOT/ready"
test "${FINISH_EARLY:-0}" = 0 || exit 0
i=0
while test ! -e "$ROOT/listed"; do
  i=$((i + 1)); test "$i" -lt 100 || exit 3
  sleep 0.05
done
"""

proc probe(ctx: TestContext, finish_early: Bool) -> Result[Unit, Error] {
  let root = test.temp_dir(ctx)?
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
  let pool = root / "pool"
  jobserver.create(pool, 1)?
  let process = spawn process.command_argv(builder.display(), [builder.display()], env: {ROOT: root.display(), FINISH_EARLY: if finish_early { "1" } else { "0" }})?
  let program = graph.TestProgram(package: "sample", kind: "test", target: "later", executable: listing.display(), arguments: [], runner: [], cwd: root.display(), env: {ROOT: root.display()}, defaults: {}, scripts: [], searched: [], root: root.display(), library_dirs: [], scratch: "", own_main: true, needs: ["ready"], reach: [])
  let build = beside.Build(handle: process, finished:, pool:, waiting: [program])
  let initial = discovery.Program(id: "initial", package: "initial", binary: "initial", selection: [], command: [first.display()], cwd: root, env: {ROOT: bytes.from_text(root.display())}, own_main: false)
  let found = discovery.Found(selection: {programs: [initial], tests: [{program: 0, name: "first", ignored: false}], skipped: 0}, new: {})
  let wanted = selecting.Wanted(filter: filterset.parse("all()")?, names: [], ignored: .Skip, only_failed: false, shard: null, failed: [], remembered: history.History(listings: {}, times: {}), ambient: {}, jobs: 4)
  let limits = running.Limits(profile: nextest.profile(root, "default")?, threads: 1, outputs: output, failed: root / "failed", form: .Json, common: [])
  let outcome = running.carry_out(found, [0], wanted, limits, build)?
  test.ok(outcome.built, "build completes")?
  test.eq(outcome.results.len(), 2, "both tests run")?
  test.ok([result for result in outcome.results if ! result.passed].is_empty(), "no discovery runs while the token is held")?
  test.ok((root / "listed").exists()?, "the ready program was listed")?
}

test discovery_waits_for_the_running_test_token { |ctx| probe(ctx, false)? }
test discovery_waits_for_a_thread_after_the_build { |ctx| probe(ctx, true)? }
