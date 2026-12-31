##! Finds the tests of built programs by asking each program, as nextest does.
use filterset
use history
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
  own_main: Bool,
}

## A test of the program at this place in the list of programs.
export type Test = {program: Int, name: Str, ignored: Bool}

## Which tests to take: all but the ignored ones, only those, or both.
export enum Ignored: Str { Skip = "default", Only = "only", Take = "all" }

## What a run takes. `skipped` counts the tests that it leaves out.
export type Selection = {programs: List[Program], tests: List[Test], skipped: Int}

## A selection, and the listings that were not known before.
export type Found = {selection: Selection, new: Map[history.Listing]}

type Answer = {listing: history.Listing, known: Bool}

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
  if built.kind != "doc" {
    environment["NEXTEST"] = b"1"
    environment["NEXTEST_EXECUTION_MODE"] = b"process-per-test"
  }
  let id = match built.kind {
    "lib" => built.package
    "test" => f"{built.package}::{built.target}"
    else => f"{built.package}::{built.kind}/{built.target}"
  }
  let own = match built.kind { "lib" => ["--lib"], "doc" => ["--doc"], else => [f"--{built.kind}", built.target] }
  Program(
    id:, package: built.package, binary: built.target, selection: ["-p", built.package, @own], command: built.command,
    cwd: Path(built.cwd), env: environment, own_main: built.own_main,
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

# Changes with everything that the answer can depend on: a replaced or edited file has another inode or change time.
proc state_of(program: Program) -> Result[Str, Error] {
  let file = fs.stat(Path(program.command[program.command.len() - 1]), follow_symlinks: true)?
  let variables = [f"{key}={value.hex()}" for {key, value} in program.env] |> sort()
  let parts = [
    f"{file.dev} {file.ino} {file.size} {file.mtime_ns} {file.ctime_ns}", program.cwd.display(), @program.command, "", @variables,
  ]
  hash.sha256(bytes.from_text(json.encode(parts)?)).hex()
}

proc answer(program: Program, known: Map[history.Listing]) -> Result[Answer, Error] {
  let state = state_of(program)?
  let before = known.get(program.id) ?? history.Listing(state: "", cases: [])
  # Rustc's harness has the tests compiled in. Another main can read them from files that Freight does not know.
  return Ok(Answer(listing: before, known: true)) when before.state == state and ! program.own_main

  let ignored = set.from(listed(program, ["--ignored"])?)
  let names = set.from([@listed(program, [])?, @[name for name in ignored]])
  let cases = [history.Case(name:, ignored: name in ignored) for name in [name for name in names] |> sort()]
  let listing = history.Listing(state:, cases:)
  Ok(Answer(listing:, known: listing == before))
}

# Nextest's order, which a shard depends on: a package's library, its test programs, then the others by kind.
pure place(program: Program) -> Str {
  let own = program.id[program.package.count_chars()..]
  f"{program.package} {if own == "" { 0 } else if "/" in own { 2 } else { 1 }}{own}"
}

## Take the tests that the filter takes. With `names` a test must also contain one of them. Asks up to `jobs` programs at once for their tests, but no program with rustc's harness that is as `known` has it.
export proc select(
  programs: List[Program], filter: filterset.Filter, names: List[Str], ignored: Ignored, jobs: Int, known: Map[history.Listing],
) -> Result[Found, Error] {
  let ordered = programs |> sort-by { |program| place(program) }
  let wanted = [
    index for index in range(ordered.len())
    if filterset.may_take(filter, ordered[index].package, ordered[index].binary)
  ]
  let answers = wanted |> par-map(jobs:) { |index| answer(ordered[index], known)? }
  var tests: List[Test] = []
  var skipped = 0
  var new: Map[history.Listing] = {}
  for at, index in wanted {
    let program = ordered[index]
    let {listing, known: unchanged} = answers[at]
    new[program.id] = listing when ! unchanged
    for case in listing.cases {
      let subject = filterset.Subject(package: program.package, binary: program.binary, test: case.name)
      let state = match ignored { Skip => ! case.ignored, Only => case.ignored, Take => true }
      let named = names.is_empty() or ! [name for name in names if name in case.name].is_empty()
      if state and named and filterset.takes(filter, subject) {
        tests += [Test(program: index, name: case.name, ignored: case.ignored)]
      } else {
        skipped += 1
      }
    }
  }
  Found(selection: Selection(programs: ordered, tests:, skipped:), new:)
}
