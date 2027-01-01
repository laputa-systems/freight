##! Tells a person or a program how tests ended.
use discovery
use nextest

## The files that take what one run of a test prints.
export type Output = {stdout: Path, stderr: Path}

## How the last run of a test ended. `code` or `signal` is null when the test ended the other way, and both when rustdoc ran it and does not say.
export type Ended = {
  index: Int, attempts: Int, passed: Bool, nanoseconds: Int, code: Int?, signal: Int?, timed_out: Bool, slow: Bool, output: Output,
}

type Summary = {kind: Str, passed: Int, failed: Int, flaky: Int, slow: Int, skipped: Int, unstarted: Int, milliseconds: Int}

## What a run came to, for its last line.
export type Totals = {results: List[Ended], skipped: Int, unstarted: Int, nanoseconds: Int}

# A flaky test passed when it ran again.
enum Outcome: Str { Passed = "passed", Flaky = "flaky", Failed = "failed", TimedOut = "timed-out" }

const PANIC = rx"panicked at ([^\n]*[^\n:]):?\n"
# Bytes of each stream that a report quotes from its end.
const QUOTED = 8192

## A test's full name, which starts with that of its program.
export pure name(selection: discovery.Selection, index: Int) -> Str {
  let test = selection.tests[index]
  f"{selection.programs[test.program].id} {test.name}"
}

pure seconds(nanoseconds: Int) -> Str {
  let milliseconds = nanoseconds / 1000000
  let rest = f"{1000 + milliseconds % 1000}"
  f"{milliseconds / 1000}.{rest[1..4]}s"
}

pure outcome(result: Ended) -> Outcome {
  if result.passed {
    if result.attempts > 1 { .Flaky } else { .Passed }
  } else if result.timed_out {
    .TimedOut
  } else {
    .Failed
  }
}

pure signal_name(number: Int) -> Str {
  let found = [signal.name for signal in process.signals() if signal.number == number]
  if found.is_empty() { f"{number}" } else { f"SIG{found[0]}" }
}

pure ending(result: Ended) -> Str {
  if result.timed_out {
    f"stopped at its time limit after {seconds(result.nanoseconds)}"
  } else if let signal = result.signal {
    f"ended by {signal_name(signal)}"
  } else if let code = result.code {
    f"exit status {code}"
  } else {
    "failed"
  }
}

proc tail(file: Path) -> Result[Str, Error] {
  let all = file.read_bytes()?
  let size = all.len()
  if size > QUOTED { "[...]" + all[size - QUOTED..].decode_lossy() } else { all.decode_lossy() }
}

# The words that build only this test's program and run only this test. `common` are the arguments that change how it is built.
pure again(selection: discovery.Selection, index: Int, common: List[Str]) -> Str {
  let test = selection.tests[index]
  let program = selection.programs[test.program]
  let ignored = if test.ignored { ["--run-ignored", "only"] } else { [] }
  # Rustdoc takes a name apart at spaces, so this is the item that has the example, or the file.
  let only = if "--doc" in program.selection {
    let parts = test.name.split(" - ")
    let item = parts[parts.len() - 1].split(" (line ")[0]
    [if item.starts_with("(line ") { parts[0] } else { item }]
  } else {
    ["-E", f"test(={test.name})"]
  }
  let words = ["freight", "test", @common, @program.selection, @ignored, @only]
  [if rx"^[A-Za-z0-9_./=:,+@-]+$".matches(word) { word } else { "'" + word.replace("'", with: "'\\''") + "'" } for word in words].join(" ")
}

proc failure(selection: discovery.Selection, result: Ended, common: List[Str]) -> Result[Str, Error] {
  let stdout = tail(result.output.stdout)?
  let stderr = tail(result.output.stderr)?
  var lines = [f"--- {name(selection, result.index)}: {ending(result)}"]
  for {title, text} in [{title: "stdout", text: stdout}, {title: "stderr", text: stderr}] {
    if text.trim() != "" {
      lines += [f"{title}:", text.trim_end()]
    }
  }
  [@lines, f"output: {result.output.stdout}, {result.output.stderr}", f"again:  {again(selection, result.index, common)}", ""].join("\n")
}

## Say that a test is still running after a while.
export proc slow(test: Str, nanoseconds: Int) [io] {
  eprint f"    SLOW [>{seconds(nanoseconds)}] {test}"
}

## Say that a failed test runs again.
export proc failed_attempt(selection: discovery.Selection, index: Int, attempt: Int, attempts: Int) [io] {
  eprint f"   RETRY [{attempt} of {attempts} failed] {name(selection, index)}"
}

pure row(selection: discovery.Selection, result: Ended) -> Str {
  let word = match outcome(result) { Passed => "PASS", Flaky => "FLAKY", TimedOut => "TIMEOUT", Failed => "FAIL" }
  let padding = "        "[word.count_chars()..]
  f"{padding}{word} [{seconds(result.nanoseconds)}] {name(selection, result.index)}"
}

## Report a failure as soon as it is there. `common` are the build's arguments for the command that repeats it.
export proc finished(
  selection: discovery.Selection, result: Ended, wanted: nextest.FailureOutput, common: List[Str],
) -> Result[Unit, Error] {
  return Ok() when result.passed
  eprint (row(selection, result))
  if wanted == nextest.Immediate or wanted == nextest.Both {
    eprint (failure(selection, result, common)?)
  }
  if wanted == nextest.Never {
    eprint f"again:  {again(selection, result.index, common)}"
  }
}

pure listed(result: Ended, level: nextest.Level) -> Bool {
  match level {
    nextest.None => false
    nextest.Fail => ! result.passed
    nextest.Retry => ! result.passed or result.attempts > 1
    nextest.Slow => ! result.passed or result.attempts > 1 or result.slow
    nextest.Pass => true
    nextest.Skip => true
    nextest.All => true
  }
}

pure count(results: List[Ended], wanted: Outcome) -> Int {
  [result for result in results if outcome(result) == wanted].len()
}

pure summary(totals: Totals) -> Summary {
  let {results, skipped, unstarted, nanoseconds} = totals
  let passed = [result for result in results if result.passed].len()
  Summary(
    kind: "summary", passed:, failed: results.len() - passed, flaky: count(results, .Flaky),
    slow: [result for result in results if result.passed and result.slow].len(), skipped:, unstarted:, milliseconds: nanoseconds / 1000000,
  )
}

## Write the end of the report: the last line, and before it what the profile wants repeated.
export proc summarize(
  selection: discovery.Selection, totals: Totals, profile: nextest.Profile, common: List[Str],
) -> Result[Unit, Error] {
  if profile.failure_output == nextest.Final or profile.failure_output == nextest.Both {
    for result in totals.results {
      eprint (failure(selection, result, common)?) when ! result.passed
    }
  }
  let {passed, failed, flaky, slow: late, skipped, unstarted, milliseconds} = summary(totals)
  let extra = [f"{part.count} {part.word}" for part in [{count: late, word: "slow"}, {count: flaky, word: "flaky"}] if part.count > 0]
  let detail = if extra.is_empty() { "" } else { f" ({extra.join(", ")})" }
  let left = if unstarted > 0 { f", {unstarted} not started" } else { "" }
  eprint f" Summary [{seconds(milliseconds * 1000000)}] {passed + failed} {if passed + failed == 1 { "test" } else { "tests" }}: {passed} passed{detail}, {failed} failed, {skipped} skipped{left}"
  for result in totals.results {
    eprint (row(selection, result)) when listed(result, profile.final_level)
  }
}

## Print a result as one JSON object on one line. What a failed test printed is cut to its end.
export proc finished_json(selection: discovery.Selection, result: Ended, common: List[Str]) -> Result[Unit, Error] {
  let test = selection.tests[result.index]
  let {id, package} = selection.programs[test.program]
  let common_fields = {
    kind: "test", id: id, package: package, test: test.name, outcome: outcome(result), attempts: result.attempts,
    milliseconds: result.nanoseconds / 1000000,
  }
  if result.passed {
    print (json.encode(common_fields)?)
    return Ok()
  }
  let stderr = tail(result.output.stderr)?
  let place = PANIC.captures(stderr)
  let panic: Str? = if place.is_empty() { null } else { place[1] }
  let signal: Str? = if let number = result.signal { signal_name(number) } else { null }
  print (json.encode({
    ...common_fields, code: result.code, signal: signal, panic: panic, stdout: tail(result.output.stdout)?,
    stderr: stderr, files: [result.output.stdout.display(), result.output.stderr.display()],
    again: again(selection, result.index, common),
  })?)
}

## Print the totals as one JSON object.
export proc summarize_json(totals: Totals) -> Result[Unit, Error] {
  print (json.encode(summary(totals))?)
}

pure escaped(text: Str) -> Str {
  let allowed = rx"[^\x{9}\x{a}\x{d}\x{20}-\x{d7ff}\x{e000}-\x{fffd}\x{10000}-\x{10ffff}]".replace(text, with: "")
  allowed.replace("&", with: "&amp;").replace("<", with: "&lt;").replace(">", with: "&gt;").replace("\"", with: "&quot;")
}

## Write the results as JUnit XML, laid out as nextest does.
export proc junit(selection: discovery.Selection, totals: Totals, file: Path) -> Result[Unit, Error] {
  var suites: Map[List[Str]] = {}
  var failures: Map[Int] = {}
  for result in totals.results {
    let test = selection.tests[result.index]
    let id = selection.programs[test.program].id
    var inner = ""
    if ! result.passed {
      let stdout = escaped(tail(result.output.stdout)?)
      let stderr = escaped(tail(result.output.stderr)?)
      let kind = if result.timed_out { "test timeout" } else { "test failure" }
      inner = f"<failure type=\"{kind}\" message=\"{escaped(ending(result))}\">{stderr}</failure><system-out>{stdout}</system-out><system-err>{stderr}</system-err>"
      failures[id] = (failures.get(id) ?? 0) + 1
    } else if result.attempts > 1 {
      inner = f"<flakyFailure type=\"test failure\" message=\"passed in attempt {result.attempts}\"/>"
    }
    let no_cases: List[Str] = []
    suites[id] = (suites.get(id) ?? no_cases).push(
      f"    <testcase name=\"{escaped(test.name)}\" classname=\"{escaped(id)}\" time=\"{seconds(result.nanoseconds)[0..-1]}\">{inner}</testcase>",
    )
  }
  let sum = summary(totals)
  var lines = [
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
    f"<testsuites name=\"freight-test\" tests=\"{totals.results.len()}\" failures=\"{sum.failed}\" errors=\"0\" time=\"{seconds(totals.nanoseconds)[0..-1]}\">",
  ]
  for {key: id, value: cases} in suites {
    lines += [
      f"  <testsuite name=\"{escaped(id)}\" tests=\"{cases.len()}\" disabled=\"0\" errors=\"0\" failures=\"{failures.get(id) ?? 0}\">",
      @cases, "  </testsuite>",
    ]
  }
  file.parent().mkdir(parents: true)?
  file.write_atomic([@lines, "</testsuites>", ""].join("\n"))?
}
