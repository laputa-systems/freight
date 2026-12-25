##! Builds a captured project. It never starts Cargo.
use capture_model as model
use capture_source
use inputs
use kept
use replay

# A signal without a hook leaves the exit status of a failure, and HUP also leaves every running task.
on HUP [process] {
  exit 129
}

on INT [process] {
  exit 130
}

on TERM [process] {
  exit 143
}

## Build the capture at `capture_file` into `target_dir` with at most `jobs` tasks and compiler threads at once. `--plan` stops before running anything. A second build of the same directory waits for the first.
cli main(capture_file: Path, target_dir: Path, jobs: Int = 4, wrapper = "", plan = false) {
  let ambient = replay.ambient_env()?
  for name in ["RUSTFLAGS", "CARGO_ENCODED_RUSTFLAGS"] {
    fail f"unsupported variable {name}: a capture already has its compiler flags" if name in ambient
  }
  let capture = json.read(capture_file)?.require(model.Capture)?
  let edited = capture_source.changed(capture.sources)?
  if ! edited.is_empty() {
    fail f"changed since the capture: {edited.join(", ")}: capture again"
  }
  let target = path.absolute(target_dir)?
  let state = target / ".freight"
  state.mkdir(parents: true)?
  let _lock = fs.lock(state / "lock")?
  let settings = replay.settings(target, wrapper)?
  let key = replay.key(json.encode(capture_source.describe(path.absolute(capture_file)?)?)?, settings)?
  let known = kept.load(state / "plan", key)
  let tasks = if known != null and replay.same_env(known, ambient) {
    kept.plan(known)
  } else {
    let made = replay.tasks(capture, settings, ambient)?
    let nothing = inputs.Inputs(sources: [], layouts: {}, folders: {}, crates: [])
    kept.save(state / "plan", replay.record(key, nothing, capture, ambient, made)?)?
    made
  }
  replay.carry_out(tasks, settings, target, jobs, plan)?
}
