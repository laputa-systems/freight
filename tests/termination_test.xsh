use builds
use recording

# Signals do not end it, and it outlives the program that starts it.
const STUBBORN = r"""#!/bin/sh
trap '' TERM INT HUP
test $# -gt 0 || { "$0" child & }
touch "$ROOT/stuck"
while :; do sleep 1; done
"""

const WRAPPER = r"""#!/bin/sh
set -eu
case " $* " in
  *" --crate-name numbers "*)
    case "$STUCK" in
      early) exec "$ROOT/stubborn" ;;
      late)
        dd if="${CARGO_MAKEFLAGS##*fifo:}" bs=1 count=2 of=/dev/null 2>/dev/null
        "$@"
        exec "$ROOT/stubborn" ;;
      failed)
        "$ROOT/stubborn" child &
        while ! test -e "$ROOT/stuck"; do sleep 0.1; done
        exit 1 ;;
    esac ;;
esac
exec "$@"
"""

const STOP_IN_SCRIPT = """
    if std::env::var_os("STUCK").is_some() {
        let stubborn = std::path::Path::new(&std::env::var_os("ROOT").unwrap()).join("stubborn");
        std::process::Command::new(stubborn).status().unwrap();
    }
"""

type Case = {fixture: Str, stuck: Str, waiting: List[Str]}

# What runs when the build is ended: `waiting` names a program argument that must be there.
const CASES = [
  {fixture: "members", stuck: "early", waiting: ["stubborn child", "stamp.early"]},
  {fixture: "members", stuck: "late", waiting: ["stubborn child", "/.freight/jobserver"]},
  {fixture: "script", stuck: "script", waiting: ["stubborn child"]},
]

proc left(project: builds.Project) -> Result[List[Str], Error] {
  let base = project.base.display()
  [f"{row.pid} {row.argv}" for row in process.list()? if base in row.argv]
}

proc waits_for(project: builds.Project, wanted: List[Str]) -> Result[Unit, Error] {
  for _ in range(300) {
    let running = left(project)?
    let missing = [word for word in wanted if true not in [word in line for line in running]]
    return Ok() when missing.is_empty()

    time.sleep(100ms)?
  }
  test.fail(f"the build never runs {wanted.join(" and ")}")?
}

proc prepared(ctx: TestContext, fixture: Str) -> Result[builds.Project, Error] {
  let project = builds.fixture(ctx, fixture)?
  if fixture == "script" {
    (project.root / "app/build.rs").write((project.root / "app/build.rs").read_text()?.replace("fn main() {", with: "fn main() {" + STOP_IN_SCRIPT))
  }
  (project.root / "stubborn").write(STUBBORN, mode: 0o755)
  (project.root / "wrapper").write(WRAPPER, mode: 0o755)
  builds.capture(project, [])?
  project
}

proc completes(project: builds.Project, label: Str) -> Result[Unit, Error] {
  let pair = builds.both(project, [])?
  let theirs = builds.target(project, "cargo") / "release/app"
  let ours = builds.target(project, "freight") / "release/app"
  let expected = run.text $theirs
  let actual = run.text $ours
  test.eq(actual, expected, label)?
  test.eq(recording.units_run(builds.freight(project)?), [], f"{label}: units that run again")?
}

proc ends(ctx: TestContext, case: Case, signal: Str, code: Int) -> Result[Unit, Error] {
  let label = f"{case.stuck}, {signal}"
  let project = prepared(ctx, case.fixture)?
  let command = builds.freight_command(project, ["--jobs", "3", "--wrapper", (project.root / "wrapper").display()])?
  env ({ROOT: project.root.display(), STUCK: case.stuck}) {
    let build = spawn process.command_argv(command[0], command)?
    waits_for(project, case.waiting)?
    process.kill(build.pid, signal:)?
    let ended = process.wait_timeout([build], 30s)?
    test.ok(ended != null, f"{label}: the build ends")?
    test.eq(if ended == null { 0 } else { ended.status.shell_code()? }, code, f"{label}: the exit status")?
  }?
  test.eq(left(project)?, [], f"{label}: programs that are left")?
  completes(project, label)?
}

test term_ends_every_program_of_a_build { |ctx|
  for case in CASES {
    ends(ctx, case, "TERM", 143)?
  }
}

test int_ends_every_program_of_a_build { |ctx|
  for case in CASES {
    ends(ctx, case, "INT", 130)?
  }
}

test hup_ends_every_program_of_a_build { |ctx|
  for case in CASES {
    ends(ctx, case, "HUP", 129)?
  }
}

test a_failed_build_leaves_no_program { |ctx|
  let project = prepared(ctx, "members")?
  let command = builds.freight_command(project, ["--jobs", "3", "--wrapper", (project.root / "wrapper").display()])?
  env ({ROOT: project.root.display(), STUCK: "failed"}) {
    test.ok(! process.run(process.command_argv(command[0], command))?.ok, "the build fails")?
  }?
  test.eq(left(project)?, [], "programs that are left")?
  completes(project, "after the failure")?
}
