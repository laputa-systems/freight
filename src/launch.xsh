##! Runs one task's compiler or build script. It adds what is known only when the task's build scripts have run, and records what the task read.
use jobserver
use launch_model as model

## A build script printed something that Cargo rejects.
error LaunchError = Instruction | Failed

const SINGLE_COLON_INSTRUCTIONS = [
  "rustc-flags", "rustc-link-lib", "rustc-link-search", "rustc-link-arg-cdylib", "rustc-cdylib-link-arg",
  "rustc-link-arg-bins", "rustc-link-arg-bin", "rustc-link-arg-tests", "rustc-link-arg-benches",
  "rustc-link-arg-examples", "rustc-link-arg", "rustc-cfg", "rustc-check-cfg", "rustc-env", "warning",
  "rerun-if-changed", "rerun-if-env-changed",
]

const COLOUR = rx"\x1b\[[0-9;]*m"

type Instructions = {
  result: model.ScriptResult,
  rerun_paths: List[Str],
  rerun_env: List[Str],
  warnings: List[Str],
  errors: List[Str],
}

type Message = {rendered: Str?}

pure split_once(text: Str) -> Result[model.Pair, Error] {
  let parts = text.split("=")
  if parts.len() < 2 {
    return Err(LaunchError.Instruction(f"build-script instruction without '=': {text}"))
  }
  model.Pair(name: parts[0], value: parts[1..].join("="))
}

pure search_dir(value: Str) -> Str {
  for kind in ["native", "crate", "dependency", "framework", "all"] {
    if value.starts_with(kind + "=") {
      return value.split("=")[1..].join("=")
    }
  }
  value
}

pure below(path: Str, dir: Str) -> Bool {
  path == dir or path.starts_with(dir + "/")
}

pure search_path(value: Str, out_dir: Str) -> model.SearchPath {
  model.SearchPath(path: value, inside: below(search_dir(value), out_dir))
}

pure flag_pairs(value: Str) -> Result[List[model.Pair], Error] {
  let words = value.words()
  var pairs: List[model.Pair] = []
  var index = 0
  while index < words.len() {
    let word = words[index]
    let flag = if word.starts_with("-l") { "-l" } else { "-L" }
    if ! word.starts_with(flag) {
      return Err(LaunchError.Instruction(f"only -l and -L are allowed in rustc-flags: {value}"))
    }
    if word == flag {
      index += 1
      if index == words.len() {
        return Err(LaunchError.Instruction(f"flag without a value in rustc-flags: {value}"))
      }
      pairs += [model.Pair(name: flag, value: words[index])]
    } else {
      pairs += [model.Pair(name: flag, value: word.replace(flag, with: ""))]
    }
    index += 1
  }
  pairs
}

pure instruction(line: Str) -> Result[model.Pair?, Error] {
  if line.starts_with("cargo::") {
    let pair = split_once(line.split("cargo::")[1..].join("cargo::"))?
    return if pair.name == "metadata" { model.Pair(name: "metadata", value: pair.value) } else { pair }
  }
  if ! line.starts_with("cargo:") {
    return null
  }
  let data = line.split("cargo:")[1..].join("cargo:")
  if data.split("=")[0] in SINGLE_COLON_INSTRUCTIONS and "=" in data {
    return split_once(data)?
  }
  model.Pair(name: "metadata", value: data)
}

pure read_instructions(stdout: Str, spec: model.ScriptSpec) -> Result[Instructions, Error] {
  var search_paths: List[model.SearchPath] = []
  var libraries: List[Str] = []
  var link_arguments: List[model.LinkArgument] = []
  var cfgs: List[Str] = []
  var check_cfgs: List[Str] = []
  var env: List[model.Pair] = []
  var metadata: List[model.Pair] = []
  var rerun_paths: List[Str] = []
  var rerun_env: List[Str] = []
  var warnings: List[Str] = []
  var errors: List[Str] = []
  for line in stdout.lines() {
    let found = instruction(line.trim())?
    guard let {name, value: raw} = found else { continue }
    let value = raw.trim_end()
    match name {
      "rustc-flags" => {
        for pair in flag_pairs(value)? {
          if pair.name == "-l" { libraries += [pair.value] } else { search_paths += [search_path(pair.value, spec.out_dir)] }
        }
      }
      "rustc-link-lib" => { libraries += [value] }
      "rustc-link-search" => { search_paths += [search_path(value, spec.out_dir)] }
      "rustc-link-arg-cdylib" => { link_arguments += [model.LinkArgument(applies: "cdylib", value:)] }
      "rustc-cdylib-link-arg" => { link_arguments += [model.LinkArgument(applies: "cdylib", value:)] }
      "rustc-link-arg-bins" => {
        if spec.bins.is_empty() {
          return Err(LaunchError.Instruction(f"{name} in a package without a bin target"))
        }
        link_arguments += [model.LinkArgument(applies: "bin", value:)]
      }
      "rustc-link-arg-bin" => {
        let pair = split_once(value)?
        if pair.name not in spec.bins {
          return Err(LaunchError.Instruction(f"{name} for the unknown bin target {pair.name}"))
        }
        link_arguments += [model.LinkArgument(applies: f"bin={pair.name}", value: pair.value)]
      }
      "rustc-link-arg-tests" => { link_arguments += [model.LinkArgument(applies: "test", value:)] }
      "rustc-link-arg-examples" => { link_arguments += [model.LinkArgument(applies: "example", value:)] }
      "rustc-link-arg" => { link_arguments += [model.LinkArgument(applies: "all", value:)] }
      "rustc-cfg" => { cfgs += [value] }
      "rustc-check-cfg" => { check_cfgs += [value] }
      "rustc-env" => {
        let pair = split_once(value)?
        if pair.name == "RUSTC_BOOTSTRAP" { warnings += ["RUSTC_BOOTSTRAP cannot be set"] } else { env += [pair] }
      }
      "warning" => { warnings += [value] }
      "error" => { errors += [value] }
      "rerun-if-changed" => { rerun_paths += [value] }
      "rerun-if-env-changed" => { rerun_env += [value] }
      "metadata" => { metadata += [split_once(value)?] }
      else => { return Err(LaunchError.Instruction(f"unsupported build-script instruction '{name}'")) }
    }
  }
  Instructions(
    result: model.ScriptResult(search_paths:, libraries:, link_arguments:, cfgs:, check_cfgs:, env:, metadata:),
    rerun_paths:, rerun_env:, warnings:, errors:,
  )
}

proc read_result(file: Str) -> Result[model.ScriptResult, Error] {
  json.read(Path(file))?.require(model.ScriptResult)
}

proc plugin_dirs(plugins: List[Str], target_dir: Str) -> Result[List[Str], Error] {
  var dirs: List[Str] = []
  for file in plugins {
    let result = read_result(file)?
    dirs += [search_dir(entry.path) for entry in result.search_paths if below(search_dir(entry.path), target_dir)]
  }
  dirs
}

## The environment a command starts with: what the launcher inherited without what Freight added for the launcher.
proc child_env() [env, error] -> Result[Map[Bytes], Error] {
  var inherited: Map[Bytes] = {}
  for entry in env.entries()? {
    let name = entry.name.utf8()?
    if name not in ["FREIGHT_JOBS", "FREIGHT_JOBSERVER", "FREIGHT_LIBRARY_PATH", "FREIGHT_PRIMARY", "FREIGHT_UNIT_EVENTS", "XSH_MODULE_PATH"] {
      inherited[name] = entry.value
    }
  }
  inherited["CARGO_MAKEFLAGS"] = bytes.from_text(jobserver.makeflags(e"FREIGHT_JOBSERVER"?))
  inherited
}

proc joined_library_path(dirs: List[Str]) [env] -> Str {
  let ambient = e"FREIGHT_LIBRARY_PATH" ?? ""
  [dir for dir in dirs.push(ambient) if dir != ""].join(":")
}

proc write_env_inputs(file: Path, names: List[Str]) [fs, env, error] -> Result[Unit, Error] {
  if names.is_empty() {
    return Ok()
  }
  let inputs = [
    match env.get(name) {
      Ok(value) => model.EnvInput(name:, present: true, value:)
      Err(_) => model.EnvInput(name:, present: false, value: "")
    } for name in names
  ]
  file.parent().mkdir(parents: true)?
  file.write_atomic(json.encode(inputs)?)?
}

## Buildlib does not follow a link when it compares times, so a linked input is listed with the file it names.
proc with_link_targets(files: List[Path]) [fs, error] -> Result[List[Path], Error] {
  var found: List[Path] = []
  for file in files {
    found += [file]
    if file.is_symlink() ?? false {
      match file.resolve() {
        Ok(target) => { found += [target] }
        Err(_) => {}
      }
    }
  }
  found
}

proc write_depfile(file: Path, inputs: List[Path]) [fs, error] -> Result[Unit, Error] {
  let words = [input.display() for input in with_link_targets(inputs)?]
  for word in words {
    if rx"[\s:\\]".matches(word) {
      return Err(LaunchError.Instruction(f"a space, colon or backslash in the input path '{word}'"))
    }
  }
  file.write_atomic("inputs: " + words.join(" ") + "\n")?
}

proc tree(root: Path, target_dir: Path, whole: Bool) [fs, error] -> Result[List[Path], Error] {
  if ! (root.is_dir() ?? false) {
    return [root]
  }
  var found: List[Path] = []
  var stack = [root]
  while ! stack.is_empty() {
    let dir = stack[stack.len() - 1]
    stack = stack[0..stack.len() - 1]
    found += [dir]
    for entry in fs.children(dir)? {
      if entry.kind != "dir" {
        found += [entry.path]
        continue
      }
      let nested = ! whole and ((entry.path / "Cargo.toml").exists() ?? false)
      if entry.name != ".git" and ! nested and path.absolute(entry.path)? != target_dir {
        stack += [entry.path]
      }
    }
  }
  found
}

# rustc is always asked for colours, as Cargo does, and Cargo removes them for a file or a pipe.
proc show_messages(file: Path) [fs, io, error] -> Result[Unit, Error] {
  let in_colour = unix.isatty(2)
  for line in file.lines()? {
    if ! line.starts_with("{") {
      eprint $line
      continue
    }
    let text = json.decode(line)?.require(Message)?.rendered ?? ""
    if text != "" {
      let shown = if in_colour { text } else { COLOUR.replace(text, with: "") }
      eprint f"{shown.trim_end()}\n"
    }
  }
}

# rustc reports the metadata among its messages and goes on to generate code.
proc run_until_metadata(compiler: ProcessHandle, messages: Path, signal: Str) [fs, process, time, error] -> Result[Status, Error] {
  if signal == "" {
    return wait compiler
  }
  while true {
    if let ended = process.wait_timeout([compiler], 10ms)? {
      return Ok(ended.status)
    }
    if messages.read_bytes()?.find(b"\"emit\":\"metadata\"") != null {
      Path(signal).write("+")?
      break
    }
  }
  wait compiler
}

pure make_unescape(word: Str) -> Str {
  word.replace("\\ ", with: " ").replace("$$", with: "$")
}

type RustcInputs = {files: List[Path], env: List[Str]}

proc rustc_inputs(depfile: Path) [fs, error] -> Result[RustcInputs, Error] {
  let lines = depfile.read_text()?.lines()
  let listed = lines[0].split(": ")
  if "\\ " in lines[0] {
    return Err(LaunchError.Instruction(f"a space in a source path of {depfile}"))
  }
  let files = if listed.len() < 2 { [] } else { [Path(make_unescape(word)) for word in listed[1].words()] }
  let env = [
    line.replace("# env-dep:", with: "").split("=")[0] for line in lines if line.starts_with("# env-dep:")
  ]
  {files, env}
}

proc run_script(spec: model.ScriptSpec, program: Str) -> Result[Int, Error] {
  let run_dir = Path(spec.unit) / "run"
  Path(spec.out_dir).mkdir(parents: true)?
  run_dir.mkdir(parents: true)?

  # Cargo hands a script the flags as CARGO_ENCODED_RUSTFLAGS only.
  var environment = child_env()?.remove("RUSTFLAGS")
  environment["NUM_JOBS"] = bytes.from_text(e"FREIGHT_JOBS"?)
  let dirs = plugin_dirs(spec.plugins, spec.target_dir)?
  let base = joined_library_path([spec.library_path])
  environment["LD_LIBRARY_PATH"] = bytes.from_text([base, @dirs].join(":"))
  for dependency in spec.metadata {
    for pair in read_result(dependency.result)?.metadata {
      let name = pair.name.upper().replace("-", with: "_")
      environment[f"DEP_{dependency.links}_{name}"] = bytes.from_text(pair.value)
    }
  }

  let stdout = run_dir / "stdout"
  let stderr = run_dir / "stderr"
  let script = spawn process.command_argv(
    program, [program], env: environment, env_clear: true, stdin: p"/dev/null", stdout:, stderr:, same_group: true,
  )?
  let status = wait script?
  let printed = stdout.read_text()?
  if ! status.ok {
    eprint f"build script {program} failed\n{printed}{stderr.read_text()?}"
    return status.shell_code()?
  }
  let found = read_instructions(printed, spec)?
  for warning in found.warnings {
    if spec.local {
      eprint f"warning: {warning}"
    }
  }
  if ! found.errors.is_empty() {
    eprint f"build script {program} reported: {found.errors.join("; ")}"
    return 1
  }

  let target_dir = path.absolute(Path(spec.target_dir))?
  let inputs = if ! found.rerun_paths.is_empty() {
    collect {
      for item in found.rerun_paths {
        yield @tree(Path(item), target_dir, true)?
      }
    }
  } else if found.rerun_env.is_empty() and spec.local {
    tree(p".", target_dir, false)?
  } else {
    []
  }
  write_depfile(Path(spec.unit) / "depfile", inputs)?
  write_env_inputs(Path(spec.env_file), found.rerun_env)?
  (run_dir / "result.json").write_atomic(json.encode(found.result)?)?
  0
}

proc run_compiler(spec: model.CompileSpec, command: List[Str]) -> Result[Int, Error] {
  let out_dir = Path(spec.depfile).parent()
  out_dir.remove()?
  out_dir.mkdir(parents: true)?

  var environment = child_env()?
  # Another selection of packages must not compile a unit again, so this is no part of the task.
  if Path(spec.unit).name() in e"FREIGHT_PRIMARY"?.split(",") {
    environment["CARGO_PRIMARY_PACKAGE"] = b"1"
  }
  var search_paths: List[model.SearchPath] = []
  var link_words: List[Str] = []
  var flag_words: List[Str] = []
  var script_env: List[Str] = []
  for use_of in spec.scripts {
    let result = read_result(use_of.result)?
    search_paths += result.search_paths
    if use_of.own and spec.pass_libraries {
      for library in result.libraries {
        link_words += ["-l", library]
      }
    }
    for argument in result.link_arguments {
      if argument.applies in spec.link_for and (use_of.own or argument.applies == "cdylib") {
        link_words += ["-C", f"link-arg={argument.value}"]
      }
    }
    if use_of.own {
      for cfg in result.cfgs {
        flag_words += ["--cfg", cfg]
      }
      for cfg in result.check_cfgs {
        flag_words += ["--check-cfg", cfg]
      }
      for pair in result.env {
        environment[pair.name] = bytes.from_text(pair.value)
        script_env += [pair.name]
      }
    }
  }
  let ordered = [entry for entry in search_paths if entry.inside].extend(
    [entry for entry in search_paths if ! entry.inside],
  )
  let search_words = [word for entry in ordered for word in ["-L", entry.path]]
  let dirs = plugin_dirs(spec.plugins, spec.target_dir)?
  environment["LD_LIBRARY_PATH"] = bytes.from_text(joined_library_path(dirs))

  let argv = [@command, @search_words, @link_words, @flag_words]
  let messages = Path(spec.unit) / "messages"
  let compiler = spawn process.command_argv(
    argv[0], argv, env: environment, env_clear: true, stdin: p"/dev/null", stderr: messages, same_group: true,
  )?
  let status = run_until_metadata(compiler, messages, spec.early_signal)?
  show_messages(messages)?
  if ! status.ok {
    return status.shell_code()?
  }

  let inputs = rustc_inputs(Path(spec.depfile))?
  write_depfile(Path(spec.unit) / "depfile", inputs.files)?
  write_env_inputs(Path(spec.env_file), [name for name in inputs.env if name not in script_env])?
  for {from, to} in spec.uplift {
    Path(to).parent().mkdir(parents: true)?
    Path(to).remove()?
    match Path(from).hardlink(at: Path(to)) {
      Ok(_) => {}
      Err(_) => { Path(from).copy(to: Path(to))? }
    }
  }
  0
}

proc run_task(document: Any, command: List[Str]) -> Result[Int, Error] {
  let task = document.require(model.TaskHead)?
  let unit_dir = Path(task.unit)
  unit_dir.mkdir(parents: true)?
  (unit_dir / "started").write("")?
  Path(task.env_file).remove()?
  let code = (match task.kind {
    model.Script => run_script(document.require(model.ScriptSpec)?, command[0])
    model.Compile => run_compiler(document.require(model.CompileSpec)?, command)
  })?
  let events = e"FREIGHT_UNIT_EVENTS" ?? ""
  if code == 0 and events != "" {
    (Path(events) / Path(task.env_file).name()).write(json.encode(task.kind)?)?
  }
  code
}

# Ends this process with everything its command left running. Buildlib starts each task in a process group of its own and only looks at whether the task succeeded.
proc end_group() [process, io, error] -> Result[Unit, Error] {
  # What this process has printed is still in its buffer, which does not outlive it.
  let _ = io.flush_stderr()
  process.kill_group(process.current_pid()?, signal: "KILL")?
}

match try { run_task(json.decode(args[0])?, args[1..])? } {
  Ok(0) => exit 0
  Ok(_) => {}
  Err(error) => eprint f"{error.message}"
}
end_group()?
