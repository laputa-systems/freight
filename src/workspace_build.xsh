##! Plans a workspace's build and carries it out.
use graph
use inputs
use kept
use planner
use replay

## What to build and where. `crates` is empty for the user's cache directory. `jobs` tasks and compiler threads run at once.
export type Build = {
  toolchain: Path, project: Path, target_dir: Path, jobs: Int, wrapper: Str, crates: Str, tests: Bool, arguments: List[Str],
}

## What to do with the plan. `plan` stops before running anything, and `report_units` prints which units ran.
export type Mode = {plan: Bool, report_units: Bool, quiet: Bool}

proc default_crates() -> Result[Path, Error] {
  Path(e"XDG_CACHE_HOME" ?? f"{e"HOME"?}/.cache") / "freight/crates"
}

## Bring `build` up to date and return its test programs. The plan is kept and made again only when something that it depends on has changed.
export proc carry_out(build: Build, mode: Mode) -> Result[List[graph.TestProgram], Error] {
  let ambient = replay.ambient_env()?
  let {options, offline} = planner.arguments(build.arguments, build.tests)?
  let cache = if build.crates == "" { default_crates()? } else { Path(build.crates) }
  let request = planner.request(build.toolchain, build.project, cache, options)?
  let target = path.absolute(build.target_dir)?
  let state = target / ".freight"
  state.mkdir(parents: true)?
  let _lock = fs.lock(state / "lock")?
  let settings = replay.settings(target, build.wrapper)?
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
    print f"planned {made.tasks.len()} units" when ! mode.quiet
    made
  }
  # A list from an earlier build does not describe this one.
  (state / "tests.json").remove()? when ! mode.plan
  replay.carry_out(tasks, settings, target, build.jobs, mode.plan, report_units: mode.report_units, quiet: mode.quiet)?
  tasks.programs
}
