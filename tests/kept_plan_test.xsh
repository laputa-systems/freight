use builds
use lockfile
use recording

type Kept = {tasks: Any}

type Outcome = {ok: Bool, planned: Bool, message: Str}

type Edit = {name: Str, file: Str, old: Str, new: Str}

const TOOLCHAIN = r"""#!/bin/sh
if test -e "$0.edit"; then
  mv "$0.edit" "$0.done"
  . "$0.done"
fi
exec REAL "$@"
"""

pure store(project: builds.Project) -> Path {
  builds.target(project, "freight") / ".freight/plan"
}

proc tasks(project: builds.Project) -> Result[Str, Error] {
  let body = store(project).read_text()?.split("\n", maxsplit: 1)[1]
  json.encode(json.decode(body)?.require(Kept)?.tasks)?
}

# `variables` are the only ones among those that a plan reads, besides HOME.
proc plan(project: builds.Project, arguments: List[Str], variables: List[Str] = []) -> Result[Outcome, Error] {
  let command = [
    "-u", "CI", "-u", "TF_BUILD", "-u", "CARGO_INCREMENTAL", "-u", "CARGO_HOME", "-u", "RUSTC_BOOTSTRAP", @variables,
    @builds.workspace_command(project, ["--plan"], arguments)?,
  ]
  let ran = run.capture --text env @command
  Outcome(ok: ran.status.ok, planned: "planned " in ran.stdout, message: ran.stderr)
}

proc holds(project: builds.Project, label: Str, arguments: List[Str] = [], variables: List[Str] = []) -> Result[Unit, Error] {
  let again = plan(project, arguments, variables)?
  test.ok(again.ok, f"{label}: {again.message}")?
  test.ok(! again.planned, f"{label}: the kept plan is used")?
}

# The next build must plan again, get what a first build gets, and then keep that.
proc follows(project: builds.Project, label: Str, arguments: List[Str] = [], variables: List[Str] = []) -> Result[Unit, Error] {
  let outcome = plan(project, arguments, variables)?
  test.ok(outcome.ok, f"{label}: {outcome.message}")?
  test.ok(outcome.planned, f"{label}: plans again")?
  let followed = tasks(project)?
  holds(project, label, arguments, variables)?
  store(project).remove()?
  test.ok(plan(project, arguments, variables)?.planned, f"{label}: a first plan")?
  test.eq(followed, tasks(project)?, f"{label}: the same as a first plan")?
}

proc changes(project: builds.Project, label: Str, arguments: List[Str] = [], variables: List[Str] = []) -> Result[Unit, Error] {
  let before = tasks(project)?
  follows(project, label, arguments, variables)?
  test.ok(tasks(project)? != before, f"{label}: other tasks")?
}

proc apply(project: builds.Project, edit: Edit) -> Result[Unit, Error] {
  let path = project.root / edit.file
  let text = path.read_text()?
  test.ok(edit.old in text, f"{edit.name}: {edit.file} has the text to replace")?
  path.write(text.replace(edit.old, with: edit.new))
}

# A toolchain directory whose compiler can be replaced or can edit the project while it is asked about itself.
proc with_own_toolchain(project: builds.Project) -> Result[builds.Project, Error] {
  let own = project.base / "toolchain"
  (own / "bin").mkdir(parents: true)?
  (own / "lib/rustlib").mkdir(parents: true)?
  let record = "lib/rustlib/multirust-channel-manifest.toml"
  let _ = fs.copy_file(project.toolchain / record, own / record)?
  (own / "bin/rustc").write(TOOLCHAIN.replace("REAL", with: (project.toolchain / "bin/rustc").display()), mode: 0o755)
  {...project, toolchain: own}
}

test a_plan_is_made_again_when_a_manifest_or_configuration_changes { |ctx|
  let project = builds.fixture(ctx, "features")?
  follows(project, "a first plan")?
  let edits: List[Edit] = [
    {name: "a profile", file: "Cargo.toml", old: "[profile.dev]", new: "[profile.dev]\nopt-level = 1"},
    {name: "an inherited field", file: "Cargo.toml", old: "rust-version = \"1.85\"", new: "rust-version = \"1.86\""},
    {name: "a member's features", file: "app/Cargo.toml", old: "std = [\"base/two\",", new: "std = ["},
    {name: "a path dependency", file: "base/Cargo.toml", old: "edition = \"2024\"", new: "edition = \"2021\""},
    {name: "Cargo's configuration", file: ".cargo/config.toml", old: "[source.crates-io]", new: "[profile.dev]\ncodegen-units = 3\n\n[source.crates-io]"},
  ]
  for edit in edits {
    apply(project, edit)?
    changes(project, edit.name)?
  }
  let locked = project.root / "Cargo.lock"
  locked.write(locked.read_text()? + "\n")
  follows(project, "Cargo.lock")?
  let outer = project.base / ".cargo/config.toml"
  outer.parent().mkdir()?
  outer.write("[profile.dev]\npanic = \"abort\"\n")
  changes(project, "a new configuration file in a directory above")?
  outer.remove()?
  changes(project, "the configuration file removed")?

  let manifest = project.root / "Cargo.toml"
  let reference = project.base / "reference"
  run touch -r $manifest $reference
  apply(project, {name: "the same size", file: "Cargo.toml", old: "opt-level = 1\n", new: "opt-level = 2\n"})?
  run touch -r $reference $manifest
  changes(project, "an edit that keeps the size and the time of modification")?

  apply(project, {name: "a lockfile that does not fit", file: "Cargo.lock", old: " \"unix-only\",\n", new: ""})?
  let refused = plan(project, [])?
  test.ok(! refused.ok and "Cargo.lock is out of date" in refused.message, refused.message)?
}

test a_plan_is_made_again_when_a_patch_or_a_registry_changes { |ctx|
  let project = builds.fixture(ctx, "sources")?
  follows(project, "a first plan")?
  let edits: List[Edit] = [
    {name: "a patched package", file: "forks/inner/Cargo.toml", old: "edition = \"2021\"", new: "edition = \"2018\""},
    {name: "a workspace that a dependency has for itself", file: "apart/Cargo.toml", old: "dead_code = \"forbid\"", new: "dead_code = \"deny\""},
  ]
  for edit in edits {
    apply(project, edit)?
    changes(project, edit.name)?
  }
  apply(project, {name: "a registry", file: ".cargo/config.toml", old: "[registries.private]", new: "[registries.other]"})?
  let refused = plan(project, [])?
  test.ok(! refused.ok and "the registry private" in refused.message, refused.message)?
}

test a_plan_is_made_again_for_other_arguments_variables_and_toolchains { |ctx|
  let project = with_own_toolchain(builds.fixture(ctx, "features")?)?
  follows(project, "a first plan")?
  for arguments in [["--release"], ["--features", "extra"], ["--no-default-features"], ["--workspace"], ["--target", project.host]] {
    changes(project, arguments.join(" "), arguments)?
  }
  follows(project, "no arguments again")?

  let home = project.base / "home"
  home.mkdir()?
  (home / "config.toml").write("[profile.dev]\npanic = \"abort\"\n")
  changes(project, "CARGO_HOME", [], [f"CARGO_HOME={home}"])?
  for variable in ["CARGO_INCREMENTAL=0", "CI=1", "TF_BUILD=1", "RUSTC_BOOTSTRAP=1", "RUST_TARGET_PATH=/nowhere", "LD_LIBRARY_PATH=/nowhere"] {
    follows(project, "no variable")?
    follows(project, variable, [], [variable])?
  }
  follows(project, "no variable")?
  changes(project, "compiler flags of one build", [], ["RUSTFLAGS=-Cdebug-assertions=on"])?
  follows(project, "no compiler flags")?
  for name in ["CARGO_PROFILE_DEV_LTO", "CARGO_BUILD_TARGET"] {
    let refused = plan(project, [], [f"{name}=x"])?
    test.ok(! refused.ok and name in refused.message, f"{name}: {refused.message}")?
  }

  let config = project.root / ".cargo/config.toml"
  config.write(config.read_text()? + "\n[env]\nFREIGHT_FIXTURE_AMBIENT = \"configured\"\n")
  changes(project, "a variable in the configuration")?
  changes(project, "the same variable outside", [], ["FREIGHT_FIXTURE_AMBIENT=set"])?

  follows(project, "no variable")?
  let other = env.get("FREIGHT_OTHER_TOOLCHAIN")?
  (project.toolchain / "bin/rustc").write(TOOLCHAIN.replace("REAL", with: f"{other}/bin/rustc"), mode: 0o755)
  changes(project, "another compiler in the same place")?

  let record = project.toolchain / "lib/rustlib/multirust-channel-manifest.toml"
  let known = record.read_text()?.lines()[..6].join("\n")
  test.ok("(c07ac2c4d " in known, known)?
  record.write(known.replace("c07ac2c4d", with: "ede6cefea"))
  follows(project, "another Cargo in the same place")?
  record.write(known.replace("c07ac2c4d", with: "0123456ab"))
  let unknown = plan(project, [])?
  test.ok(! unknown.ok and "Cargo 0123456ab" in unknown.message, unknown.message)?
  record.remove()?
  let unnamed = plan(project, [])?
  test.ok(! unnamed.ok and "whose Cargo is unknown" in unnamed.message, unnamed.message)?
}

test a_plan_is_made_again_when_a_source_file_makes_a_target { |ctx|
  let project = builds.fixture(ctx, "features")?
  let app = project.root / "app"
  follows(project, "a first plan")?
  let library = app / "src/lib.rs"
  library.write(library.read_text()? + "\n// changed\n")
  (app / "src/helper.rs").write("")
  holds(project, "an edited source file and one that is no target")?

  for file in ["app/src/bin/added.rs", "app/src/bin/deep/main.rs", "name-macro/build.rs"] {
    (project.root / file).parent().mkdir(parents: true)?
    (project.root / file).write("fn main() {}\n")
    changes(project, f"{file} added")?
    (project.root / file).remove()?
    changes(project, f"{file} removed")?
  }
  (app / "README.md").write("")
  changes(project, "a readme file, whose name the crate can read")?
  for file in ["src/bin/found.rs", "src/main.rs", "src/lib.rs"] {
    (app / file).remove()?
    changes(project, f"{file} removed")?
  }

  let extra = project.root / "tools/second"
  let _ = fs.copy_tree(project.root / "tools/first", extra)?
  (extra / "Cargo.toml").write((extra / "Cargo.toml").read_text()?.replace("name = \"", with: "name = \"other-"))
  let refused = plan(project, [])?
  test.ok(! refused.ok and "Cargo.lock is out of date" in refused.message, f"a new member of a pattern: {refused.message}")?
  extra.remove()?
  holds(project, "the member removed")?

  let plain = builds.fixture(ctx, "plain")?
  apply(plain, {name: "no workspace table", file: "Cargo.toml", old: "\n[workspace]", new: ""})?
  let release = ["--release"]
  follows(plain, "a package without a workspace table", release)?
  (plain.base / "Cargo.toml").write("[workspace]\nmembers = [\"plain\"]\n")
  let inside = plan(plain, release)?
  test.ok(! inside.ok and "below another manifest" in inside.message, f"a manifest above: {inside.message}")?
}

test a_damaged_plan_or_a_missing_crate_is_no_plan { |ctx|
  let project = builds.fixture(ctx, "features")?
  follows(project, "a first plan")?
  let file = store(project)
  let good = file.read_text()?
  let damaged = [
    "", "{", good.byte_slice(0, good.byte_len() / 2), good.byte_slice(0, 65), good.byte_slice(65),
    good.replace("--crate-name", with: "--crate-nape"), "0".repeat(good.byte_len())?,
  ]
  for index, text in damaged {
    file.write(text)
    let again = plan(project, [])?
    test.ok(again.planned, f"damage {index}: plans again: {again.message}")?
    test.ok(file.read_text()? == good, f"damage {index}: the same plan is kept")?
  }
  (file.parent() / ".plan.half.tmp").write(good.byte_slice(0, 1000))
  holds(project, "a half-written file beside it")?

  for crate in fs.children(builds.cache(project))? {
    if (crate.path / "unix-only-0.2.5").exists()? {
      crate.path.remove()?
    }
  }
  let refused = plan(project, [])?
  test.ok(! refused.ok and "not in the cache: unix-only 0.2.5" in refused.message, refused.message)?
}

test a_file_that_changes_during_planning_is_noticed { |ctx|
  let project = with_own_toolchain(builds.fixture(ctx, "features")?)?
  let config = project.root / ".cargo/config.toml"
  let text = config.read_text()?
  let edit = project.toolchain / "bin/rustc.edit"
  let cases = [
    {name: "changed", command: f"echo '[build]' >> {config}; echo 'rustflags = [\"-Cdebug-assertions=on\"]' >> {config}"},
    {name: "removed", command: f"rm {config}"},
  ]
  for {name, command} in cases {
    config.write(text)
    follows(project, f"before it is {name}")?
    store(project).remove()?
    edit.write(command)
    test.ok(plan(project, [])?.planned, f"{name}: a first plan")?
    test.ok(! edit.exists()?, f"{name}: the edit is made")?
    test.ok(plan(project, [])?.planned, f"{name}: the plan of the old file is not used")?
    holds(project, name)?
  }
}

test a_build_without_cargo_follows_its_plan { |ctx|
  let project = builds.fixture(ctx, "members")?
  let release = ["--release", "--workspace"]
  let command = builds.workspace_command(project, [], release)?
  let first = recording.record(project.base / "first.strace", project.base, command)?
  let cargo = builds.cargo(project, [])?
  test.eq([first.exit_code, cargo.exit_code], [0, 0])?
  test.eq([program for program in first.programs.keys() if Path(program).name() == "cargo"], [], "Cargo runs")?
  test.eq(recording.units_run(first), recording.units_run(cargo), "a first build")?
  let idle = recording.record(project.base / "idle.strace", project.base, command)?
  test.eq([idle.exit_code, recording.units_run(idle).len()], [0, 0], "nothing to do")?
  test.eq([program for program in idle.programs.keys() if Path(program).name() == "rustc"], [], "the compiler runs")?

  (project.root / "app/src/bin").mkdir()?
  (project.root / "app/src/bin/third.rs").write("fn main() { println!(\"third\"); }\n")
  let more = recording.record(project.base / "more.strace", project.base, command)?
  test.eq(recording.units_run(more), recording.units_run(builds.cargo(project, [])?), "a new binary")?
  let program = builds.target(project, "freight") / "release/third"
  let said = run.text $program
  test.eq(said, "third\n")?
}

test nothing_waits_for_input { |ctx|
  let project = builds.fixture(ctx, "script")?
  let script = project.root / "app/build.rs"
  script.write(script.read_text()?.replace("fn main() {", with: "fn main() {\n    std::io::read_to_string(std::io::stdin()).unwrap();"))
  let silent = project.base / "silent"
  run mkfifo $silent
  let command = builds.workspace_command(project, [], ["--release", "--workspace"])?
  let built = run.capture --text timeout 120 sh -c "exec \"$@\" <> \"$0\"" $silent @command
  test.ok(built.status.ok, built.stderr)?
}

test another_selection_compiles_nothing_again { |ctx|
  let project = builds.fixture(ctx, "members")?
  let selections = [["-p", "app"], ["--workspace"], ["-p", "app"]]
  for index, selection in selections {
    let label = f"build {index + 1}, {selection.join(" ")}"
    let ours = builds.workspace(project, ["--release", @selection])?
    let theirs = builds.cargo(project, [], selection:)?
    test.eq([ours.exit_code, theirs.exit_code], [0, 0], f"{label}: the exit codes")?
    test.eq(recording.units_run(ours), recording.units_run(theirs), f"{label}: the units")?
    test.eq(recording.units_run(ours).is_empty(), index > 0, f"{label}: only the first compiles")?
    builds.same_runs(project, theirs, ours, label)?
  }
}

proc large_crate(project: builds.Project) -> Result[Path, Error] {
  let source = project.base / "large"
  let dir = source / "wide-1.0.0"
  let _ = fs.copy_tree(project.root / "vendor/wide-1.0.0", dir, parents: true)?
  (dir / "many").mkdir()?
  for index in range(20000) {
    (dir / f"many/{index}").write("")
  }
  let file = project.base / "wide.crate"
  run tar -czf $file -C $source wide-1.0.0
  file
}

test a_stopped_build_leaves_no_half_unpacked_crate { |ctx|
  let project = builds.fixture(ctx, "features")?
  let file = large_crate(project)?
  let checksum = hash.sha256(file)?.hex()
  let locked = project.root / "Cargo.lock"
  let wide = [crate.sha256 for crate in lockfile.external(lockfile.read(locked)?) if crate.name == "wide"][0]
  locked.write(locked.read_text()?.replace(wide, with: checksum))
  let home = builds.cache(project) / checksum
  home.mkdir()?
  let _ = fs.copy_file(file, home / "crate")?
  let command = builds.workspace_command(project, ["--plan"], [])?
  for {signal, code} in [{signal: "TERM", code: 143}, {signal: "INT", code: 130}, {signal: "HUP", code: 129}] {
    let build = spawn process.command_argv(command[0], command)?
    var begun = false
    for _ in range(4000) {
      begun = [entry for entry in fs.children(home)?].len() > 1
      break when begun
      time.sleep(5ms)?
    }
    test.ok(begun, f"{signal}: the crate is being unpacked")?
    process.kill(build.pid, signal:)?
    let ended = process.wait_timeout([build], 30s)?
    test.ok(ended != null, f"{signal}: the build ends")?
    test.eq(if ended == null { 0 } else { ended.status.shell_code()? }, code, f"{signal}: the exit status")?
    test.eq([entry.name for entry in fs.children(home)?], ["crate"], f"{signal}: what is left")?
  }
  test.ok(plan(project, [])?.planned, "the next build unpacks it")?
}
