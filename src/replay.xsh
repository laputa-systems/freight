##! Carries out planned tasks with Buildlib. It never starts Cargo.
use c_build as make
use capture_model as model
use capture_source
use graph
use inputs
use jobserver
use kept
use launch_model as launch

pure configured_env(table: Map[model.ConfigEnv], ambient: Map[Bytes]) -> Map[Str] {
  var chosen: Map[Str] = {}
  for entry in table {
    if entry.value.force or entry.key not in ambient {
      chosen[entry.key] = entry.value.value
    }
  }
  chosen
}

## The variables of this process.
export proc ambient_env() [env, error] -> Result[Map[Bytes], Error] {
  {[entry.name.utf8()?]: entry.value for entry in env.entries()?}
}

## Names the target directory whose tests are running, for a Freight that one of them starts.
export const TESTING = "FREIGHT_TESTING"

## The file whose lock a build of `target` holds, so that another waits. A test run holds it too, because a build would replace the programs that it runs. A test that builds the directory it runs from would wait for itself, so that is an error.
export proc lock_file(target: Path) -> Result[Path, Error] {
  let own = path.absolute(target)?.resolve_lenient()?
  fail f"a test cannot build {own}, the target directory that it runs from" when (e"FREIGHT_TESTING" ?? "") == own.display()
  let state = path.absolute(target)? / ".freight"
  state.mkdir(parents: true)?
  state / "lock"
}

## The file whose lock `building.xsh` holds while it builds in `target`.
export pure building_lock(target: Path) -> Path {
  target / ".freight/building.lock"
}

## The variables of this process and the one that says to a test which target directory it runs from.
export proc testing_env(target: Path) -> Result[Map[Bytes], Error] {
  var ambient = ambient_env()?
  ambient[TESTING] = bytes.from_text(path.absolute(target)?.resolve_lenient()?.display())
  ambient
}

## Where a build puts its results and how it starts compilers, before the variables of Cargo's configuration are added.
export proc settings(target: Path, wrapper: Str) -> Result[graph.Settings, Error] {
  graph.Settings(
    target_dir: target.display(),
    xsh: applet.current_exe()?,
    launcher: process.script_path()?.resolve()?.parent() / "launch.xsh",
    wrapper:,
    config_env: {},
  )
}

## The key under which the tasks of a build are kept: `request` and everything else that decides them, Freight's own files included.
export proc key(request: Str, settings: graph.Settings) -> Result[Str, Error] {
  let program = [capture_source.describe(entry.path)? for entry in fs.children(settings.launcher.parent(), ordered: true)?]
  json.encode({
    request: request, program: program, library: e"XSH_MODULE_PATH" ?? "", target_dir: settings.target_dir, xsh: settings.xsh.display(),
    wrapper: settings.wrapper,
  })?
}

## Whether the kept tasks have the variables that a build would give them now.
export pure same_env(known: kept.Kept, ambient: Map[Bytes]) -> Bool {
  configured_env(known.config_env, ambient) == known.chosen
}

## Work out the tasks of `capture`.
export pure tasks(
  capture: model.Capture, settings: graph.Settings, ambient: Map[Bytes],
) -> Result[graph.Plan, Error] {
  fail "FREIGHT_UNIT_EVENTS is reserved for the task launcher" when "FREIGHT_UNIT_EVENTS" in capture.config_env
  graph.build_plan(capture, {...settings, config_env: configured_env(capture.config_env, ambient)})?
}

## The record that keeps `made`, the tasks of `capture`.
export pure record(
  key: Str, found: inputs.Inputs, capture: model.Capture, ambient: Map[Bytes], made: graph.Plan,
) -> Result[kept.Kept, Error] {
  kept.Kept(
    key:, inputs: found, config_env: capture.config_env, chosen: configured_env(capture.config_env, ambient),
    tasks: [kept.saved(task)? for task in made.tasks], early: made.early, primary: made.primary, programs: made.programs,
    doctests: made.doctests, binaries: made.binaries,
  )
}

# Drop the stamps of tasks that read an inherited variable whose value is now different.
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

## Where a target directory has the pool of tokens that a build shares with its compilers. Their variables contain it.
export const POOL = ".freight/jobserver"

## The pool of a build of `target`.
export pure pool(target: Path) -> Path {
  target / POOL
}

## Whether `carry_out` would run anything.
export proc out_of_date(plan: graph.Plan, settings: graph.Settings) -> Result[Bool, Error] {
  forget_changed_env(plan.tasks, graph.env_dir(settings))?
  make.out_of_date(plan.tasks)?
}

## Run what is out of date while another process, which has made the pool, uses finished tasks. It finds their names in `finished`.
export proc carry_out_beside(plan: graph.Plan, target: Path, jobs: Int, finished: Path) -> Result[Unit, Error] {
  execute(plan, jobs, pool(target), "", finished:)?
}

## Run what is out of date in `target` with at most `jobs` tasks and compiler threads at once. With `only_plan` nothing runs.
export proc carry_out(plan: graph.Plan, settings: graph.Settings, target: Path, jobs: Int, only_plan: Bool, report_units = false, quiet = false) -> Result[Unit, Error] {
  let tasks = plan.tasks
  forget_changed_env(tasks, graph.env_dir(settings))?
  if only_plan {
    print f"{make.plan_tasks(tasks)?.len()} tasks"
    return Ok()
  }
  let tokens = pool(target)
  jobserver.create(tokens, jobs)?
  if report_units {
    tempdir events {
      execute(plan, jobs, tokens, events.display())?
      var observed: Map[launch.TaskKind] = {}
      for entry in fs.children(events)? {
        observed[entry.name] = json.read(entry.path)?.require(launch.TaskKind)?
      }
      let compiled = [task.name for task in tasks if observed.get(task.name) is Ok(.Compile)]
      let scripts = [task.name for task in tasks if observed.get(task.name) is Ok(.Script)]
      fail "unexpected unit event" unless compiled.len() + scripts.len() == observed.len()
      let reused = [task.name for task in tasks if task.name not in observed]
      print (json.encode({version: 1, compiled, scripts, reused})?)
    }
  } else {
    execute(plan, jobs, tokens, "")?
  }
  print f"{tasks.len()} units are complete" when ! quiet
}

proc execute(plan: graph.Plan, jobs: Int, tokens: Path, events: Str, finished: Path? = null) -> Result[Unit, Error] {
  let {tasks, early, primary} = plan
  env ({
    FREIGHT_JOBS: f"{jobs}", FREIGHT_JOBSERVER: tokens.display(), FREIGHT_LIBRARY_PATH: e"LD_LIBRARY_PATH" ?? "",
    FREIGHT_PRIMARY: primary.join(","), FREIGHT_UNIT_EVENTS: events,
  }) {
    make.run_tasks(tasks, jobs, pool: tokens, early:, finished:)?
  }
}
