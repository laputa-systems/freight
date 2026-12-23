##! Builds a captured project with Buildlib. It never starts Cargo.
use c_build as make
use capture_model as model
use capture_source
use graph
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

## Drop the stamps of tasks that read an inherited variable whose value is now different.
proc forget_changed_env(tasks: List[make.MakeTask], dir: Path) [fs, env, error] -> Result[Unit, Error] {
  if ! dir.exists()? {
    return Ok()
  }
  let recorded = set.from([entry.name for entry in fs.children(dir)?])
  for task in tasks {
    continue unless task.name in recorded

    let explicit = json.decode(json.encode(task.env)?)?.require(Map[Str])?
    for input in json.read(dir / task.name)?.require(List[launch.EnvInput])? {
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

## Build the capture at `capture_file` into `target_dir` with at most `jobs` tasks at once. `--plan` stops before running anything.
cli main(capture_file: Path, target_dir: Path, jobs: Int = 4, wrapper = "", plan = false) {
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
  let tasks = graph.build_tasks(capture, settings)?
  forget_changed_env(tasks, graph.env_dir(settings))?
  if plan {
    print f"{make.plan_tasks(tasks)?.len()} tasks"
    exit 0
  }
  env ({FREIGHT_JOBS: f"{jobs}", FREIGHT_LIBRARY_PATH: e"LD_LIBRARY_PATH" ?? ""}) {
    make.run_tasks(tasks, jobs)?
  }
  print f"{tasks.len()} units are complete"
}
