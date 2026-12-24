use builds

# The compile of `numbers` ends only after its dependent has started, or fails after ten seconds.
const WAITING_WRAPPER = r"""#!/bin/sh
set -eu
case " $* " in
  *" --crate-name greeting "*) echo started > "$ROOT/started" ;;
  *" --crate-name numbers "*)
    "$@"
    tries=0
    until test -e "$ROOT/started"; do
      tries=$((tries + 1))
      test "$tries" -lt 100 || exit 1
      sleep 0.1
    done
    test ! -e "$ROOT/fail" || exit 1
    echo finished > "$ROOT/finished"
    exit 0 ;;
  *" --crate-name app "*) test -e "$ROOT/finished" || echo early > "$ROOT/early-link" ;;
esac
exec "$@"
"""

type WaitingBuild = {project: builds.Project, command: List[Str]}

proc waiting_build(ctx: TestContext) -> Result[WaitingBuild, Error] {
  let project = builds.fixture(ctx, "members")?
  builds.capture(project, [])?
  let wrapper = project.base / "wrapper.sh"
  wrapper.write(WAITING_WRAPPER, mode: 0o755)
  let command = builds.freight_command(project, ["--wrapper", wrapper.display()])?
  WaitingBuild(project:, command:)
}

proc succeeds(project: builds.Project, command: List[Str]) -> Result[Bool, Error] {
  env ({ROOT: project.root.display()}) {
    process.run(process.command_argv(command[0], command))?.ok
  }?
}

proc builds_nothing(project: builds.Project, command: List[Str]) -> Result[Unit, Error] {
  let finished = project.root / "finished"
  finished.remove()?
  test.ok(succeeds(project, command)?, "the next build")?
  test.ok(! finished.exists()?, "nothing compiles again")?
}

test a_dependent_starts_when_the_metadata_is_written { |ctx|
  let {project, command} = waiting_build(ctx)?
  test.ok(succeeds(project, command)?, "the dependent starts while the library compiles")?
  test.ok(! (project.root / "early-link").exists()?, "a program waits for the finished libraries")?
  builds_nothing(project, command)?
}

test a_library_that_fails_after_its_metadata_fails_the_build { |ctx|
  let {project, command} = waiting_build(ctx)?
  let fail = project.root / "fail"
  fail.write("")
  test.ok(! succeeds(project, command)?, "the build fails")?
  test.ok((project.root / "started").exists()?, "the dependent had started")?
  test.ok(! (builds.target(project, "freight") / "release/app").exists()?, "no program is linked")?
  test.ok(! succeeds(project, command)?, "the next build does not take the library as complete")?
  fail.remove()?
  test.ok(succeeds(project, command)?, "the build succeeds once the library does")?
  builds_nothing(project, command)?
}
