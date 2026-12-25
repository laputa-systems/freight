use builds
use capture_model
use recording

type Edit = {name: Str, file: Str, old: Str, new: Str}

type Refusal = {edit: Edit, message: Str}

const RELEASE = ["--release", "--workspace"]
const AARCH64 = "aarch64-unknown-linux-musl"

proc apply(project: builds.Project, edit: Edit) -> Result[Unit, Error] {
  let path = project.root / edit.file
  let text = path.read_text()?
  test.ok(edit.old in text, f"{edit.name}: {edit.file} has the text to replace")?
  path.write(text.replace(edit.old, with: edit.new))
}

proc same(project: builds.Project, arguments: List[Str], label: Str) -> Result[capture_model.Capture, Error] {
  let {cargo, freight} = builds.documents(project, arguments)?
  test.eq(freight.units.len(), cargo.units.len(), f"{label}: units")?
  for index, unit in cargo.units {
    test.eq(json.encode(freight.units[index])?, json.encode(unit)?, f"{label}: unit {index}")?
  }
  test.eq(freight.packages.keys(), cargo.packages.keys(), f"{label}: packages")?
  for {key, value} in cargo.packages {
    test.eq(json.encode(freight.packages.get(key)?)?, json.encode(value)?, f"{label}: {key}")?
  }
  test.eq(json.encode(freight)?, json.encode(cargo)?, f"{label}: the whole document")?
  cargo
}

pure features_of(capture: capture_model.Capture, name: Str) -> List[List[Str]] {
  [unit.features for unit in capture.units if unit.target.name == name]
}

test plans_equal_cargo_for_the_replayed_fixtures { |ctx|
  for name in ["plain", "members", "script", "macros"] {
    let project = builds.fixture(ctx, name)?
    let _ = same(project, RELEASE, name)?
    let _ = same(project, ["--release", "--target", project.host], f"{name} for a target")?
  }
}

test plans_equal_cargo_for_every_way_to_select_features { |ctx|
  let project = builds.fixture(ctx, "features")?
  let cases = [
    ["--release"], ["--workspace"], RELEASE, ["--release", "--features", "extra"], ["-r", "-F", "table"],
    ["--release", "--no-default-features", "--features=extra"], ["--workspace", "--all-features"],
    ["--release", "--all-features", "--target", project.host], ["--release", "--workspace", f"--target={AARCH64}"],
  ]
  for arguments in cases {
    let _ = same(project, arguments, arguments.join(" "))?
  }
}

test plans_equal_cargo_for_crabc { |ctx|
  let project = builds.fixture(ctx, "crabc")?
  let target = ["--target", AARCH64]
  let release = same(project, RELEASE.extend(target), "release")?
  test.eq([release.units.len(), release.packages.len()], [25, 21])?
  let _ = same(project, ["--workspace", @target], "dev")?
  let _ = same(project, [@RELEASE, "--features", "x86-owned-static-runtime", @target], "a feature")?
  let everything = same(project, [@RELEASE, "--all-features", @target], "all features")?
  test.eq([everything.units.len(), everything.packages.len()], [55, 45])?
}

test plans_equal_cargo_for_crabc_on_x86 { |ctx|
  let project = builds.fixture(ctx, "crabc")?
  let linker = "linker = \"/usr/local/bin/crabc-x86_64-mold-gcc\"\n"
  apply(project, {
    name: "allow shared libraries", file: ".cargo/config.toml", old: linker,
    new: linker + "rustflags = [\"-C\", \"target-feature=-crt-static\"]\n",
  })?
  for arguments in [RELEASE, ["--workspace"], [@RELEASE, "--target", "x86_64-unknown-linux-musl"]] {
    let found = same(project, arguments, arguments.join(" "))?
    test.eq([found.units.len(), found.packages.len()], [26, 22])?
  }
}

test plans_follow_edits_to_crabc { |ctx|
  let project = builds.fixture(ctx, "crabc")?
  let arguments = RELEASE.extend(["--target", AARCH64])
  let before = same(project, arguments, "before")?
  test.eq(features_of(before, "rand_pcg"), [])?

  apply(project, {
    name: "feature", file: "libc/Cargo.toml", old: "default = []\n", new: "default = [\"x86-owned-static-runtime\"]\n",
  })?
  let with_feature = same(project, arguments, "a feature")?
  test.eq(features_of(with_feature, "rand_pcg"), [[]])?

  let table = "crabc-mimalloc = { path = \"../../../crabc-mimalloc\", default-features = false"
  apply(project, {
    name: "dependency table", file: "compat/allocator/native-mi-adapter/Cargo.toml", old: table,
    new: table + ", features = [\"native-runtime-test-fault\"]",
  })?
  let with_table = same(project, arguments, "a dependency table")?
  test.ok("native-runtime-test-fault" not in features_of(with_feature, "crabc_mimalloc")[0], "off before")?
  test.ok("native-runtime-test-fault" in features_of(with_table, "crabc_mimalloc")[0], "on after")?

  apply(project, {
    name: "profile", file: "Cargo.toml", old: "[profile.release]\nopt-level = 3\nlto = \"thin\"\n",
    new: """[profile.release.build-override]
      opt-level = 1

      [profile.release.package."*"]
      codegen-units = 4

      [profile.release.package.zeroize]
      opt-level = "s"

      [profile.release]
      opt-level = 2
      debug = "line-tables-only"
      lto = "fat"
      """,
  })?
  let with_profile = same(project, arguments, "a profile")?
  let levels = [unit.profile.opt_level for unit in with_profile.units if unit.mode == "build"] |> sort()
  test.eq([levels[0], levels[2], levels[levels.len() - 1]], ["1", "2", "s"])?
}

test a_planned_build_runs_what_cargo_runs { |ctx|
  for name in ["macros", "features"] {
    let project = builds.fixture(ctx, name)?
    let planned = recording.record(project.base / "plan.strace", project.base, builds.plan_command(project, RELEASE)?)?
    test.eq(planned.exit_code, 0, name)?
    test.eq([program for program in planned.programs.keys() if Path(program).name() == "cargo"], [], "cargo runs")?
    let pair = builds.both(project, [])?
    let freight = json.decode(builds.vendored(project, json.encode(pair.freight)?)?)?.require(recording.Recording)?
    let found = recording.compare(
      pair.cargo, builds.target(project, "cargo").display(), freight, builds.target(project, "freight").display(),
    )?
    test.eq([f"{row.key}: {row.what}" for row in found.differences], [], name)?
    test.ok(found.compared > 0, "at least one run is compared")?
  }
}

test what_the_planner_does_not_know_is_an_error_that_names_it { |ctx|
  let refusals: List[Refusal] = [
    {edit: {name: "manifest key", file: "app/Cargo.toml", old: "[features]", new: "[hints]\nmostly-unused = true\n\n[features]"}, message: "'hints'"},
    {edit: {name: "package key", file: "app/Cargo.toml", old: "[lints]", new: "forced-target = \"x\"\n\n[lints]"}, message: "'forced-target'"},
    {edit: {name: "dependency key", file: "app/Cargo.toml", old: "shapes = { version = \"2\",", new: "shapes = { version = \"2\", artifact = \"bin\","}, message: "'artifact'"},
    {edit: {name: "git dependency", file: "app/Cargo.toml", old: "shapes = { version = \"2\",", new: "shapes = { git = \"https://example.com/shapes\","}, message: "'git'"},
    {edit: {name: "platform condition", file: "app/Cargo.toml", old: "cfg(any(windows,", new: "cfg(any(windows = 1,"}, message: "windows = 1"},
    {edit: {name: "target key", file: "app/Cargo.toml", old: "name = \"listed\"", new: "name = \"listed\"\nfilename = \"x\""}, message: "'filename'"},
    {edit: {name: "profile key", file: "Cargo.toml", old: "lto = \"off\"", new: "lto = \"off\"\nrustflags = []"}, message: "'rustflags'"},
    {edit: {name: "resolver", file: "Cargo.toml", old: "resolver = \"3\"", new: "resolver = \"1\""}, message: "resolver 1"},
    {edit: {name: "patch", file: "Cargo.toml", old: "[profile.dev]", new: "[patch.crates-io]\nshapes = { path = \"vendor/shapes-2.3.1\" }\n\n[profile.dev]"}, message: "'patch'"},
    {edit: {name: "lockfile version", file: "Cargo.lock", old: "version = 4", new: "version = 5"}, message: "version 5"},
    {edit: {name: "registry", file: "Cargo.lock", old: "source = \"registry+https://github.com/rust-lang/crates.io-index\"", new: "source = \"registry+https://example.com/index\""}, message: "https://example.com/index"},
    {edit: {name: "configuration key", file: ".cargo/config.toml", old: "[source.crates-io]", new: "[patch.crates-io]\n\n[source.crates-io]"}, message: "'patch'"},
    {edit: {name: "requirement that the lockfile does not meet", file: "app/Cargo.toml", old: "\"=0.2.5\"", new: "\"=0.2.6\""}, message: "Cargo.lock is out of date"},
    {edit: {name: "dependency that is gone", file: "app/Cargo.toml", old: "unix-only = \"=0.2.5\"", new: ""}, message: "Cargo.lock is out of date"},
    {edit: {name: "feature that does not exist", file: "app/Cargo.toml", old: "table = [\"codec/tables\"]", new: "table = [\"codec/chairs\"]"}, message: "no feature 'chairs'"},
  ]
  for refusal in refusals {
    let project = builds.fixture(ctx, "features")?
    apply(project, refusal.edit)?
    let command = builds.plan_command(project, ["--release", "--all-features"])?[1..]
    let planned = run.capture --text sh @command
    test.ok(! planned.status.ok, f"{refusal.edit.name}: the plan fails")?
    test.ok(refusal.message in planned.stderr, f"{refusal.edit.name}: {planned.stderr}")?
    test.ok(! (project.base / "capture.json").exists()?, f"{refusal.edit.name}: no document")?
  }
}

test an_offline_plan_names_the_packages_that_are_not_fetched { |ctx|
  let project = builds.fixture(ctx, "features")?
  let command = builds.plan_command(project, RELEASE)?[1..]
  for entry in fs.children(project.base / "crates")? {
    entry.path.remove()? when (entry.path / "wide-1.0.0").exists()? or (entry.path / "codec-0.3.9").exists()?
  }
  let planned = run.capture --text sh @command
  test.ok("not in the cache: codec 0.3.9, wide 1.0.0" in planned.stderr, planned.stderr)?
}

test arguments_and_variables_that_change_a_build_are_not_ignored { |ctx|
  let project = builds.fixture(ctx, "plain")?
  let command = builds.plan_command(project, ["--package", "plain"])?[1..]
  let refused = run.capture --text sh @command
  test.ok("the argument --package" in refused.stderr, refused.stderr)?
  let plain = builds.plan_command(project, [])?[1..]
  for name in ["CARGO_PROFILE_RELEASE_LTO", "CARGO_BUILD_TARGET", "CARGO_BUILD_RUSTFLAGS", "RUSTFLAGS"] {
    let variables: Map[Str] = {}
    let answer = env (variables.set(name, "x")) {
      run.capture --text sh @plain
    }?
    test.ok(! answer.status.ok and name in answer.stderr, f"{name}: {answer.stderr}")?
  }
}
