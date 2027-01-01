##! Takes the words after `freight test` apart.
use discovery
use nextest
use running
use selecting
use tables

## What the caller asked for. `base` is the revision that `affected` compares with. `threads` is null when the profile decides, and `shard` is null for every test.
export type Request = {
  project: Str,
  toolchain: Str,
  target_dir: Str,
  wrapper: Str,
  crates: Str,
  jobs: Int?,
  memory_slots: Int?,
  build: List[Str],
  common: List[Str],
  profile: Str,
  filters: List[Str],
  names: List[Str],
  ignored: discovery.Ignored,
  shard: selecting.Shard?,
  threads: Int?,
  retries: Int?,
  fail_fast: Bool?,
  failure_output: nextest.FailureOutput?,
  rounds: Int,
  only_failed: Bool,
  affected: Bool,
  base: Str,
  doc: Bool,
  list: Bool,
  no_run: Bool,
  form: running.Form,
}

const NONE = Request(
  project: "", toolchain: "", target_dir: "", wrapper: "", crates: "", jobs: null, memory_slots: null, build: [], common: [], profile: "default",
  filters: [], names: [], ignored: .Skip, shard: null, threads: null, retries: null, fail_fast: null, failure_output: null,
  rounds: 1, only_failed: false, affected: false, base: "origin/HEAD", doc: false, list: false, no_run: false, form: .Human,
)

const VALUED = [
  "--project", "--toolchain", "--target-dir", "--wrapper", "--crates", "--build-jobs", "--cargo-profile", "--profile", "-P", "-E", "--filterset",
  "--run-ignored", "--partition", "--test-threads", "-j", "--retries", "--failure-output", "--stress", "--format", "--base", "--memory-mib", "--job-memory-mib",
]
# Those that add up when they are given more than once.
const ADDED = ["-E", "--filterset"]
# The build's options that select packages and programs, and those that change how they are compiled.
const SELECTING = ["-p", "--package", "--bin", "--test"]
const COMPILING = ["--target", "--features", "-F", "-Z"]
const SELECTING_ALONE = ["--workspace", "--lib", "--bins", "--tests"]

# Those of this command that a repeated run needs as well.
const REPEATED = ["--project", "--toolchain", "--target-dir", "--wrapper", "--crates", "--profile", "-P", "--memory-mib", "--job-memory-mib"]

# What only programs with tests of their own can do. Rustdoc has its own way to build and choose the examples.
const NOT_FOR_DOC = [
  "-E", "--filterset", "--failed", "--partition", "--stress", "--retries", "--no-run", "--lib", "--bins", "--bin", "--tests", "--test",
]

const SHARD = rx"^slice:([0-9]+)/([0-9]+)$"

pure number(option: Str, value: Str, least: Int) -> Result[Int, Error] {
  let found = value.parse_uint() ?? -1
  return Err(tables.PlanError.Malformed(f"{option} {value}")) when found < least
  found
}

pure shard(value: Str) -> Result[selecting.Shard, Error] {
  let parts = SHARD.captures(value)
  return Err(tables.unsupported(f"--partition {value}; it takes slice:INDEX/COUNT")) when parts.is_empty()
  let count = number("--partition", parts[2], 1)?
  let index = number("--partition", parts[1], 1)?
  return Err(tables.PlanError.Malformed(f"--partition {value}")) when index > count
  selecting.Shard(index:, count:)
}

pure with_value(before: Request, option: Str, value: Str) -> Result[Request, Error] {
  match option {
    "--project" => {...before, project: value}
    "--toolchain" => {...before, toolchain: value}
    "--target-dir" => {...before, target_dir: value}
    "--wrapper" => {...before, wrapper: value}
    "--crates" => {...before, crates: value}
    "--build-jobs" => {...before, jobs: number(option, value, 1)?}
    "--cargo-profile" => {
      ...before, build: [@before.build, "--profile", value], common: [@before.common, option, value],
    }
    "--profile" => {...before, profile: value}
    "-P" => {...before, profile: value}
    "-E" => {...before, filters: before.filters.push(value)}
    "--filterset" => {...before, filters: before.filters.push(value)}
    "--run-ignored" => {...before, ignored: value.require(discovery.Ignored)?}
    "--partition" => {...before, shard: shard(value)?}
    "--test-threads" => {...before, threads: number(option, value, 1)?}
    "-j" => {...before, threads: number(option, value, 1)?}
    "--retries" => {...before, retries: number(option, value, 0)?}
    "--failure-output" => {...before, failure_output: value.require(nextest.FailureOutput)?}
    "--base" => {...before, affected: true, base: value}
    "--stress" => {...before, rounds: number(option, value, 1)?}
    else => {...before, form: value.require(running.Form)?}
  }
}

## Whether the build covers every test program of the workspace.
export pure whole_workspace(request: Request) -> Bool {
  [word for word in request.build if word in SELECTING or word in SELECTING_ALONE] == ["--workspace"]
}

## Apply the caller's optional per-job memory reservation to an existing concurrency limit.
export pure cap(request: Request, limit: Int) -> Int {
  if let slots = request.memory_slots { if slots < limit { slots } else { limit } } else { limit }
}

## Read the arguments. Those that Freight's builds know go to the build, a word without a dash is part of a test's name, and anything else is an error.
export pure parse(words: List[Str]) -> Result[Request, Error] {
  var request = NONE
  var given: List[Str] = []
  var options: List[Str] = []
  var memory: Int? = null
  var reservation: Int? = null
  var index = 0
  while index < words.len() {
    let word = words[index]
    let cut = if word.starts_with("-Z") and word != "-Z" { ["-Z", word.byte_slice(2)] } else { word.split("=", maxsplit: 1) }
    let option = cut[0]
    index += 1
    if ! option.starts_with("-") {
      request = {...request, names: request.names.push(words[index - 1])}
      continue
    }
    options += [option]
    let attached = cut.len() > 1
    if attached and option not in VALUED and option not in SELECTING and option not in COMPILING {
      return Err(tables.PlanError.Malformed(f"{words[index - 1]}: {option} takes no value"))
    }
    match option {
      "--failed" => { request = {...request, only_failed: true} }
      "--affected" => { request = {...request, affected: true} }
      "--doc" => { request = {...request, doc: true, build: request.build.push(option)} }
      "--list" => { request = {...request, list: true} }
      "--no-run" => { request = {...request, no_run: true} }
      "--no-fail-fast" => { request = {...request, fail_fast: false} }
      "--fail-fast" => { request = {...request, fail_fast: true} }
      else => {
        if option not in VALUED and option not in SELECTING and option not in COMPILING {
          request = {...request, build: request.build.push(option)}
          if option not in SELECTING_ALONE {
            request = {...request, common: request.common.push(option)}
          }
          continue
        }
        var value = ""
        if attached {
          value = cut[1]
        } else if index < words.len() {
          value = words[index]
          index += 1
        }
        return Err(tables.PlanError.Malformed(f"{option} needs a value")) when value == ""
        if option in VALUED {
          let full = match option { "-P" => "--profile", "-j" => "--test-threads", else => option }
          return Err(tables.PlanError.Malformed(f"{full} is given twice")) when full in given
          given += [full] when option not in ADDED
          if option == "--memory-mib" {
            memory = number(option, value, 1)?
          } else if option == "--job-memory-mib" {
            reservation = number(option, value, 1)?
          } else {
            request = with_value(request, option, value)?
          }
          if option in REPEATED {
            request = {...request, common: [@request.common, option, value]}
          }
          continue
        }
        request = {...request, build: [@request.build, option, value]}
        if option in COMPILING {
          request = {...request, common: [@request.common, option, value]}
        }
      }
    }
  }
  if let total = memory {
    guard let per_job = reservation else { return Err(tables.PlanError.Malformed("--memory-mib requires --job-memory-mib")) }
    guard total >= per_job else { return Err(tables.PlanError.Malformed("--memory-mib must cover one --job-memory-mib reservation")) }
    request = {...request, memory_slots: total / per_job}
  } else if reservation != null {
    return Err(tables.PlanError.Malformed("--job-memory-mib requires --memory-mib"))
  }
  if request.doc {
    for option in options {
      return Err(tables.unsupported(f"{option} with --doc")) when option in NOT_FOR_DOC
    }
    for name in request.names {
      return Err(tables.unsupported(f"the name '{name}' with --doc, because rustdoc takes it apart at spaces")) when " " in name
    }
  }
  # A change is looked for in every package unless some are named.
  if request.affected and true not in [word in SELECTING or word in SELECTING_ALONE for word in request.build] {
    request = {...request, build: request.build.push("--workspace")}
  }
  request
}
