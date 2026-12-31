##! A build in a process of its own, whose finished test programs can already run.
use graph
use jobserver
use kept
use replay
use workspace_build

## A running build. `pool` has its tokens, and each test must hold one as well. `waiting` are the programs that nobody has taken yet.
export type Build = {handle: ProcessHandle, finished: Path, pool: Path, waiting: List[graph.TestProgram]}

## The programs that can run now, and the build without them.
export type Ready = {programs: List[graph.TestProgram], build: Build}

## Start a build with at most `jobs` tasks, compiler threads and tests at once. Requires the lock of `replay.lock_file` until it has ended.
export proc start(prepared: workspace_build.Prepared, jobs: Int) -> Result[Build, Error] {
  let {kept: record, settings, target} = prepared
  let state = target / ".freight"
  let finished = state / "finished"
  workspace_build.forget_list(target)?
  finished.write("")?
  kept.save(state / "building", record)?
  jobserver.create(replay.pool(target), jobs)?
  let xsh = settings.xsh.display()
  let script = settings.launcher.parent() / "building.xsh"
  let handle = spawn process.command_argv(
    xsh, [xsh, script.display(), "--", target.display(), f"{jobs}", record.key], stdin: p"/dev/null",
    env: {FREIGHT_JOBSERVER: replay.pool(target).display()},
  )?
  Build(handle:, finished:, pool: replay.pool(target), waiting: record.programs)
}

## Take the programs that have become ready.
export proc arrived(build: Build) -> Result[Ready, Error] {
  let done = set.from(build.finished.read_text()?.lines())
  let ready = [program for program in build.waiting if [task for task in program.needs if task not in done].is_empty()]
  return Ok(Ready(programs: [], build:)) when ready.is_empty()

  let taken = set.from([program.executable for program in ready])
  Ready(programs: ready, build: {...build, waiting: [program for program in build.waiting if program.executable not in taken]})
}

## Ask the build to stop. It ends its compilers first.
export proc stop(build: Build) [process] {
  # It can have ended just now.
  let _ = process.kill(build.handle.pid, signal: "TERM")
}
