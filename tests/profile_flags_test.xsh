use builds

const FLAG = "-Zon-broken-pipe=inherit"
const OVERRIDES = """

  [profile.dev.package.app]
  rustflags = ["-Zon-broken-pipe=inherit"]

  [profile.release.package.app]
  rustflags = ["-Zon-broken-pipe=inherit"]
  """

test manganese_profile_flags_are_refused_without_silent_loss { |ctx|
  let project = builds.fixture(ctx, "members")?
  let manifest = project.root / "Cargo.toml"
  let original = manifest.read_text()?
  manifest.write("cargo-features = [\"profile-rustflags\"]\n" + original + OVERRIDES)
  for profile in ["dev", "release"] {
    let arguments = if profile == "dev" { [] } else { ["--release"] }
    let command = builds.plan_command(project, arguments)?[1..]
    let refused = run.capture --text sh @command
    test.ok(! refused.status.ok, f"{profile}: planner must refuse")?
    test.ok("'cargo-features' in the workspace manifest" in refused.stderr, refused.stderr)?
    test.ok(! (project.base / "capture.json").exists()?, "refusal produces no plan")?
    let capture_command = builds.capture_command(project, arguments)?[1..]
    let captured = run.capture --text sh @capture_command
    test.ok(! captured.status.ok, f"{profile}: capture must refuse")?
    test.ok("has field 'rustflags'" in captured.stderr, captured.stderr)?
    test.ok(! (project.base / "capture.json").exists()?, "refusal produces no capture")?

    let cargo = builds.cargo(project, [], profile:)?
    test.eq(cargo.exit_code, 0, f"{profile}: Cargo builds")?
    let own = [step for step in cargo.steps if (step.env.get("CARGO_PKG_NAME") ?? "") == "app"]
    let dependencies = [step for step in cargo.steps if (step.env.get("CARGO_PKG_NAME") ?? "") in ["greeting", "numbers"]]
    test.eq(own.len(), 2, f"{profile}: app binaries")?
    test.eq(dependencies.len(), 2, f"{profile}: dependencies")?
    test.ok(false not in [FLAG in step.argv for step in own], f"{profile}: flag reaches app")?
    test.ok(true not in [FLAG in step.argv for step in dependencies], f"{profile}: flag does not reach dependencies")?
  }

  manifest.write(original + OVERRIDES)
  for profile in ["dev", "release"] {
    let arguments = if profile == "dev" { [] } else { ["--release"] }
    let command = builds.plan_command(project, arguments)?[1..]
    let refused = run.capture --text sh @command
    test.ok(! refused.status.ok, f"{profile}: ungated flags are refused")?
    test.ok(f"'rustflags' in profile {profile}.package.app" in refused.stderr, refused.stderr)?
    let cargo = builds.cargo(project, [], profile:)?
    test.ok(cargo.exit_code != 0, f"{profile}: Cargo requires the feature gate")?
  }
  manifest.write(original)
  for arguments in [[], ["--release"]] {
    let _ = builds.same(project, arguments, "ordinary profile")?
  }
}
