##! Builds a copy of a fixture with Cargo and with Freight, and records both.
use capture_model
use git_checkout
use lockfile
use recording

## A build that the test needed did not succeed.
export error BuildsError = Failed

# Holds no Cargo, so a Freight build that needs one fails.
const BUILD_PATH = "/usr/local/bin:/usr/bin:/bin"

## JSON lines printed by freight test and its list mode.
export enum RecordKind: Str { Case = "test", Summary = "summary", Listed = "listed" }
## Terminal status of an executed test.
export enum Outcome: Str { Passed = "passed", Flaky = "flaky", Failed = "failed", TimedOut = "timed-out" }
## List entries omit the outcome. Summaries omit the test name.
export type RecordLine = {kind: RecordKind, test: Str?, outcome: Outcome?, attempts: Int?}

## A fixture's copy with the two target directories that build it.
export type Project = {base: Path, root: Path, toolchain: Path, host: Str}

## Cargo's recording and Freight's for the same state of a project.
export type Pair = {cargo: recording.Recording, freight: recording.Recording}

## The build that Cargo describes and the one that Freight plans, for the same state of a project.
export type Documents = {cargo: capture_model.Capture, freight: capture_model.Capture}

## A change to one file of a fixture.
export type Edit = {name: Str, file: Str, old: Str, new: Str}

## Where the planner finds the locked packages of a fixture, unpacked.
export pure cache(project: Project) -> Path {
  project.base / "crates"
}

# The planner's cache with the vendored packages that Cargo builds, as if it had fetched them.
proc fill_cache(project: Project) -> Result[Unit, Error] {
  for crate in lockfile.external(lockfile.read(project.root / "Cargo.lock")?) {
    let unpacked = cache(project) / crate.sha256 / f"{crate.name}-{crate.version}"
    let _ = fs.copy_tree(project.root / "vendor" / unpacked.name(), unpacked, parents: true)?
  }
}

## Copy a fixture into the test's own directory. FREIGHT_TOOLCHAIN names the Rust toolchain directory.
export proc fixture(ctx: TestContext, name: Str) -> Result[Project, Error] {
  let base = test.temp_dir(ctx, name:)?
  let root = base / name
  let _ = fs.copy_tree(fs.gitroot()? / "fixtures" / name, root)?
  let toolchain = Path(env.get("FREIGHT_TOOLCHAIN")?)
  let rustc = toolchain / "bin/rustc"
  let version = run.text $rustc -vV
  let hosts = [line.replace("host: ", with: "") for line in version.lines() if line.starts_with("host: ")]
  let project = Project(base:, root:, toolchain:, host: hosts[0])
  fill_cache(project)?
  project
}

## Let Cargo build the standard library without a network, from the crates that come with its sources.
export proc with_standard_crates(project: Project) -> Result[Unit, Error] {
  for crate in fs.children(capture_model.library(project.toolchain) / "vendor")? {
    let copy = project.root / "vendor" / crate.name
    continue when copy.exists()?

    let _ = fs.copy_tree(crate.path, copy, parents: true)?
  }
  let config = project.root / ".cargo/config.toml"
  config.write(rx"(?m)^registry = .*$".replace(config.read_text()?, with: "directory = \"vendor\""))
}

# With these every commit has the id that the fixture's lockfile names.
const COMMITTED = {
  GIT_AUTHOR_DATE: "2026-01-01T00:00:00Z", GIT_COMMITTER_DATE: "2026-01-01T00:00:00Z", GIT_AUTHOR_NAME: "test", GIT_COMMITTER_NAME: "test",
  GIT_AUTHOR_EMAIL: "test@localhost", GIT_COMMITTER_EMAIL: "test@localhost",
}

pure cargo_home(project: Project) -> Path {
  project.base / "cargo-home"
}

## Make a git repository of each directory in the fixture's `repositories`, and fetch the locked commits for Cargo and for the planner. Return the variables with which both find them.
export proc repositories(project: Project) -> Result[Map[Str], Error] {
  let all = project.root / "repositories"
  for {path: root, ..} in fs.children(all)? {
    env (COMMITTED) {
      run git -C $root init -q -b main
      run git -C $root add -A
      run git -C $root -c commit.gpgsign=false commit -q -m fixture
      run git -C $root tag v2
    }
  }
  (all / "tagged").rename(to: all / "tagged.git")?
  let variables: Map[Str] = {
    CARGO_HOME: cargo_home(project).display(), GIT_CONFIG_COUNT: "1", GIT_CONFIG_KEY_0: f"url.file://{all}/.insteadOf",
    GIT_CONFIG_VALUE_0: "https://example.com/",
  }
  let cargo = project.toolchain / "bin/cargo"
  env (variables) {
    cd (project.root) {
      run $cargo fetch --quiet --locked
    }?
    let _ = git_checkout.checked_out(lockfile.commits(lockfile.read(project.root / "Cargo.lock")?), cache(project))?
  }?
  variables
}

proc script(name: Str, arguments: List[Str]) -> Result[List[Str], Error] {
  let root = fs.gitroot()?
  Ok(["sh", (root / "bootstrap/buildlib-tasks").display(), (root / "src" / name).display(), @arguments])
}

## The target directory that Cargo or Freight uses.
export pure target(project: Project, tool: Str) -> Path {
  project.base / f"{tool}-target"
}

proc described(
  project: Project, program: Str, crates: List[Str], arguments: List[Str], testing: Bool = false,
) -> Result[Path, Error] {
  let out = project.base / f"{program}.json"
  let command = script(f"{program}.xsh", [
    project.toolchain.display(), project.root.display(), @crates, out.display(), @if testing { ["--tests"] } else { [] }, "--",
    @arguments,
  ])?
  let status = process.run(process.command_argv(command[0], command))?
  if status.shell_code()? != 0 {
    return Err(BuildsError.Failed(f"the {program} failed"))
  }
  out
}

## Replace the directories of the planner's cache in `text` by those that Cargo builds the same packages in.
export proc vendored(project: Project, text: Str) -> Result[Str, Error] {
  let library = capture_model.library(project.toolchain) / "vendor"
  var renamed = regex.compile(cache(project).display() + "/[0-9a-f]{64}/")?
    .replace(text.replace(library.display(), with: f"{project.root}/vendor"), with: f"{project.root}/vendor/")
  let checkouts = cargo_home(project) / "git/checkouts"
  return renamed when ! checkouts.exists()?

  for repository in fs.children(checkouts)? {
    for commit in fs.children(repository.path)? {
      renamed = regex.compile(f"{cache(project)}/{commit.name}[0-9a-f]*/tree")?.replace(renamed, with: commit.path.display())
    }
  }
  renamed
}

## The command that reads the plan of a build from Cargo.
export proc capture_command(project: Project, arguments: List[Str]) -> Result[List[Str], Error] {
  script("capture.xsh", [
    project.toolchain.display(), project.root.display(), (project.base / "capture.json").display(), "--", @arguments,
  ])?
}

## The command that plans a build of the project without Cargo and without a network.
export proc plan_command(project: Project, arguments: List[Str]) -> Result[List[Str], Error] {
  script("plan.xsh", [
    project.toolchain.display(), project.root.display(), cache(project).display(),
    (project.base / "capture.json").display(), "--", "--offline", @arguments,
  ])?
}

## The command that plans and builds the project without Cargo and without a network.
export proc workspace_command(project: Project, options: List[Str], arguments: List[Str]) -> Result[List[Str], Error] {
  script("freight.xsh", [
    project.toolchain.display(), project.root.display(), target(project, "freight").display(), "--crates",
    cache(project).display(), @options, "--", "--offline", @arguments,
  ])?
}

## The command that builds the project's tests and runs them, without Cargo and without a network.
export proc test_command(project: Project, arguments: List[Str]) -> Result[List[Str], Error] {
  script("test.xsh", [
    "--project", project.root.display(), "--toolchain", project.toolchain.display(), "--target-dir",
    target(project, "freight").display(), "--crates", cache(project).display(), "--locked", "--offline", @arguments,
  ])?
}

## Record a build that Freight plans itself.
export proc workspace(
  project: Project, arguments: List[Str], options: List[Str] = [],
) -> Result[recording.Recording, Error] {
  let command = workspace_command(project, options, arguments)?
  env ({PATH: BUILD_PATH}) {
    recording.record(project.base / "workspace.strace", project.base, command)?
  }
}

## Fail when a run of Cargo's differs from Freight's.
export proc same_runs(
  project: Project, theirs: recording.Recording, ours: recording.Recording, label: Str,
) -> Result[Unit, Error] {
  let renamed = json.decode(vendored(project, json.encode(ours)?)?)?.require(recording.Recording)?
  let found = recording.compare(
    theirs, target(project, "cargo").display(), renamed, target(project, "freight").display(),
  )?
  let differences = [f"{row.key}: {row.what}, {row.reference} and {row.freight}" for row in found.differences]
  test.ok(differences.is_empty(), f"{label}: {differences.join("; ")}")?
}

## The document that Freight plans for `cargo build ARGUMENTS`, or with `testing` for `cargo test --no-run ARGUMENTS`, and the one that it reads from Cargo. They name the same directories for the locked packages.
export proc documents(project: Project, arguments: List[Str], testing: Bool = false) -> Result[Documents, Error] {
  let theirs = described(project, "capture", [], arguments, testing:)?
  let ours = described(project, "plan", [cache(project).display()], ["--offline", @arguments], testing:)?
  Documents(
    cargo: json.read(theirs)?.require(capture_model.Capture)?, freight: json.decode(vendored(project, ours.read_text()?)?)?.require(capture_model.Capture)?,
  )
}

## Change the project's copy.
export proc apply(project: Project, edit: Edit) -> Result[Unit, Error] {
  let path = project.root / edit.file
  let text = path.read_text()?
  test.ok(edit.old in text, f"{edit.name}: {edit.file} has the text to replace")?
  path.write(text.replace(edit.old, with: edit.new))
}

## Fail unless the document that Freight plans is Cargo's, and return it.
export proc same(
  project: Project, arguments: List[Str], label: Str, testing: Bool = false,
) -> Result[capture_model.Capture, Error] {
  let {cargo, freight} = documents(project, arguments, testing:)?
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

## Read the project's unit graph again, as a changed manifest or configuration needs.
export proc capture(project: Project, arguments: List[Str]) -> Result[Unit, Error] {
  let _ = described(project, "capture", [], ["--release", "--workspace", @arguments])?
}

## Record a Cargo build of the project's present state. `selection` says which members it builds. With a `--` among the arguments it is `cargo rustc`, and with `testing` it is `cargo test --no-run`.
export proc cargo(
  project: Project, arguments: List[Str], selection: List[Str] = ["--workspace"], testing: Bool = false, profile: Str = "release",
) -> Result[recording.Recording, Error] {
  let command = if testing { ["test", "--no-run"] } else if "--" in arguments { ["rustc"] } else { ["build"] }
  env ({
    PATH: BUILD_PATH,
    RUSTC: (project.toolchain / "bin/rustc").display(),
    CARGO_BUILD_RUSTC_WRAPPER: "",
    CARGO_TARGET_DIR: target(project, "cargo").display(),
    CARGO_BUILD_JOBS: "4",
  }) {
    recording.record(project.base / "cargo.strace", project.root, [
      (project.toolchain / "bin/cargo").display(), @command, "--locked", "--offline", "--profile", profile, @selection, @arguments,
    ])?
  }
}

## The command that builds the last capture with Freight.
export proc freight_command(project: Project, options: List[Str] = []) -> Result[List[Str], Error] {
  script("build.xsh", [@options, (project.base / "capture.json").display(), target(project, "freight").display()])?
}

## Record a Freight build of the last capture.
export proc freight(project: Project) -> Result[recording.Recording, Error] {
  let command = freight_command(project)?
  env ({PATH: BUILD_PATH}) {
    recording.record(project.base / "freight.strace", project.base, command)?
  }
}

## Build the project's present state with both tools; both must succeed.
export proc both(project: Project, arguments: List[Str]) -> Result[Pair, Error] {
  let theirs = cargo(project, arguments)?
  let ours = freight(project)?
  if theirs.exit_code != 0 or ours.exit_code != 0 {
    return Err(BuildsError.Failed(f"cargo exited {theirs.exit_code}, freight exited {ours.exit_code}"))
  }
  Pair(cargo: theirs, freight: ours)
}

## Fail unless Freight ran every unit that Cargo ran, and only the listed extra ones.
export proc same_units(pair: Pair, label: Str, extra: List[Str] = []) -> Result[Unit, Error] {
  let theirs = recording.units_run(pair.cargo)
  let ours = recording.units_run(pair.freight)
  test.eq([unit for unit in theirs if unit not in ours], [], f"{label}: units that only Cargo ran")?
  test.eq([unit for unit in ours if unit not in theirs], extra, f"{label}: units that only Freight ran")?
}

## The programs that still run in the project's copy.
export proc left_behind(project: Project) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for entry in process.list()? {
    # The first thread can have ended before the others. Another user's process, or one that has just ended, does not tell.
    if let Ok(threads) = fs.children(p"/proc" / f"{entry.pid}/task") {
      let dirs = [((thread.path / "cwd").readlink() ?? p"/").display() for thread in threads]
      if true in [dir.starts_with(project.base.display()) for dir in dirs] {
        found += [f"{entry.status} {entry.command}"]
      }
    }
  }
  found
}
