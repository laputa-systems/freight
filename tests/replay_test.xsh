use builds
use recording

type Case = {name: Str, arguments: List[Str], programs: List[Str]}

const TRIPLE = "x86_64-unknown-linux-musl"

proc replays(ctx: TestContext, case: Case) -> Result[Unit, Error] {
  let project = builds.fixture(ctx, case.name)?
  builds.capture(project, case.arguments)?
  let pair = builds.both(project, case.arguments)?
  let found = recording.compare(
    pair.cargo, builds.target(project, "cargo").display(), pair.freight, builds.target(project, "freight").display(),
  )?
  for row in found.differences {
    print f"{row.key}: {row.what}\n  cargo   {row.reference}\n  freight {row.freight}"
  }
  test.eq(found.differences.len(), 0, "differences")?
  test.ok(found.compared > 0, "at least one run is compared")?
  test.eq([name for name in pair.freight.programs.keys() if Path(name).name() == "cargo"], [], "cargo runs")?
  let dir = if case.arguments.is_empty() { "release" } else { TRIPLE + "/release" }
  for name in case.programs {
    let theirs = builds.target(project, "cargo") / dir / name
    let ours = builds.target(project, "freight") / dir / name
    let expected = run.text $theirs
    let actual = run.text $ours
    test.eq(actual, expected, name)?
  }
}

test plain_binary { |ctx|
  replays(ctx, {name: "plain", arguments: [], programs: ["plain"]})?
}

test workspace { |ctx|
  replays(ctx, {name: "members", arguments: [], programs: ["app", "second-app"]})?
}

test build_scripts { |ctx|
  replays(ctx, {name: "script", arguments: [], programs: ["app"]})?
}

test build_scripts_for_a_target { |ctx|
  replays(ctx, {name: "script", arguments: ["--target", TRIPLE], programs: ["app"]})?
}

test proc_macro_and_a_package_built_twice { |ctx|
  replays(ctx, {name: "macros", arguments: [], programs: ["app"]})?
}

test host_and_target_split { |ctx|
  replays(ctx, {name: "macros", arguments: ["--target", TRIPLE], programs: ["app"]})?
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
