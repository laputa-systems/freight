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

## The tasks of a build, and where they put their results.
export type Prepared = {kept: kept.Kept, settings: graph.Settings, target: Path}

proc default_crates() -> Result[Path, Error] {
  Path(e"XDG_CACHE_HOME" ?? f"{e"HOME"?}/.cache") / "freight/crates"
}

## Work out what to do. Requires the lock of `replay.lock_file`. The plan is kept and made again only when something that it depends on has changed.
export proc prepare(build: Build, quiet: Bool) -> Result[Prepared, Error] {
  let ambient = replay.ambient_env()?
  let {options, offline} = planner.arguments(build.arguments, build.tests)?
  let cache = if build.crates == "" { default_crates()? } else { Path(build.crates) }
  let request = planner.request(build.toolchain, build.project, cache, options)?
  let target = path.absolute(build.target_dir)?
  let state = target / ".freight"
  # A run that was killed can have left its build behind, which ends when it notices.
  let _ended = fs.lock(replay.building_lock(target))?
  let settings = replay.settings(target, build.wrapper)?
  let key = replay.key(json.encode(request)?, settings)?
  let known = kept.load(state / "plan", key)
  if known != null and replay.same_env(known, ambient) and inputs.unchanged(known.inputs) {
    return Ok(Prepared(kept: known, settings:, target:))
  }
  let found = planner.plan(request, offline)?
  let made = replay.tasks(found.capture, settings, ambient)?
  let nothing = inputs.Inputs(sources: [], layouts: {}, folders: {}, crates: [])
  let record = replay.record(key, found.inputs ?? nothing, found.capture, ambient, made)?
  kept.save(state / "plan", record)? when found.inputs != null
  print f"planned {made.tasks.len()} units" when ! quiet
  Prepared(kept: record, settings:, target:)
}

## The file that says how to run the test programs of a build.
export pure list_file(target: Path) -> Path {
  target / ".freight/tests.json"
}

## Remove a list from an earlier build, which does not describe the next one.
export proc forget_list(target: Path) -> Result[Unit, Error] {
  list_file(target).remove()?
}

## Bring a prepared build up to date with at most `jobs` tasks and compiler threads at once. Requires the lock of `replay.lock_file`.
export proc complete(prepared: Prepared, jobs: Int, mode: Mode) -> Result[Unit, Error] {
  let {kept: record, settings, target} = prepared
  forget_list(target)? when ! mode.plan
  replay.carry_out(kept.plan(record), settings, target, jobs, mode.plan, report_units: mode.report_units, quiet: mode.quiet)?
}

## Bring `build` up to date and return its test programs. Requires the lock of `replay.lock_file`.
export proc carry_out(build: Build, mode: Mode) -> Result[List[graph.TestProgram], Error] {
  let prepared = prepare(build, mode.quiet)?
  complete(prepared, build.jobs, mode)?
  prepared.kept.programs
}

## The same build with what tests the examples in place of its test programs.
export pure for_examples(prepared: Prepared) -> Prepared {
  {...prepared, kept: {...prepared.kept, programs: prepared.kept.doctests}}
}

## Only what `programs` need.
export pure narrowed(prepared: Prepared, programs: List[graph.TestProgram]) -> Result[Prepared, Error] {
  {...prepared, kept: kept.narrowed(prepared.kept, programs)?}
}

## Whether `complete` would run anything.
export proc out_of_date(prepared: Prepared) -> Result[Bool, Error] {
  replay.out_of_date(kept.plan(prepared.kept), prepared.settings)?
}
