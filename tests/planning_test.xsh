use builds
use capture_model
use recording

type Edit = {name: Str, file: Str, old: Str, new: Str}

type Refusal = {edit: Edit, message: Str}

type OneBuild = {name: Str, variables: Map[Str], selection: List[Str], arguments: List[Str]}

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
    ["--release", "-p", "first-tool"], ["--package=first-tool", "-p", "feature-app"],
    ["--release", "-p", "feature-app", "--all-features"], ["--workspace", "-p", "first-tool"],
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

test plans_equal_cargo_for_every_kind_of_source { |ctx|
  let project = builds.fixture(ctx, "sources")?
  for arguments in [["--release"], ["--workspace"], ["--release", "--target", project.host]] {
    let _ = same(project, arguments, arguments.join(" "))?
  }
}

test plans_equal_cargo_for_xsh { |ctx|
  let project = builds.fixture(ctx, "xsh")?
  let host = ["--target", "x86_64-unknown-linux-musl"]
  let release = same(project, ["--release", @host], "release")?
  test.eq([release.units.len(), release.packages.len()], [259, 210])?
  let dev = env ({CARGO_INCREMENTAL: "1"}) {
    same(project, host, "dev")?
  }
  test.ok(true in [unit.profile.incremental for unit in dev.units], "dev compiles incrementally")?
  let _ = same(project, [@RELEASE, "--all-features", @host], "all features")?
  let _ = same(project, ["--workspace", "--target", AARCH64], "another platform")?
}

test plans_follow_edits_to_xsh { |ctx|
  let project = builds.fixture(ctx, "xsh")?
  let edits: List[Edit] = [
    {name: "feature", file: "Cargo.toml", old: "\"net\", \"ssh\", \"tools\"]", new: "\"net\", \"tools\"]"},
    {name: "dependency table", file: "Cargo.toml", old: "blake3 = \"1.5.1\"", new: "blake3 = { version = \"1.5.1\", default-features = false }"},
    {name: "profiles", file: "Cargo.toml", old: "lto = \"thin\"\nopt-level = 2\n", new: "lto = \"fat\"\n\n[profile.release.package.blake3]\nopt-level = \"s\"\n\n[profile.dev.package.\"*\"]\nopt-level = 1\n"},
  ]
  var before = json.encode(same(project, ["--release"], "before")?.units)?
  for edit in edits {
    apply(project, edit)?
    let after = json.encode(same(project, ["--release"], edit.name)?.units)?
    test.ok(after != before, f"{edit.name}: another plan")?
    before = after
    let _ = same(project, ["--workspace"], f"{edit.name} for dev")?
  }
}

pure strips(capture: capture_model.Capture) -> List[Str] {
  [f"{unit.target.name} {unit.profile.debuginfo} {unit.profile.strip}" for unit in capture.units if unit.mode == "build"]
}

test plans_follow_the_rules_of_the_toolchains_own_cargo { |ctx|
  let other = Path(env.get("FREIGHT_OTHER_TOOLCHAIN")?)
  let cases = [
    {name: "macros", profile: "[profile.release.build-override]\ndebug = true\n", differs: true},
    {name: "macros", profile: "[profile.release.package.shared]\ndebug = 1\n", differs: false},
    {name: "features", profile: "[profile.release.package.codec]\ndebug = true\n", differs: true},
  ]
  for {name, profile, differs} in cases {
    let project = builds.fixture(ctx, name)?
    let manifest = project.root / "Cargo.toml"
    manifest.write(manifest.read_text()? + "\n" + profile)
    for arguments in [RELEASE, [@RELEASE, "--target", project.host], ["--workspace"]] {
      let label = f"{name}, {profile.lines()[0]}, {arguments.join(" ")}"
      let older = same(project, arguments, label)?
      let newer = same({...project, toolchain: other}, arguments, f"{label}, the other Cargo")?
      test.eq(strips(older) != strips(newer), differs, label)? when arguments == RELEASE
    }
  }
}

test compiler_flags_of_one_build_reach_the_same_units { |ctx|
  let separator = "\u{1f}"
  let cases: List[OneBuild] = [
    {name: "script", variables: {RUSTFLAGS: "-C  debug-assertions=on "}, selection: ["--workspace"], arguments: []},
    {name: "macros", variables: {CARGO_ENCODED_RUSTFLAGS: f"--cfg{separator}spaced=\"two words\"", RUSTFLAGS: "--cfg ignored"}, selection: ["--workspace"], arguments: []},
    {name: "script", variables: {RUSTFLAGS: ""}, selection: ["--workspace"], arguments: []},
    {name: "members", variables: {RUSTFLAGS: "-C opt-level=1"}, selection: ["-p", "app"], arguments: ["--bin", "second-app", "--", "-C", "opt-level=2"]},
    {name: "features", variables: {CARGO_UNSTABLE_FEATURE_UNIFICATION: "true", CARGO_RESOLVER_FEATURE_UNIFICATION: "workspace"}, selection: ["-p", "feature-app", "--no-default-features"], arguments: []},
  ]
  for {name, variables, selection, arguments} in cases {
    let project = builds.fixture(ctx, name)?
    let label = f"{name} with {json.encode(variables)?}"
    let config = project.root / ".cargo/config.toml"
    config.parent().mkdir(parents: true)?
    let settings = if config.exists()? { config.read_text()? } else { "" }
    config.write(settings + f"\n[target.{project.host}]\nrustflags = [\"--cfg\", \"configured\"]\n")
    let plain = same(project, ["--release", @selection], f"{name} without")?
    env (variables) {
      let planned = same(project, ["--release", @selection, @arguments], label)?
      test.ok(json.encode(planned)? != json.encode(plain)?, f"{label}: another plan")?
      let theirs = builds.cargo(project, arguments, selection:)?
      let ours = builds.workspace(project, ["--release", @selection, @arguments])?
      test.eq([theirs.exit_code, ours.exit_code], [0, 0], label)?
      builds.same_runs(project, theirs, ours, label)?
    }?
  }
}

test flags_for_one_target_need_one_target { |ctx|
  let project = builds.fixture(ctx, "members")?
  let refusals = [
    {arguments: ["-p", "app", "--", "-C", "opt-level=2"], message: "compiler flags after '--' for 2 targets"},
    {arguments: ["-p", "greeting", "--bin", "app"], message: "--bin app, which no selected package has"},
  ]
  for {arguments, message} in refusals {
    let command = builds.plan_command(project, arguments)?[1..]
    let refused = run.capture --text sh @command
    test.ok(! refused.status.ok and message in refused.stderr, refused.stderr)?
  }
  let features = builds.fixture(ctx, "features")?
  let command = builds.plan_command(features, ["-p", "feature-app", "--bin", "needs-extra"])?[1..]
  let refused = run.capture --text sh @command
  test.ok("--bin needs-extra needs the features extra" in refused.stderr, refused.stderr)?
}

test a_planned_build_runs_what_cargo_runs { |ctx|
  for name in ["macros", "features", "sources"] {
    let project = builds.fixture(ctx, name)?
    let planned = recording.record(project.base / "plan.strace", project.base, builds.plan_command(project, RELEASE)?)?
    test.eq(planned.exit_code, 0, name)?
    test.eq([program for program in planned.programs.keys() if Path(program).name() == "cargo"], [], "cargo runs")?
    let pair = builds.both(project, [])?
    builds.same_runs(project, pair.cargo, pair.freight, name)?
  }
}

test what_the_planner_does_not_know_is_an_error_that_names_it { |ctx|
  let refusals: List[Refusal] = [
    {edit: {name: "manifest key", file: "app/Cargo.toml", old: "[features]", new: "[hints]\nmostly-used = true\n\n[features]"}, message: "'mostly-used'"},
    {edit: {name: "package key", file: "app/Cargo.toml", old: "[lints]", new: "forced-target = \"x\"\n\n[lints]"}, message: "'forced-target'"},
    {edit: {name: "dependency key", file: "app/Cargo.toml", old: "shapes = { version = \"2\",", new: "shapes = { version = \"2\", artifact = \"bin\","}, message: "'artifact'"},
    {edit: {name: "git dependency", file: "app/Cargo.toml", old: "shapes = { version = \"2\",", new: "shapes = { git = \"https://example.com/shapes\","}, message: "'git'"},
    {edit: {name: "platform condition", file: "app/Cargo.toml", old: "cfg(any(windows,", new: "cfg(any(windows = 1,"}, message: "windows = 1"},
    {edit: {name: "target key", file: "app/Cargo.toml", old: "name = \"listed\"", new: "name = \"listed\"\nfilename = \"x\""}, message: "'filename'"},
    {edit: {name: "profile key", file: "Cargo.toml", old: "lto = \"off\"", new: "lto = \"off\"\nrustflags = []"}, message: "'rustflags'"},
    {edit: {name: "resolver", file: "Cargo.toml", old: "resolver = \"3\"", new: "resolver = \"1\""}, message: "resolver 1"},
    {edit: {name: "patch of a repository", file: "Cargo.toml", old: "[profile.dev]", new: "[patch.\"https://example.com/shapes\"]\nshapes = { path = \"vendor/shapes-2.3.1\" }\n\n[profile.dev]"}, message: "[patch.'https://example.com/shapes']"},
    {edit: {name: "patch key", file: "Cargo.toml", old: "[profile.dev]", new: "[patch.crates-io]\nshapes = { path = \"vendor/shapes-2.3.1\", features = [] }\n\n[profile.dev]"}, message: "'features' in the patch shapes"},
    {edit: {name: "registry without a sparse index", file: "app/Cargo.toml", old: "shapes = { version = \"2\",", new: "shapes = { version = \"2\", registry-index = \"https://example.com/index\","}, message: "https://example.com/index, which has no sparse index"},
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

test sources_that_cargo_refuses_are_refused { |ctx|
  let refusals: List[Refusal] = [
    {edit: {name: "unknown registry", file: "app/Cargo.toml", old: "registry = \"private\"", new: "registry = \"public\""}, message: "the registry public"},
    {edit: {name: "registry without an index", file: ".cargo/config.toml", old: "[registries.private]\nindex", new: "[registries.private]\ntoken"}, message: "the registry private"},
    {edit: {name: "two registries", file: "app/Cargo.toml", old: "registry = \"private\"", new: "registry = \"private\", registry-index = \"sparse+https://crates.17166969.xyz/current/registry/\""}, message: "both 'registry' and 'registry-index'"},
    {edit: {name: "no source", file: "app/Cargo.toml", old: "twin = \"1\"", new: "twin = { features = [] }"}, message: "no version and no path"},
    {edit: {name: "another registry", file: "app/Cargo.toml", old: ", registry = \"private\" }", new: " }"}, message: "Cargo.lock is out of date"},
    {edit: {name: "spelling of 2021 in 2024", file: "app/Cargo.toml", old: "edition = \"2021\"", new: "edition = \"2024\""}, message: "'default_features'"},
    {edit: {name: "workspace in a workspace", file: "app/Cargo.toml", old: "[lints]", new: "[workspace]\n\n[lints]"}, message: "a workspace of its own"},
    {edit: {name: "patch that is gone", file: "Cargo.toml", old: "inner = { path = \"forks/inner\" }\n", new: ""}, message: "Cargo.lock is out of date"},
    {edit: {name: "patch with another version", file: "forks/inner/Cargo.toml", old: "version = \"1.0.7\"", new: "version = \"1.0.8\""}, message: "Cargo.lock is out of date"},
    {edit: {name: "patch that nothing needs", file: "Cargo.toml", old: "[patch.crates-io]", new: "[patch.crates-io]\napart = { path = \"apart\" }\ncommon = { version = \"1\", registry = \"private\" }\nunused = { path = \"vendor/twin-1.0.0\", package = \"twin\" }"}, message: "Cargo.lock is out of date"},
    {edit: {name: "patch by the same source", file: "Cargo.toml", old: ", version = \"=1.0.1\", registry = \"private\" }", new: ", version = \"=1.0.1\" }"}, message: "which it replaces"},
    {edit: {name: "two equal patches", file: "Cargo.toml", old: "inner = {", new: "again = { package = \"swapped\", version = \"1\", registry = \"private\" }\ninner = {"}, message: "two patches are swapped 1.0.1"},
  ]
  for {edit, message} in refusals {
    let project = builds.fixture(ctx, "sources")?
    apply(project, edit)?
    let theirs = builds.capture_command(project, ["--release"])?[1..]
    test.ok(! (run.capture --text sh @theirs).status.ok, f"{edit.name}: Cargo refuses")?
    let command = builds.plan_command(project, ["--release"])?[1..]
    let planned = run.capture --text sh @command
    test.ok(! planned.status.ok, f"{edit.name}: the plan fails")?
    test.ok(message in planned.stderr, f"{edit.name}: {planned.stderr}")?
  }
}

test a_lockfile_cannot_name_what_a_patch_replaces { |ctx|
  let project = builds.fixture(ctx, "sources")?
  let locked = project.root / "Cargo.lock"
  let private = "sparse+https://crates.17166969.xyz/current/registry/"
  let public = "registry+https://github.com/rust-lang/crates.io-index"
  let entry = f"name = \"swapped\"\nversion = \"1.0.1\"\nsource = \"{private}\"\nchecksum = \"{"3".repeat(64)?}\"\n"
  let text = locked.read_text()?
  test.ok(entry in text, "the entry of the patch")?
  let twice = text.replace(entry, with: entry.replace(private, with: public) + "\n[[package]]\n" + entry)
  let named = twice.replace(" \"inner\",\n \"swapped\",", with: f" \"inner\",\n \"swapped 1.0.1 ({public})\",")
  locked.write(named.replace(" \"outer\",\n \"swapped\",", with: f" \"outer\",\n \"swapped 1.0.1 ({private})\","))
  let reference = builds.capture_command(project, ["--release"])?[1..]
  let theirs = run.capture --text sh @reference
  test.ok(! theirs.status.ok and "--locked" in theirs.stderr, theirs.stderr)?
  let command = builds.plan_command(project, ["--release"])?[1..]
  let planned = run.capture --text sh @command
  test.ok("outer 1.4.0 needs swapped 1" in planned.stderr, planned.stderr)?
}

test a_build_that_compiles_incrementally_is_refused { |ctx|
  let project = builds.fixture(ctx, "features")?
  let command = builds.workspace_command(project, ["--plan"], [])?[1..]
  let refused = env ({CARGO_INCREMENTAL: "1"}) {
    run.capture --text sh @command
  }
  test.ok(! refused.status.ok and "incremental compilation, which " in refused.stderr, refused.stderr)?
}

test a_package_that_is_no_member_cannot_be_selected { |ctx|
  let project = builds.fixture(ctx, "features")?
  let command = builds.plan_command(project, ["--release", "-p", "codec"])?[1..]
  let refused = run.capture --text sh @command
  test.ok(! refused.status.ok and "-p codec, which names no member of the workspace" in refused.stderr, refused.stderr)?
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
  let command = builds.plan_command(project, ["--example", "plain"])?[1..]
  let refused = run.capture --text sh @command
  test.ok("the argument --example" in refused.stderr, refused.stderr)?
  let plain = builds.plan_command(project, [])?[1..]
  for name in ["CARGO_PROFILE_RELEASE_LTO", "CARGO_BUILD_TARGET", "CARGO_BUILD_RUSTFLAGS", "CARGO_REGISTRIES_PRIVATE_INDEX", "CARGO_RESOLVER_FEATURE_UNIFICATION"] {
    let variables: Map[Str] = {}
    let answer = env (variables.set(name, "x")) {
      run.capture --text sh @plain
    }?
    test.ok(! answer.status.ok and name in answer.stderr, f"{name}: {answer.stderr}")?
  }
}
