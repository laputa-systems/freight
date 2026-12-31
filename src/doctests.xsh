##! Tests the examples in the documentation of libraries, as `cargo test --doc` does.
use discovery
use nextest
use report
use running

## Rustdoc could not say how the examples of a library end.
export error DoctestError = Failed

## How to run them. `threads` examples run at once. `outputs` is an empty directory for what they print. With `list` they are only looked for. `common` are the build's arguments, for the command that repeats a failure.
export type Limits = {
  names: List[Str], ignored: discovery.Ignored, list: Bool, threads: Int, profile: nextest.Profile, outputs: Path, form: running.Form,
  common: List[Str],
}

## The examples and how each ended.
export type Outcome = {selection: discovery.Selection, results: List[report.Ended]}

# What a line of rustdoc's test harness says. Lines about a whole run have no name.
type Line = {event: Str?, name: Str?, ignore: Bool?, exec_time: Float?, stdout: Str?, filtered_out: Int?}

pure harness_words(limits: Limits) -> List[Str] {
  let ignored = match limits.ignored {
    discovery.Skip => []
    discovery.Only => ["--ignored"]
    discovery.Take => ["--include-ignored"]
  }
  let words = [
    "-Zunstable-options", "--format=json", "--report-time", f"--test-threads={limits.threads}", @ignored,
    @if limits.list { ["--list"] } else { [] }, @limits.names,
  ]
  [part for word in words for part in ["--test-args", word]]
}

proc lines(program: discovery.Program, limits: Limits) -> Result[List[Line], Error] {
  let command = [@program.command, @harness_words(limits)]
  let done = process.capture(process.command_argv(command[0], command, cwd: program.cwd, env: program.env, env_clear: true))?
  # A procedural macro can print something between them.
  let found = [json.decode(line)?.require(Line)? for line in done.stdout.decode_lossy().lines() if line.starts_with("{ \"type\":")]
  if ! done.status.ok and "failed" not in [line.event ?? "" for line in found if line.name != null] {
    return Err(DoctestError.Failed(f"rustdoc could not test the documentation of {program.package}:\n{done.stderr.decode_lossy().trim_end()}"))
  }
  found
}

## Test the examples of `programs`, one library after another as Cargo does, and report how each ends.
export proc carry_out(programs: List[discovery.Program], limits: Limits) -> Result[Outcome, Error] {
  var tests: List[discovery.Test] = []
  var results: List[report.Ended] = []
  var skipped = 0
  for index, program in programs {
    let before = results.len()
    for line in lines(program, limits)? {
      skipped += line.filtered_out ?? 0
      let name = line.name ?? ""
      let event = line.event ?? ""
      let is_ignored = line.ignore ?? false
      if event == "ignored" or (is_ignored and limits.ignored == discovery.Skip) {
        skipped += 1
        continue
      }
      # A timeout only says that the example runs for long.
      continue when name == "" or event in ["started", "timeout"]
      return Err(DoctestError.Failed(f"rustdoc says '{event}' about {name}, which Freight does not know")) unless event in ["discovered", "ok", "failed"]

      let place = tests.len()
      tests += [discovery.Test(program: index, name:, ignored: is_ignored or limits.ignored == discovery.Only)]
      continue when event == "discovered"

      let output = report.Output(stdout: limits.outputs / f"{place}.stdout", stderr: limits.outputs / f"{place}.stderr")
      if event == "failed" {
        output.stdout.write(line.stdout ?? "")?
        output.stderr.write("")?
      }
      results += [
        report.Ended(
          index: place, attempts: 1, passed: event == "ok", nanoseconds: ((line.exec_time ?? 0.0) * 1000000000.0).round()?, code: null,
          signal: null, timed_out: false, slow: false, output:,
        ),
      ]
    }
    let ended = results[before..]
    let selection = discovery.Selection(programs:, tests:, skipped:)
    for result in ended {
      if limits.form == .Json {
        report.finished_json(selection, result, limits.common)?
      } else {
        report.finished(selection, result, limits.profile.failure_output, limits.common)?
      }
    }
    break when limits.profile.fail_fast and false in [result.passed for result in ended]
  }
  Outcome(selection: discovery.Selection(programs:, tests:, skipped:), results:)
}
