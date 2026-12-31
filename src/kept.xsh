##! The tasks of the last build, kept in its target directory so that the next one need not work them out again.
use c_build as make
use capture_model as model
use graph
use inputs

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

type KeptKey = {key: Str}

## The tasks of a build and what they were made from. `key` stands for the request, `config_env` is the `[env]` table of Cargo's configuration and `chosen` what it added to the variables of that build.
export type Kept = {
  key: Str,
  inputs: inputs.Inputs,
  config_env: Map[model.ConfigEnv],
  chosen: Map[Str],
  tasks: List[SavedTask],
  early: Map[List[Str]],
  primary: List[Str],
  programs: List[graph.TestProgram],
  doctests: List[graph.TestProgram],
  binaries: List[graph.Binary],
}

## The form of a task that can be kept.
export pure saved(task: make.MakeTask) -> Result[SavedTask, Error] {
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

# The task that was kept.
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

## The plan that was kept.
export pure plan(kept: Kept) -> graph.Plan {
  graph.Plan(
    tasks: [restored(task) for task in kept.tasks], early: kept.early, primary: kept.primary, programs: kept.programs,
    doctests: kept.doctests, binaries: kept.binaries,
  )
}

## Only what `programs` need.
export pure narrowed(kept: Kept, programs: List[graph.TestProgram]) -> Result[Kept, Error] {
  let tasks = {[task.name]: task for task in kept.tasks}
  var wanted: Set[Str] = set.from([])
  var open = [name for program in programs for name in program.needs]
  while ! open.is_empty() {
    let fresh = set.from([name for name in open if name not in wanted])
    wanted = set.from([@[name for name in wanted], @[name for name in fresh]])
    open = [dep for name in fresh for dep in tasks.get(name)?.deps]
  }
  {
    ...kept, tasks: [task for task in kept.tasks if task.name in wanted],
    early: {[name]: deps for {key: name, value: deps} in kept.early if name in wanted}, programs: programs,
  }
}

proc read(store: Path, key: Str) -> Result[Kept?, Error] {
  let data = store.read_bytes()?
  if data.len() <= 65 {
    return Ok(null)
  }
  let body = data.slice(65)
  if data.slice(0, 64) != bytes.from_text(hash.sha256(body).hex()) {
    return Ok(null)
  }
  let found = json.decode(body.utf8()?)?
  if found.require(KeptKey)?.key == key { found.require(Kept)? } else { null }
}

## What was kept for `key`, or null. A file that is damaged or of another version counts as none.
export proc load(store: Path, key: Str) -> Kept? {
  read(store, key) ?? null
}

## Keep a build's tasks in place of the former ones.
export proc save(store: Path, kept: Kept) -> Result[Unit, Error] {
  let body = json.encode(kept)?
  store.write_atomic(hash.sha256(bytes.from_text(body)).hex() + "\n" + body)?
}
