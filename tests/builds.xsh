##! Builds a copy of a fixture with Cargo and with Freight, and records both.
use capture_model
use lockfile
use recording

## A build that the test needed did not succeed.
export error BuildsError = Failed

# Holds no Cargo, so a Freight build that needs one fails.
const BUILD_PATH = "/usr/local/bin:/usr/bin:/bin"

## A fixture's copy with the two target directories that build it.
export type Project = {base: Path, root: Path, toolchain: Path, host: Str}

## Cargo's recording and Freight's for the same state of a project.
export type Pair = {cargo: recording.Recording, freight: recording.Recording}

## The build that Cargo describes and the one that Freight plans, for the same state of a project.
export type Documents = {cargo: capture_model.Capture, freight: capture_model.Capture}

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

proc script(name: Str, arguments: List[Str]) -> Result[List[Str], Error] {
  let root = fs.gitroot()?
  Ok(["sh", (root / "bootstrap/buildlib-tasks").display(), (root / "src" / name).display(), @arguments])
}

## The target directory that Cargo or Freight uses.
export pure target(project: Project, tool: Str) -> Path {
  project.base / f"{tool}-target"
}

proc described(project: Project, program: Str, crates: List[Str], arguments: List[Str]) -> Result[Path, Error] {
  let out = project.base / f"{program}.json"
  let command = script(f"{program}.xsh", [
    project.toolchain.display(), project.root.display(), @crates, out.display(), "--", @arguments,
  ])?
  let status = process.run(process.command_argv(command[0], command))?
  if status.shell_code()? != 0 {
    return Err(BuildsError.Failed(f"the {program} failed"))
  }
  out
}

## Replace the directories of the planner's cache in `text` by those that Cargo builds the same packages in.
export proc vendored(project: Project, text: Str) -> Result[Str, Error] {
  regex.compile(cache(project).display() + "/[0-9a-f]{64}/")?.replace(text, with: f"{project.root}/vendor/")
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

## Record a build that Freight plans itself.
export proc workspace(project: Project, arguments: List[Str]) -> Result[recording.Recording, Error] {
  let command = workspace_command(project, [], arguments)?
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

## The document that Freight plans for `cargo build ARGUMENTS` and the one that it reads from Cargo. They name the same directories for the locked packages.
export proc documents(project: Project, arguments: List[Str]) -> Result[Documents, Error] {
  let theirs = described(project, "capture", [], arguments)?
  let ours = described(project, "plan", [cache(project).display()], ["--offline", @arguments])?
  Documents(
    cargo: json.read(theirs)?.require(capture_model.Capture)?, freight: json.decode(vendored(project, ours.read_text()?)?)?.require(capture_model.Capture)?,
  )
}

## Read the project's unit graph again, as a changed manifest or configuration needs.
export proc capture(project: Project, arguments: List[Str]) -> Result[Unit, Error] {
  let _ = described(project, "capture", [], ["--release", "--workspace", @arguments])?
}

## Record a Cargo build of the project's present state. `selection` says which members it builds. With a `--` among the arguments it is `cargo rustc`.
export proc cargo(
  project: Project, arguments: List[Str], selection: List[Str] = ["--workspace"],
) -> Result[recording.Recording, Error] {
  env ({
    PATH: BUILD_PATH,
    RUSTC: (project.toolchain / "bin/rustc").display(),
    CARGO_BUILD_RUSTC_WRAPPER: "",
    CARGO_TARGET_DIR: target(project, "cargo").display(),
    CARGO_BUILD_JOBS: "4",
  }) {
    recording.record(project.base / "cargo.strace", project.root, [
      (project.toolchain / "bin/cargo").display(), if "--" in arguments { "rustc" } else { "build" }, "--locked", "--offline", "--release", @selection,
      @arguments,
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
