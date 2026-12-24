##! Builds a captured project with Buildlib. It never starts Cargo.
use c_build as make
use capture_model as model
use capture_source
use confine as confinement
use graph
use jobserver
use launch_model as launch

## A build that cannot start.
error BuildError = Unsupported | ToolchainChanged

pure configured_env(capture: model.Capture, ambient: Map[Bytes]) -> Map[Str] {
  var chosen: Map[Str] = {}
  for entry in capture.config_env {
    if entry.value.force or entry.key not in ambient {
      chosen[entry.key] = entry.value.value
    }
  }
  chosen
}

proc ambient_env() [env, error] -> Result[Map[Bytes], Error] {
  var found: Map[Bytes] = {}
  for entry in env.entries()? {
    found[entry.name.utf8()?] = entry.value
  }
  found
}

type RustcRecord = {path: Str, modified: Int, size: Int, version: Str}

proc rustc_version(rustc: Path, cache: Path) [fs, process, env, error] -> Result[Str, Error] {
  let stat = fs.stat(rustc, follow_symlinks: true)?
  if cache.exists()? {
    let known = json.read(cache)?.require(RustcRecord)?
    if known.path == rustc.display() and known.modified == stat.mtime_ns and known.size == stat.size {
      return known.version
    }
  }
  let version = run.text $rustc -vV
  cache.parent().mkdir(parents: true)?
  let record = RustcRecord(path: rustc.display(), modified: stat.mtime_ns, size: stat.size, version:)
  cache.write_atomic(json.encode(record)?)?
  version
}

type SavedTask = {
  name: Str,
  outputs: List[Str],
  deps: List[Str],
  argv: List[Str],
  cwd: Str,
  env: Record,
  depfile: Str,
  stamp: Str,
}

type PlanKey = {key: Str}

type SavedPlan = {key: Str, tasks: List[SavedTask]}

pure saved(task: make.MakeTask) -> Result[SavedTask, Error] {
  SavedTask(
    name: task.name,
    outputs: [file.display() for file in task.outputs],
    deps: task.deps,
    argv: make.argv_text(task.argv)?,
    cwd: task.cwd.display(),
    env: task.env,
    depfile: task.depfile.display(),
    stamp: task.stamp.display(),
  )
}

pure restored(task: SavedTask) -> make.MakeTask {
  {
    name: task.name,
    outputs: [Path(file) for file in task.outputs],
    inputs: [],
    deps: task.deps,
    argv: [@task.argv],
    cwd: Path(task.cwd),
    env: task.env,
    depfile: Path(task.depfile),
    stamp: Path(task.stamp),
  }
}

# The tasks of a capture. Planning costs more than every check of a build with nothing to do, so an unchanged plan is read back.
proc planned_tasks(
  capture_file: Path, capture: model.Capture, settings: graph.Settings, store: Path,
) [fs, error] -> Result[List[make.MakeTask], Error] {
  let planner = [capture_source.describe(entry.path)? for entry in fs.children(settings.launcher.parent())?]
  let key = json.encode({
    capture: capture_source.describe(path.absolute(capture_file)?)?,
    planner: planner,
    target_dir: settings.target_dir,
    xsh: settings.xsh.display(),
    wrapper: settings.wrapper,
    config_env: settings.config_env,
  })?
  if store.exists()? {
    let found = json.read(store)?
    if found.require(PlanKey)?.key == key {
      return [restored(task) for task in found.require(SavedPlan)?.tasks]
    }
  }
  let tasks = graph.build_tasks(capture, settings)?
  store.write_atomic(json.encode(SavedPlan(key:, tasks: [saved(task)? for task in tasks]))?)?
  tasks
}

## Drop the stamps of tasks that read an inherited variable whose value is now different.
proc forget_changed_env(tasks: List[make.MakeTask], dir: Path) [fs, env, error] -> Result[Unit, Error] {
  if ! dir.exists()? {
    return Ok()
  }
  let recorded = set.from([entry.name for entry in fs.children(dir)?])
  for task in tasks {
    continue unless task.name in recorded

    let inputs = json.read(dir / task.name)?.require(List[launch.EnvInput])?
    continue when inputs.is_empty()

    let explicit = json.decode(json.encode(task.env)?)?.require(Map[Str])?
    for input in inputs {
      continue when input.name in explicit

      let current = env.get(input.name)
      let same = match current {
        Ok(value) => input.present and value == input.value
        Err(_) => ! input.present
      }
      if ! same {
        task.stamp.remove()?
      }
    }
  }
}

## Build the capture at `capture_file` into `target_dir` with at most `jobs` tasks and compiler threads at once. `--plan` stops before running anything. `--confine` names Buildlib's `confined_task.xsh` and runs every build script with access only to its declared paths. A second build of the same directory waits for the first.
cli main(capture_file: Path, target_dir: Path, jobs: Int = 4, wrapper = "", plan = false, confine: Str = "") {
  let ambient = ambient_env()?
  for name in ["RUSTFLAGS", "CARGO_ENCODED_RUSTFLAGS"] {
    if name in ambient {
      fail f"unsupported variable {name}: capture again with the flags in Cargo's configuration"
    }
  }
  let capture = json.read(capture_file)?.require(model.Capture)?
  let edited = capture_source.changed(capture.sources)?
  if ! edited.is_empty() {
    fail f"changed since the capture: {edited.join(", ")}: capture again"
  }
  let target = path.absolute(target_dir)?
  (target / ".freight").mkdir(parents: true)?
  let _lock = fs.lock(target / ".freight/lock")?
  let settings = graph.Settings(
    target_dir: target.display(),
    xsh: applet.current_exe()?,
    launcher: process.script_path()?.resolve()?.parent() / "launch.xsh",
    wrapper:,
    config_env: configured_env(capture, ambient),
  )
  if rustc_version(Path(capture.toolchain) / "bin/rustc", target / ".freight/rustc.json")? != capture.rustc_version {
    fail "the toolchain is not the one that was captured: capture again"
  }
  let tasks = planned_tasks(capture_file, capture, settings, target / ".freight/plan.json")?
  forget_changed_env(tasks, graph.env_dir(settings))?
  if plan {
    print f"{make.plan_tasks(tasks)?.len()} tasks"
    exit 0
  }
  let pool = target / ".freight/jobserver"
  jobserver.create(pool, jobs)?
  env ({FREIGHT_JOBS: f"{jobs}", FREIGHT_JOBSERVER: pool.display(), FREIGHT_LIBRARY_PATH: e"LD_LIBRARY_PATH" ?? ""}) {
    let host = confinement.Host(
      xsh: settings.xsh, launcher: settings.launcher, toolchain: Path(capture.toolchain), pool:,
      temporary: Path(e"TMPDIR" ?? "/tmp"),
    )
    let scripts = if confine == "" { null } else { confinement.scripts(tasks, host, Path(confine))? }
    make.run_tasks(tasks, jobs, confinement: scripts)?
  }
  print f"{tasks.len()} units are complete"
}
