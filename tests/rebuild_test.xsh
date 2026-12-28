use builds
use recording

type Report = {version: Int, compiled: List[Str], scripts: List[Str], reused: List[Str]}

proc report(project: builds.Project) -> Result[Report, Error] {
  let command = builds.workspace_command(project, ["--report-units"], ["--release"])?
  let ran = run.capture --text env @command
  test.ok(ran.status.ok, ran.stderr)?
  let rows = [line for line in ran.stdout.lines() if line.starts_with("{")]
  test.eq(rows.len(), 1)?
  let row = json.decode(rows[0])?.require(Report)?
  test.eq(row.version, 1)?
  row
}

test unit_report_tracks_only_this_build { |ctx|
  let project = builds.fixture(ctx, "members")?
  let cold = report(project)?
  test.eq(cold.compiled.len(), 4)?
  test.eq(cold.scripts, [])?
  test.eq(cold.reused, [])?
  let warm = report(project)?
  test.eq(warm.compiled, [])?
  test.eq(warm.reused, cold.compiled)?
  let file = project.root / "app/src/second.rs"
  file.write(file.read_text()? + "\n// changed\n")
  let edited = report(project)?
  test.eq(edited.compiled.len(), 1)?
  test.eq(edited.reused, [name for name in cold.compiled if name not in edited.compiled])?
  let command = builds.workspace_command(project, ["--plan", "--report-units"], ["--release"])?
  let refused = run.capture --text env @command
  test.ok(! refused.status.ok and "--report-units requires an executed build" in refused.stderr, refused.stderr)?
  file.write("invalid rust\n")
  let broken = builds.workspace_command(project, ["--report-units"], ["--release"])?
  let failed = run.capture --text env @broken
  test.ok(! failed.status.ok and "\"compiled\"" not in failed.stdout, failed.stdout)?
}

test unit_report_separates_build_script_runs { |ctx|
  let project = builds.fixture(ctx, "script")?
  let cold = report(project)?
  test.ok(! cold.compiled.is_empty() and ! cold.scripts.is_empty(), "compile and run are distinct")?
  test.eq(cold.reused, [])?
  let warm = report(project)?
  test.eq(warm.compiled, [])?
  test.eq(warm.scripts, [])?
  test.eq(warm.reused |> sort(), [@cold.compiled, @cold.scripts] |> sort())?
}

test unit_report_refuses_configured_event_directory { |ctx|
  let project = builds.fixture(ctx, "members")?
  let config = project.root / ".cargo/config.toml"
  config.write(config.read_text()? + "\n[env]\nFREIGHT_UNIT_EVENTS = { value = '', force = true }\n")
  let command = builds.workspace_command(project, ["--report-units"], ["--release"])?
  let ran = run.capture --text env @command
  test.ok(! ran.status.ok and "FREIGHT_UNIT_EVENTS is reserved" in ran.stderr, ran.stderr)?
}

proc rebuilds(project: builds.Project, label: Str) -> Result[Unit, Error] {
  let pair = builds.both(project, [])?
  test.ok(recording.units_run(pair.cargo).len() > 0, f"{label}: Cargo runs a unit")?
  builds.same_units(pair, label)?
}

test source_edits_rebuild_the_crate_and_its_dependents { |ctx|
  let project = builds.fixture(ctx, "members")?
  builds.capture(project, [])?
  let _ = builds.both(project, [])?
  let idle = builds.both(project, [])?
  test.eq(recording.units_run(idle.cargo), [])?
  builds.same_units(idle, "no change")?

  for file in ["app/src/second.rs", "greeting/src/lib.rs", "numbers/src/lib.rs"] {
    let source = project.root / file
    source.write(source.read_text()? + "\n// changed\n")
    let pair = builds.both(project, [])?
    test.ok(recording.units_run(pair.cargo).len() > 0, file)?
    builds.same_units(pair, file)?
  }
}

test build_script_inputs_rebuild_what_reads_them { |ctx|
  let project = builds.fixture(ctx, "script")?
  builds.capture(project, [])?
  let _ = builds.both(project, [])?
  builds.same_units(builds.both(project, [])?, "no change")?

  (project.root / "native/data/two.txt").write("changed\n")
  rebuilds(project, "a file in a watched directory")?
  (project.root / "native/data/three.txt").write("new\n")
  rebuilds(project, "a new file in a watched directory")?
  (project.root / "native/data/one.txt").remove()?
  rebuilds(project, "a file removed from a watched directory")?
  (project.root / "whole/settings.txt").write("changed\n")
  rebuilds(project, "a package file, with no rerun instruction")?
  (project.root / "whole/new.txt").write("new\n")
  rebuilds(project, "a new package file, with no rerun instruction")?
  let script = project.root / "native/build.rs"
  script.write(script.read_text()? + "\n// changed\n")
  rebuilds(project, "a build script")?

  env ({FREIGHT_FIXTURE_MODE: "special"}) {
    rebuilds(project, "a variable that a build script declared")?
    builds.same_units(builds.both(project, [])?, "the same variable again")?
  }
  rebuilds(project, "the variable unset")?
}

test variables_read_by_a_crate_rebuild_it { |ctx|
  let project = builds.fixture(ctx, "plain")?
  builds.capture(project, [])?
  let _ = builds.both(project, [])?
  env ({FREIGHT_FIXTURE_AMBIENT: "set"}) {
    let pair = builds.both(project, [])?
    test.eq(recording.units_run(pair.cargo).len(), 1)?
    builds.same_units(pair, "set")?
    builds.same_units(builds.both(project, [])?, "again")?
  }
}

test features_flags_and_toolchain_rebuild { |ctx|
  let project = builds.fixture(ctx, "plain")?
  builds.capture(project, [])?
  let _ = builds.both(project, [])?

  builds.capture(project, ["--no-default-features"])?
  let fewer = builds.both(project, ["--no-default-features"])?
  test.eq(recording.units_run(fewer.cargo).len(), 1)?
  builds.same_units(fewer, "features")?

  let config = project.root / ".cargo/config.toml"
  config.write(config.read_text()? + f"\n[target.{project.host}]\nrustflags = [\"-Cdebug-assertions=on\"]\n")
  builds.capture(project, [])?
  let flags = builds.both(project, [])?
  test.eq(recording.units_run(flags.cargo).len(), 1)?
  builds.same_units(flags, "flags")?

  let other = {...project, toolchain: Path(env.get("FREIGHT_OTHER_TOOLCHAIN")?)}
  builds.capture(other, [])?
  let switched = builds.both(other, [])?
  test.eq(recording.units_run(switched.cargo).len(), 1)?
  builds.same_units(switched, "toolchain")?
}

test failed_compile_is_not_taken_as_complete { |ctx|
  let project = builds.fixture(ctx, "members")?
  builds.capture(project, [])?
  let _ = builds.both(project, [])?
  let source = project.root / "numbers/src/lib.rs"
  let good = source.read_text()?
  source.write(good + "\nfn broken( {}\n")
  test.ok(builds.cargo(project, [])?.exit_code != 0, "Cargo rejects the source")?
  test.ok(builds.freight(project)?.exit_code != 0, "Freight rejects the source")?
  test.ok(builds.freight(project)?.exit_code != 0, "Freight rejects it again")?
  source.write(good)
  let pair = builds.both(project, [])?
  test.ok(recording.units_run(pair.freight).len() > 0, "Freight compiles the repaired source")?
  builds.same_units(builds.both(project, [])?, "after the repair")?
}
