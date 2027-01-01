##! Runs each test in a process of its own and leaves nothing of it behind.
use beside
use discovery
use graph
use history
use jobserver
use nextest
use replay
use report
use selecting

# One run of a test that has not ended. Times are readings of the monotonic clock in nanoseconds. `stop_at` is null for a test without a limit, and `warn_at` is when it is called slow next.
type Active = {
  index: Int, attempt: Int, handle: ProcessHandle, started: Int, warn_at: Int, stop_at: Int?, stopping: Bool, output: report.Output,
}

type Waiting = {index: Int, attempt: Int}

## How to report the results: to a person, or as lines of JSON.
export enum Form: Str { Human = "human", Json = "json" }

## How to run a selection. `common` are the build's arguments, for the command that repeats a failure. `outputs` is an empty directory for what the tests print. The name of each test that fails is added to `failed` at once, so that a cancelled run has it too.
export type Limits = {profile: nextest.Profile, threads: Int, outputs: Path, failed: Path, form: Form, common: List[Str]}

## What a run came to. `selection` also has the tests that came from the build, and `new` the listings that were not known before.
export type Outcome = {selection: discovery.Selection, new: Map[history.Listing], results: List[report.Ended], built: Bool}

# What a test gets to end by itself after TERM, as in nextest.
const GRACE = 10s

# How long an orphan can stay a zombie. A test can wait for a process that it has ended to disappear.
const REAP_EVERY = 50ms

const NANOSECONDS = 1000000

pure nanoseconds(length: Duration) -> Int {
  length / 1ms * NANOSECONDS
}

# A process whose first thread has ended is a zombie to the system, but its other threads can go on.
proc has_ended(pid: Int, status: Str) -> Bool {
  return false when status != "Z"
  if let Ok(threads) = fs.children(p"/proc" / f"{pid}/task") { [thread for thread in threads].len() <= 1 } else { true }
}

## The processes that this one has started, or taken over, and that have not ended.
export proc children() -> Result[List[Int], Error] {
  let me = process.current_pid()?
  [entry.pid for entry in process.list()? if entry.parent_pid == me and ! has_ended(entry.pid, entry.status)]
}

# Whether a test or a build started the process, which then has their variables. It can have ended, and then nothing needs to be done.
proc from_this_run(pid: Int) -> Bool {
  let environment = Path(f"/proc/{pid}/environ").read_bytes() ?? b""
  bytes.from_text(replay.TESTING + "=") in environment or bytes.from_text(replay.POOL) in environment
}

## Kill every process that this one has started and that is still there, also one that left its test's process group. `before` are those that a shell started before it became this program. They stay, and so do orphans of theirs that come back to this process instead. Requires that orphans come back to this process.
export proc stop_all(before: List[Int]) [process, time, io, error] {
  let started = time.monotonic()?
  # One look can miss a process whose parent ends during it.
  var looks = 0
  while true {
    let found = [pid for pid in children()? if pid not in before and (before.is_empty() or from_this_run(pid))]
    looks = if found.is_empty() { looks + 1 } else { 0 }
    return when looks == 2

    if time.monotonic()? - started > nanoseconds(GRACE) {
      eprint f"could not end these processes: {[f"{pid}" for pid in found].join(", ")}"
      return
    }
    for pid in found {
      # It can end by itself before this.
      let _ = process.kill(pid, signal: "KILL")
    }
    time.sleep(1ms)
  }
}

proc start(selection: discovery.Selection, limits: Limits, next: Waiting) -> Result[Active, Error] {
  let test = selection.tests[next.index]
  let program = selection.programs[test.program]
  let output = report.Output(
    stdout: limits.outputs / f"{next.index}.{next.attempt}.stdout", stderr: limits.outputs / f"{next.index}.{next.attempt}.stderr",
  )
  let command = [@program.command, "--exact", test.name, "--nocapture", @if test.ignored { ["--ignored"] } else { [] }]
  let handle = spawn process.command_argv(
    command[0], command, cwd: program.cwd, env: program.env, env_clear: true, stdin: p"/dev/null", stdout: output.stdout,
    stderr: output.stderr,
  )?
  let started = time.monotonic()?
  let profile = limits.profile
  let stop_at: Int? = if let length = profile.stop_after { started + nanoseconds(length) } else { null }
  Active(
    index: next.index, attempt: next.attempt, handle:, started:, warn_at: started + nanoseconds(profile.slow_after), stop_at:,
    stopping: false, output:,
  )
}

pure due(active: Active) -> Int {
  if let limit = active.stop_at {
    return limit when limit < active.warn_at
  }
  active.warn_at
}

# Stop a test that is over its limit, or say that it is slow.
proc remind(active: Active, now: Int, name: Str, profile: nextest.Profile, shown: Bool) -> Result[Active, Error] {
  if let limit = active.stop_at {
    if now >= limit {
      # The test can end just now, and then there is no group.
      let _ = unix.kill_process_group(active.handle.pid, if active.stopping { "KILL" } else { "TERM" })
      return Ok({...active, stopping: true, stop_at: now + nanoseconds(GRACE)})
    }
  }
  if now >= active.warn_at {
    report.slow(name, now - active.started) when shown
    return Ok({...active, warn_at: active.warn_at + nanoseconds(profile.slow_after)})
  }
  Ok(active)
}

proc remember(file: Path, name: Str) -> Result[Unit, Error] {
  let open = fs.open_file(file, create: true)?
  open.write_at(open.size()?, name + "\n")?
  open.close()?
}

# The tests to run, those from `next` on still waiting, and the build that brings more of them. Each running test holds one of the build's tokens, of which this process has `held`, and `requests` wait for more. `built` turns false when the build fails.
type Queue = {
  found: discovery.Found, tests: List[Waiting], next: Int, build: beside.Build?, pending: List[graph.TestProgram], held: Int, requests: List[ProcessHandle], built: Bool,
}

proc arrivals(queue: Queue) -> Result[Queue, Error] {
  if let build = queue.build {
    let ready = beside.arrived(build)?
    return Ok({...queue, pending: [@queue.pending, @ready.programs], build: ready.build})
  }
  Ok(queue)
}

## The next discovery batch fits in the slots not occupied by running tests. During a build the held tokens set capacity; afterwards the thread limit does. Pending programs beyond this batch wait for the next one.
export pure available(pending: Int, building: Bool, held: Int, threads: Int, running_tests: Int) -> Int {
  let capacity = if building { held } else { threads }
  let free = capacity - running_tests
  if free <= 0 { 0 } else if free < pending { free } else { pending }
}

# Listing a program runs it, so each concurrent listing needs a free slot as well.
proc fetched(queue: Queue, wanted: selecting.Wanted, running_tests: Int, threads: Int) -> Result[Queue, Error] {
  let current = arrivals(queue)?
  let count = available(current.pending.len(), current.build != null, current.held, threads, running_tests)
  if count > 0 {
    let known = current.found.selection.tests.len()
    let found = selecting.joined(current.found, selecting.choose(current.pending[0..count], {...wanted, jobs: count})?)
    let waiting = current.tests[current.next..]
    let again = [test for test in waiting if test.attempt > 1]
    let first = [test.index for test in waiting if test.attempt == 1]
    let all = [@first, @[index for index in range(found.selection.tests.len()) if index >= known]]
    let tests = [@again, @[Waiting(index:, attempt: 1) for index in selecting.ordered(found, all, wanted)]]
    return Ok({...current, found: found, tests: tests, next: 0, pending: current.pending[count..]})
  }
  Ok(current)
}

# Ask for the tokens that the waiting tests need, and give back those that nothing uses.
proc balanced(queue: Queue, running_tests: Int, threads: Int) -> Result[Queue, Error] {
  if let build = queue.build {
    jobserver.give_back(build.pool, queue.held - running_tests)?
    var requests = queue.requests
    while requests.len() < queue.tests.len() - queue.next + queue.pending.len() and running_tests + requests.len() < threads {
      requests += [jobserver.request(build.pool)?]
    }
    return Ok({...queue, held: running_tests, requests: requests})
  }
  Ok(queue)
}

# The build has ended, so tests need no tokens any more. One that this run has stopped has not failed.
proc without_build(queue: Queue, ok: Bool, stopped: Bool) -> Result[Queue, Error] {
  let last = if ok and ! stopped { arrivals(queue)? } else { {...queue, tests: [], next: 0, pending: []} }
  if ok and ! stopped {
    for program in last.build?.waiting ?? [] {
      fail f"the build ended without saying that {program.executable} is finished"
    }
  }
  for request in queue.requests {
    # It can have got its token just now.
    let _ = process.kill(request.pid, signal: "KILL")
  }
  Ok({...last, build: null, requests: [], built: ok or stopped})
}

## Run the tests of `first` in the order of `places`, tell `report` about each result, and return the results in the order they ended. While `building` runs, the wanted tests of each program that it finishes are added, and each test holds one of its tokens. No further test starts when it fails, and a failure that ends the run stops it.
export proc carry_out(
  first: discovery.Found, places: List[Int], wanted: selecting.Wanted, limits: Limits, building: beside.Build?,
) -> Result[Outcome, Error] {
  let {profile, form, common} = limits
  let shown = form == .Human
  var queue = Queue(
    found: first, tests: [Waiting(index:, attempt: 1) for index in places], next: 0, build: building, pending: [], held: 0, requests: [], built: true,
  )
  var results: List[report.Ended] = []
  var active: List[Active] = []
  var stopped = false
  while true {
    queue = fetched(queue, wanted, active.len(), limits.threads)? when ! stopped
    let selection = queue.found.selection
    let allowed = if queue.build == null { limits.threads } else { queue.held }
    while active.len() < allowed and queue.next < queue.tests.len() {
      active += [start(selection, limits, queue.tests[queue.next])?]
      queue = {...queue, next: queue.next + 1}
    }
    if active.is_empty() and queue.build == null {
      break when queue.pending.is_empty()
      continue
    }
    queue = balanced(queue, active.len(), limits.threads)?

    # What ended of the processes that this one adopted. The tests keep their status.
    let _ = unix.reap_child_events()?
    var nearest = time.monotonic()? + nanoseconds(REAP_EVERY)
    for one in active {
      nearest = due(one) when due(one) < nearest
    }
    let left = nearest - time.monotonic()?
    var handles = [@[one.handle for one in active], @queue.requests]
    if let build = queue.build {
      handles += [build.handle]
    }
    let ended = process.wait_timeout(handles, time.millis(if left > 0 { left / NANOSECONDS + 1 } else { 0 }))?
    let now = time.monotonic()?
    if ended == null {
      active = [
        remind(one, now, report.name(selection, one.index), profile, shown)? for one in active
      ]
      continue
    }
    if ended.index >= active.len() {
      let request = ended.index - active.len()
      if request == queue.requests.len() {
        queue = without_build(queue, ended.status.ok, stopped)?
      } else {
        fail "a test could not wait for a token of the build" when ! ended.status.ok
        queue = {...queue, held: queue.held + 1, requests: [@queue.requests[0..request], @queue.requests[request + 1..]]}
      }
      continue
    }
    let one = active[ended.index]
    active = [@active[0..ended.index], @active[ended.index + 1..]]
    # What the test started and left in its group. Nothing is the usual case.
    let _ = unix.kill_process_group(ended.pid, "KILL")
    let failed = one.stopping or ! ended.status.ok
    remember(limits.failed, report.name(selection, one.index))? when failed
    if failed and one.attempt <= profile.retries {
      report.failed_attempt(selection, one.index, one.attempt, profile.retries + 1) when shown
      continue when stopped
      queue = {...queue, tests: [Waiting(index: one.index, attempt: one.attempt + 1), @queue.tests[queue.next..]], next: 0}
      continue
    }
    let result = report.Ended(
      index: one.index, attempts: one.attempt, passed: ! failed, nanoseconds: now - one.started,
      code: ended.status.exit_code() ?? null, signal: ended.status.signal_number() ?? null, timed_out: one.stopping,
      slow: now - one.started >= nanoseconds(profile.slow_after), output: one.output,
    )
    if failed {
      if profile.fail_fast and ! stopped {
        stopped = true
        queue = {...queue, tests: [], next: 0, pending: []}
        if let build = queue.build {
          beside.stop(build)
        }
      }
    } else {
      one.output.stdout.remove()?
      one.output.stderr.remove()?
    }
    if shown {
      report.finished(selection, result, profile.failure_output, common)?
    } else {
      report.finished_json(selection, result, common)?
    }
    results += [result]
  }
  Outcome(selection: queue.found.selection, new: queue.found.new, results:, built: queue.built)
}
