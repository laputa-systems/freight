##! Builds a copy of a fixture with Cargo and with Freight, and records both.
use recording

## A build that the test needed did not succeed.
export error BuildsError = Failed

# Holds no Cargo, so a Freight build that needs one fails.
const BUILD_PATH = "/usr/local/bin:/usr/bin:/bin"

## A fixture's copy with the two target directories that build it.
export type Project = {base: Path, root: Path, toolchain: Path, host: Str}

## Cargo's recording and Freight's for the same state of a project.
export type Pair = {cargo: recording.Recording, freight: recording.Recording}

## Copy a fixture into the test's own directory. FREIGHT_TOOLCHAIN names the Rust toolchain directory.
export proc fixture(ctx: TestContext, name: Str) -> Result[Project, Error] {
  let base = test.temp_dir(ctx, name:)?
  let root = base / name
  let _ = fs.copy_tree(fs.gitroot()? / "fixtures" / name, root)?
  let toolchain = Path(env.get("FREIGHT_TOOLCHAIN")?)
  let rustc = toolchain / "bin/rustc"
  let version = run.text $rustc -vV
  let hosts = [line.replace("host: ", with: "") for line in version.lines() if line.starts_with("host: ")]
  Project(base:, root:, toolchain:, host: hosts[0])
}

proc script(name: Str, arguments: List[Str]) -> Result[List[Str], Error] {
  let root = fs.gitroot()?
  Ok(["sh", (root / "bootstrap/buildlib-tasks").display(), (root / "src" / name).display(), @arguments])
}

## The target directory that Cargo or Freight uses.
export pure target(project: Project, tool: Str) -> Path {
  project.base / f"{tool}-target"
}

## Read the project's unit graph again, as a changed manifest or configuration needs.
export proc capture(project: Project, arguments: List[Str]) -> Result[Unit, Error] {
  let command = script("capture.xsh", [
    project.toolchain.display(), project.root.display(), (project.base / "capture.json").display(), "--", "--release",
    "--workspace", @arguments,
  ])?
  let status = process.run(process.command_argv(command[0], command))?
  if status.shell_code()? != 0 {
    return Err(BuildsError.Failed("the capture failed"))
  }
}

## Record a Cargo build of the project's present state.
export proc cargo(project: Project, arguments: List[Str]) -> Result[recording.Recording, Error] {
  env ({
    PATH: BUILD_PATH,
    RUSTC: (project.toolchain / "bin/rustc").display(),
    CARGO_BUILD_RUSTC_WRAPPER: "",
    CARGO_TARGET_DIR: target(project, "cargo").display(),
    CARGO_BUILD_JOBS: "4",
  }) {
    recording.record(project.base / "cargo.strace", project.root, [
      (project.toolchain / "bin/cargo").display(), "build", "--locked", "--offline", "--release", "--workspace",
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
