##! Runs a build under strace and writes every program it starts, with argv, environment and working directory for compiler and build-script runs.

## A trace line that cannot be read back exactly.
error RecordError = Malformed

## The only inherited variables a recorded build sees, so that a trace never holds a credential.
const PASSED = [
  "PATH", "HOME", "LANG", "TMPDIR", "RUSTC", "CARGO_TARGET_DIR", "CARGO_BUILD_RUSTC_WRAPPER", "CARGO_BUILD_JOBS",
  "XSH_MODULE_PATH", "FREIGHT_FIXTURE_MODE", "FREIGHT_FIXTURE_AMBIENT", "KACHE_CACHE_DIR", "KACHE_CONFIG",
  "KACHE_HOST_CONFIG", "KACHE_RUNTIME_DIR", "KACHE_SOCKET_PATH",
]

type Step = {program: Str, argv: List[Str], env: Map[Str], cwd: Str}

pure json_text(quoted: Str) -> Result[Str, Error] {
  let parts = [
    rx"\\([0-7]{1,3})".replace(part.replace("\\v", with: "\\13"), with: "\\u{$1}") for part in quoted.split("\\\\")
  ]
  var text = parts.join("\\\\")
  for {from, to} in [{from: "\\u{37}", to: "\\u001f"}, {from: "\\u{33}", to: "\\u001b"}, {from: "\\u{13}", to: "\\u000b"}] {
    text = text.replace(from, with: to)
  }
  if "\\u{" in text {
    return Err(RecordError.Malformed("an escape other than ESC, VT or US in a traced string"))
  }
  text
}

pure words(list: Str) -> Result[List[Str], Error] {
  json.decode(json_text(list)?)?.require(List[Str])
}

pure environment(pairs: List[Str]) -> Map[Str] {
  var env: Map[Str] = {}
  for pair in pairs {
    let cut = pair.split("=")
    env[cut[0]] = cut[1..].join("=")
  }
  env
}

pure is_compiler_run(argv: List[Str], env: Map[Str], program: Path) -> Bool {
  "CARGO_CRATE_NAME" in env and "--crate-name" in argv and program.name() in ["rustc", "kache"]
}

pure is_script_run(program: Path) -> Bool {
  program.name().starts_with("build_script_") and program.parent().name() == "out"
}

## Run `command` in `cwd` and write its steps to `out`. The exit status is the command's.
cli main(out: Path, cwd: Path, ...command: List[Str]) {
  let trace = Path(out.display() + ".strace")
  let argv = [
    "strace", "-f", "-qq", "--seccomp-bpf", "-v", "-s", "4000000", "-e", "trace=execve,chdir", "-e", "signal=none",
    "-e", "status=successful", "-o", trace.display(), "--", @command,
  ]
  var passed: Map[Bytes] = {}
  for name in PASSED {
    match env.get(name) {
      Ok(value) => { passed[name] = bytes.from_text(value) }
      Err(_) => {}
    }
  }
  let status = process.run(process.command_argv("strace", argv, cwd:, env: passed, env_clear: true))?
  defer { trace.remove()? }

  var directories: Map[Str] = {}
  var programs: Map[Int] = {}
  var steps: List[Step] = []
  for line in trace.lines()? {
    let pid = line.words()[0]
    if " chdir(\"" in line {
      directories[pid] = words("[" + line.split("chdir(")[1].split(")")[0] + "]")?[0]
      continue
    }
    if " execve(\"" not in line {
      continue
    }
    let call = line.split(" execve(")[1..].join(" execve(")
    let sections = call.split(", [\"")
    let program = words("[" + sections[0] + "]")?[0]
    programs[program] = (programs.get(program) ?? 0) + 1
    let name = Path(program).name()
    if sections.len() != 3 or ! (name in ["rustc", "kache"] or name.starts_with("build_script_")) {
      continue
    }
    let argv_words = words("[\"" + sections[1])?
    let step_env = environment(words("[\"" + sections[2].split("]) = 0")[0] + "]")?)
    if is_compiler_run(argv_words, step_env, Path(program)) or is_script_run(Path(program)) {
      steps += [Step(program:, argv: argv_words, env: step_env, cwd: directories.get(pid) ?? cwd.display())]
    }
  }
  out.write_atomic(json.encode({programs, steps})? + "\n")
  exit status.exit_code()?
}
