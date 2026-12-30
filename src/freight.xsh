##! Plans and builds a workspace without Cargo.
use inputs
use kept
use planner
use replay
use tests as test_programs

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

proc default_crates() -> Result[Path, Error] {
  Path(e"XDG_CACHE_HOME" ?? f"{e"HOME"?}/.cache") / "freight/crates"
}

## Do what `cargo build CARGO_ARGS` does in `project`, the root of a workspace, with the toolchain at `toolchain`, and put the results into `target_dir`. At most `jobs` tasks and compiler threads run at once. The plan is kept and made again only when something that it depends on has changed. Locked crates are unpacked into `crates`, by default in the user's cache directory. `--plan` stops before running anything. With `--tests` it does what `cargo test --no-run CARGO_ARGS` does, and `target_dir/.freight/tests.json` then says how to run each test program.
cli main(
  toolchain: Path, project: Path, target_dir: Path, jobs: Int = 4, wrapper = "", crates = "", plan = false,
  report_units = false, tests = false, ...cargo_args: List[Str],
) {
  fail "--report-units requires an executed build" when report_units and plan
  let ambient = replay.ambient_env()?
  let {options, offline} = planner.arguments(cargo_args, tests)?
  let cache = if crates == "" { default_crates()? } else { Path(crates) }
  let request = planner.request(toolchain, project, cache, options)?
  let target = path.absolute(target_dir)?
  let state = target / ".freight"
  state.mkdir(parents: true)?
  let _lock = fs.lock(state / "lock")?
  let settings = replay.settings(target, wrapper)?
  let key = replay.key(json.encode(request)?, settings)?
  let known = kept.load(state / "plan", key)
  let tasks = if known != null and replay.same_env(known, ambient) and inputs.unchanged(known.inputs) {
    kept.plan(known)
  } else {
    let found = planner.plan(request, offline)?
    let made = replay.tasks(found.capture, settings, ambient)?
    if let unchanging = found.inputs {
      kept.save(state / "plan", replay.record(key, unchanging, found.capture, ambient, made)?)?
    }
    print f"planned {made.tasks.len()} units"
    made
  }
  # A list from an earlier build does not describe this one.
  (state / "tests.json").remove()? when ! plan
  replay.carry_out(tasks, settings, target, jobs, plan, report_units:)?
  if tests and ! plan {
    test_programs.list(tasks.programs, state / "tests.json")?
  }
}
