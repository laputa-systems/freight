use builds
use recording

const INTERRUPT = r"""setsid "$@" & pid=$!; sleep "$DELAY"; kill -s "$SIGNAL" -- "-$pid" 2>/dev/null; wait "$pid" || echo "$SIGNAL" >> "$LOG" """

const EDITING_WRAPPER = r"""#!/bin/sh
set -eu
"$@"
test -e "$ROOT/edit" || exit 0
case " $* " in *" --crate-name numbers "*) ;; *) exit 0 ;; esac
rm "$ROOT/edit"
echo 'pub fn add(left: u32, right: u32) -> u32 { left + right + 1000 }' > "$ROOT/numbers/src/lib.rs"
while test $# -gt 0; do
  if test "$1" = --out-dir; then touch "$2"/*; fi
  shift
done
"""

proc app(project: builds.Project, tool: Str) -> Result[Str, Error] {
  let program = builds.target(project, tool) / "release/app"
  run.text $program
}

proc completes(project: builds.Project, label: Str) -> Result[Unit, Error] {
  let pair = builds.both(project, [])?
  test.eq(app(project, "freight")?, app(project, "cargo")?, label)?
  test.eq(recording.units_run(builds.freight(project)?), [], f"{label}: units that run again")?
}

test interrupted_builds_are_completed { |ctx|
  let project = builds.fixture(ctx, "members")?
  builds.capture(project, [])?
  let source = project.root / "numbers/src/lib.rs"
  let original = source.read_text()?
  var step = 0
  let log = project.base / "interrupted"
  for {signal, delay} in [{signal: "KILL", delay: "0.2"}, {signal: "TERM", delay: "0.3"}, {signal: "KILL", delay: "0.6"}] {
    step += 1
    source.write(original.replace("left + right", with: f"left + right + {step}"))
    env ({SIGNAL: signal, DELAY: delay, LOG: log.display()}) {
      let command = ["sh", "-c", INTERRUPT, "sh", @builds.freight_command(project)?]
      let _ = process.run(process.command_argv("sh", command))?
    }?
    completes(project, f"{signal} after {delay} s")?
  }
  test.ok(log.exists()?, "at least one build is interrupted")?
}

test an_edit_during_a_compile_is_built_next_time { |ctx|
  let project = builds.fixture(ctx, "members")?
  builds.capture(project, [])?
  let wrapper = project.base / "wrapper.sh"
  wrapper.write(EDITING_WRAPPER, mode: 0o755)
  (project.root / "edit").write("")
  let command = builds.freight_command(project, ["--wrapper", wrapper.display()])?
  for {expected, label} in [{expected: "hello app 2 5", label: "before the edit"}, {expected: "hello app 1002 1005", label: "after it"}] {
    env ({ROOT: project.root.display()}) {
      test.ok(process.run(process.command_argv(command[0], command))?.ok, label)?
    }?
    test.eq(app(project, "freight")?.trim(), expected, label)?
  }
}

const KILLED_WRAPPER = r"""#!/bin/sh
set -eu
pool=${CARGO_MAKEFLAGS##*fifo:}
case " $* " in
  *" --crate-name numbers "*)
    test -e "$ROOT/kill" || exec "$@"
    dd if="$pool" bs=1 count=3 of="$ROOT/held" 2>/dev/null
    rm "$ROOT/kill"
    test "$VICTIM" = compiler || kill -s KILL "$PPID"
    kill -s KILL $$ ;;
  *" --crate-name greeting "*)
    timeout 1 dd if="$pool" bs=1 count=9 of="$ROOT/free" 2>/dev/null || true
    cat "$ROOT/free" >"$pool" ;;
esac
exec "$@"
"""

test a_killed_compiler_does_not_take_tokens_from_the_next_build { |ctx|
  let project = builds.fixture(ctx, "members")?
  builds.capture(project, [])?
  let wrapper = project.base / "wrapper.sh"
  wrapper.write(KILLED_WRAPPER, mode: 0o755)
  let command = ["timeout", "60", @builds.freight_command(project, ["--wrapper", wrapper.display()])?]
  for victim in ["compiler", "compiler and launcher"] {
    let _ = builds.target(project, "freight").remove()?
    (project.root / "kill").write("")
    env ({ROOT: project.root.display(), VICTIM: victim}) {
      let killed = process.run(process.command_argv("timeout", command))?
      test.ok(! killed.ok and killed.shell_code()? != 124, f"{victim}: the build fails without waiting")?
      test.eq((project.root / "held").read_text()?, "+++", f"{victim}: tokens that are never returned")?
      test.ok(process.run(process.command_argv("timeout", command))?.ok, f"{victim}: the next build")?
      test.eq((project.root / "free").read_text()?, "+++", f"{victim}: tokens beside the task's own")?
    }?
  }
}

test a_build_waits_for_another_build_of_the_same_directory { |ctx|
  let project = builds.fixture(ctx, "plain")?
  builds.capture(project, [])?
  let state = builds.target(project, "freight") / ".freight"
  state.mkdir(parents: true)?
  let command = ["timeout", "3", @builds.freight_command(project)?]
  let lock = fs.lock(state / "lock")?
  test.ok(! process.run(process.command_argv("timeout", command))?.ok, "the build is still waiting")?
  test.ok(! (builds.target(project, "freight") / "release/build").exists()?, "nothing runs while another build does")?
  fs.unlock(lock)?
  test.eq(builds.freight(project)?.exit_code, 0)?
}

test a_changed_manifest_needs_a_new_capture { |ctx|
  let project = builds.fixture(ctx, "members")?
  builds.capture(project, [])?
  test.eq(builds.freight(project)?.exit_code, 0)?
  for file in ["app/Cargo.toml", "Cargo.lock", ".cargo/config.toml", "../.cargo/config.toml"] {
    let changed = project.root / file
    let before = changed.read_text() ?? ""
    changed.parent().mkdir(parents: true)?
    changed.write(before + "\n")
    test.ok(builds.freight(project)?.exit_code != 0, file)?
    builds.capture(project, [])?
    test.eq(builds.freight(project)?.exit_code, 0, file)?
  }
}
