use builds
use recording

type Case = {name: Str, for_target: Bool, programs: List[Str]}

proc replays(ctx: TestContext, case: Case) -> Result[Unit, Error] {
  let project = builds.fixture(ctx, case.name)?
  let arguments = if case.for_target { ["--target", project.host] } else { [] }
  builds.capture(project, arguments)?
  let pair = builds.both(project, arguments)?
  let found = recording.compare(
    pair.cargo, builds.target(project, "cargo").display(), pair.freight, builds.target(project, "freight").display(),
  )?
  for row in found.differences {
    print f"{row.key}: {row.what}\n  cargo   {row.reference}\n  freight {row.freight}"
  }
  test.eq(found.differences.len(), 0, "differences")?
  test.ok(found.compared > 0, "at least one run is compared")?
  test.eq([name for name in pair.freight.programs.keys() if Path(name).name() == "cargo"], [], "cargo runs")?
  let dir = if case.for_target { project.host + "/release" } else { "release" }
  for name in case.programs {
    let theirs = builds.target(project, "cargo") / dir / name
    let ours = builds.target(project, "freight") / dir / name
    let expected = run.text $theirs
    let actual = run.text $ours
    test.eq(actual, expected, name)?
  }
}

test plain_binary { |ctx|
  replays(ctx, {name: "plain", for_target: false, programs: ["plain"]})?
}

test workspace { |ctx|
  replays(ctx, {name: "members", for_target: false, programs: ["app", "second-app"]})?
}

test build_scripts { |ctx|
  replays(ctx, {name: "script", for_target: false, programs: ["app"]})?
}

test build_scripts_for_a_target { |ctx|
  replays(ctx, {name: "script", for_target: true, programs: ["app"]})?
}

test proc_macro_and_a_package_built_twice { |ctx|
  replays(ctx, {name: "macros", for_target: false, programs: ["app"]})?
}

test host_and_target_split { |ctx|
  replays(ctx, {name: "macros", for_target: true, programs: ["app"]})?
}

test compiler_messages_are_shown { |ctx|
  let project = builds.fixture(ctx, "members")?
  builds.capture(project, [])?
  let source = project.root / "numbers/src/lib.rs"
  source.write(source.read_text()? + "\nfn never_called() {}\n")
  let arguments = builds.freight_command(project)?[1..]
  let built = run.capture --text sh @arguments
  test.ok(built.status.ok, built.stderr)?
  test.ok("never_called" in built.stderr, "the warning is shown")?
  test.ok("no-newline" not in built.stderr, built.stderr)?
  test.ok("\u{1b}" not in built.stderr, "a pipe gets no colour codes")?

  source.write("pub fn broken() -> u32 { \"text\" }\n")
  let failed = run.capture --text sh @arguments
  test.ok(! failed.status.ok and "mismatched types" in failed.stderr, failed.stderr)?
}

test comparison_finds_a_changed_flag_variable_directory_and_missing_run { |ctx|
  let project = builds.fixture(ctx, "plain")?
  let dir = builds.target(project, "cargo").display()
  let built = builds.cargo(project, [])?
  let step = built.steps[0]
  let altered = recording.Recording(
    programs: {},
    steps: [
      recording.Step(
        program: step.program, argv: step.argv.push("-Cdebuginfo=2"), env: step.env.set("CARGO_PKG_AUTHORS", "changed"),
        cwd: "/",
      ),
    ],
    exit_code: 0,
  )
  let found = recording.compare(built, dir, altered, dir)?
  test.eq([row.what for row in found.differences] |> sort(), ["argv", "cwd", "env CARGO_PKG_AUTHORS"])?
  let empty = recording.Recording(programs: {}, steps: [], exit_code: 0)
  test.eq([row.what for row in recording.compare(built, dir, empty, dir)?.differences], ["runs"])?
  test.eq([row.what for row in recording.compare(empty, dir, built, dir)?.differences], ["runs"])?
}

test recording_drops_variables_that_are_not_listed { |ctx|
  let project = builds.fixture(ctx, "script")?
  let built = env ({FREIGHT_UNLISTED: "unlisted-value", FREIGHT_FIXTURE_MODE: "special"}) {
    builds.cargo(project, [])?
  }?
  test.ok(built.steps.len() > 0, "runs are recorded")?
  test.ok(true in ["FREIGHT_FIXTURE_MODE" in step.env for step in built.steps], "a listed variable is recorded")?
  test.ok("unlisted" not in json.encode(built)?.lower(), "an unlisted variable is not")?
  test.ok(! (project.base / "cargo.strace").exists()?, "the trace is removed")?
}
