##! Finds the tests of built programs by asking each program, as nextest does.
use filterset
use tests as test_programs

## A test program could not say which tests it has.
export error DiscoveryError = Failed | Malformed

## A test program. `id` is nextest's name for it, and `selection` the arguments that build only this one.
export type Program = {
  id: Str,
  package: Str,
  binary: Str,
  selection: List[Str],
  command: List[Str],
  cwd: Path,
  env: Map[Bytes],
}

## A test of the program at this place in the list of programs.
export type Test = {program: Int, name: Str, ignored: Bool}

## Which tests to take: all but the ignored ones, only those, or both.
export enum Ignored: Str { Skip = "default", Only = "only", Take = "all" }

## What a run takes. `skipped` counts the tests that it leaves out.
export type Selection = {programs: List[Program], tests: List[Test], skipped: Int}

# Variables of the runner itself, which a test must not see.
const OWN = ["XSH_MODULE_PATH"]

## Describe a built program for the runner. `ambient` are the variables of this process.
export pure program(built: test_programs.Executable, ambient: Map[Bytes]) -> Program {
  var environment = ambient
  for name in OWN {
    environment = environment.remove(name)
  }
  for {key, value} in built.env {
    environment[key] = bytes.from_text(value)
  }
  environment["NEXTEST"] = b"1"
  environment["NEXTEST_EXECUTION_MODE"] = b"process-per-test"
  let id = match built.kind {
    "lib" => built.package
    "test" => f"{built.package}::{built.target}"
    else => f"{built.package}::{built.kind}/{built.target}"
  }
  let own = match built.kind { "lib" => ["--lib"], else => [f"--{built.kind}", built.target] }
  Program(
    id:, package: built.package, binary: built.target, selection: ["-p", built.package, @own], command: built.command,
    cwd: Path(built.cwd), env: environment,
  )
}

proc listed(program: Program, options: List[Str]) -> Result[List[Str], Error] {
  let command = [@program.command, "--list", "--format", "terse", @options]
  let answer = process.capture(process.command_argv(command[0], command, cwd: program.cwd, env: program.env, env_clear: true))?
  if ! answer.status.ok {
    return Err(DiscoveryError.Failed(f"{program.id} exited {answer.status.shell_code()?} when asked for its tests: {answer.stderr.decode_lossy().trim()}"))
  }
  var names: List[Str] = []
  for line in answer.stdout.utf8()?.lines() {
    continue when line == ""
    let parts = line.split(": ")
    let kind = parts[parts.len() - 1]
    if parts.len() < 2 or kind not in ["test", "benchmark"] {
      return Err(DiscoveryError.Malformed(f"{program.id} answered '{line}' when asked for its tests; a program with its own main must understand --list --format terse"))
    }
    names += [parts[0..parts.len() - 1].join(": ")]
  }
  names
}

proc tests_of(program: Program, index: Int) -> Result[List[Test], Error] {
  let ignored = set.from(listed(program, ["--ignored"])?)
  let names = set.from([@listed(program, [])?, @[name for name in ignored]])
  Ok([Test(program: index, name:, ignored: name in ignored) for name in [name for name in names] |> sort()])
}

# Nextest's order, which a shard depends on: a package's library, its test programs, then the others by kind.
pure place(program: Program) -> Str {
  let own = program.id[program.package.count_chars()..]
  f"{program.package} {if own == "" { 0 } else if "/" in own { 2 } else { 1 }}{own}"
}

## Ask up to `jobs` programs at once for their tests, and take those that the filter takes. With `names` a test must also contain one of them.
export proc select(
  programs: List[Program], filter: filterset.Filter, names: List[Str], ignored: Ignored, jobs: Int,
) -> Result[Selection, Error] {
  let ordered = programs |> sort-by { |program| place(program) }
  let wanted = [
    index for index in range(ordered.len())
    if filterset.may_take(filter, ordered[index].package, ordered[index].binary)
  ]
  let found = wanted |> par-map(jobs:) { |index| tests_of(ordered[index], index)? }
  var tests: List[Test] = []
  var skipped = 0
  for test in found |> flat-map { |tests| tests } {
    let program = ordered[test.program]
    let subject = filterset.Subject(package: program.package, binary: program.binary, test: test.name)
    let state = match ignored { Skip => ! test.ignored, Only => test.ignored, Take => true }
    let named = names.is_empty() or ! [name for name in names if name in test.name].is_empty()
    if state and named and filterset.takes(filter, subject) {
      tests += [test]
    } else {
      skipped += 1
    }
  }
  Selection(programs: ordered, tests:, skipped:)
}
