##! Says how to run the test programs of a finished build.
use graph
use launch_model as launch

## A test program and what Cargo would run it with, apart from the variables that this process has. `command` ends with the program. `own_main` says that it does not use the test harness of rustc.
export type Executable = {package: Str, kind: Str, target: Str, command: List[Str], cwd: Str, env: Map[Str], own_main: Bool}

pure directory(search_path: Str) -> Str {
  let cut = search_path.split("=")
  if cut.len() > 1 and cut[0] in ["native", "crate", "dependency", "framework", "all"] { cut[1..].join("=") } else { search_path }
}

proc script_result(file: Str) -> Result[launch.ScriptResult, Error] {
  json.read(Path(file))?.require(launch.ScriptResult)
}

proc executable(program: graph.TestProgram, ambient: Str) -> Result[Executable, Error] {
  var env: Map[Str] = {}
  for file in program.scripts {
    for pair in script_result(file)?.env {
      env[pair.name] = pair.value
    }
  }
  env = {...env, ...program.env}
  for {key, value} in program.defaults {
    env[key] = value when key not in env
  }
  let printed = set.from([entry.path for file in program.searched for entry in script_result(file)?.search_paths])
  let found = [directory(dir) for dir in [entry for entry in printed] |> sort()]
  let below = [dir for dir in found if dir == program.root or dir.starts_with(program.root + "/")]
  env["LD_LIBRARY_PATH"] = [dir for dir in [@below, @program.library_dirs, ambient] if dir != ""].join(":")
  Executable(
    package: program.package, kind: program.kind, target: program.target, command: program.runner.push(program.executable),
    cwd: program.cwd, env:, own_main: program.own_main,
  )
}

## What `programs` need to run. The build must be complete.
export proc executables(programs: List[graph.TestProgram]) -> Result[List[Executable], Error] {
  let ambient = e"LD_LIBRARY_PATH" ?? ""
  for dir in set.from([program.scratch for program in programs if program.scratch != ""]) {
    Path(dir).mkdir(parents: true)?
  }
  [executable(program, ambient)? for program in programs]
}

## Write what `programs` need to run into `out`, and print the path of each.
export proc list(programs: List[Executable], out: Path) -> Result[Unit, Error] {
  out.write_atomic(json.encode(programs)? + "\n")
  for {package, kind, target, command} in programs {
    print f"test {package} {kind} {target}: {command[command.len() - 1]}"
  }
}
