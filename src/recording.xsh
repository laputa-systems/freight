##! Records the programs a build starts, and compares two recorded builds unit by unit.

use capture_document

## A recording that cannot be compared.
export error RecordError = Malformed

# The only inherited variables a recorded build sees, so that a trace never holds a credential.
const PASSED = [
  "PATH", "HOME", "CARGO_HOME", "XDG_CACHE_HOME", "RUNNER_TEMP", "LANG", "TMPDIR", "RUSTC", "RUSTFLAGS", "CARGO_ENCODED_RUSTFLAGS",
  "CARGO_UNSTABLE_FEATURE_UNIFICATION", "CARGO_RESOLVER_FEATURE_UNIFICATION", "CARGO_TARGET_DIR", "CARGO_BUILD_RUSTC_WRAPPER", "CARGO_BUILD_JOBS",
  "XSH_MODULE_PATH", "FREIGHT_FIXTURE_MODE", "FREIGHT_FIXTURE_AMBIENT", "KACHE_CACHE_DIR", "KACHE_CONFIG",
  "KACHE_HOST_CONFIG", "KACHE_RUNTIME_DIR", "KACHE_SOCKET_PATH",
]

## One compiler or build-script run.
export type Step = {program: Str, argv: List[Str], env: Map[Str], cwd: Str}

# strace -xx writes every byte of a string as `\xNN`, so a quote or bracket is always strace's own.
pure words(list: Str) -> Result[List[Str], Error] {
  collect {
    for index, part in list.split("\"") {
      yield part.replace("\\x", with: "%").percent_decode()? when index % 2 == 1
    }
  }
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

type Accepted = {name: Str, reason: Str}
type Run = {argv: List[Str], env: Map[Str], cwd: Str}

## Every program a build started, with a count, and its compiler and build-script runs in order.
export type Recording = {programs: Map[Int], steps: List[Step], exit_code: Int}

## One way in which a unit's two runs differ.
export type Difference = {key: Str, what: Str, reference: Str, freight: Str}

## The outcome of a comparison.
export type Comparison = {compared: Int, differences: List[Difference]}

## Run `command` in `cwd` under strace. `trace` is a scratch file; it is removed once it has been read.
export proc record(trace: Path, cwd: Path, command: List[Str]) [fs, process, env, error] -> Result[Recording, Error] {
  let argv = [
    "strace", "-f", "-q", "--seccomp-bpf", "-v", "-xx", "-s", "4000000", "-e", "trace=execve,chdir,clone,clone3,fork,vfork", "-e", "signal=none",
    "-e", "status=successful", "-o", trace.display(), "--", @command,
  ]
  var passed: Map[Bytes] = {}
  for name in PASSED {
    match env.get(name) {
      Ok(value) => { passed[name] = bytes.from_text(value) }
      Err(_) => {}
    }
  }
  let settings = capture_document.environment()?.settings
  for name in settings.keys() {
    passed[name] = bytes.from_text(settings[name])
  }
  let status = process.run(process.command_argv("strace", argv, cwd:, env: passed, env_clear: true))?

  var directories: Map[Str] = {}
  var programs: Map[Int] = {}
  var steps: List[Step] = []
  for line in trace.lines()? {
    let pid = line.words()[0]
    if " +++ " in line {
      directories[pid] = ""
      continue
    }
    let call = line.words()[1].split("(")[0]
    if call in ["clone", "clone3", "fork", "vfork"] {
      # A vforked child writes its lines before the line that returns its number.
      let child = line.words()[-1]
      if (directories.get(child) ?? "") == "" {
        directories[child] = directories.get(pid) ?? ""
      }
      continue
    }
    if " chdir(\"" in line {
      directories[pid] = words(line)?[0]
      continue
    }
    if " execve(\"" not in line {
      continue
    }
    let sections = line.split(", [")
    let program = words(sections[0])?[0]
    programs[program] = (programs.get(program) ?? 0) + 1
    let name = Path(program).name()
    if sections.len() != 3 or ! (name in ["rustc", "kache"] or name.starts_with("build_script_")) {
      continue
    }
    let argv_words = words(sections[1])?
    let step_env = environment(words(sections[2])?)
    if is_compiler_run(argv_words, step_env, Path(program)) or is_script_run(Path(program)) {
      let moved = directories.get(pid) ?? ""
      steps += [
        Step(program:, argv: argv_words, env: step_env, cwd: if moved == "" { cwd.display() } else { moved }),
      ]
    }
  }
  trace.remove()?
  Recording(programs:, steps:, exit_code: status.shell_code()?)
}

# Variables that may differ, with the reason. `docs/differences.md` explains each one.
const ACCEPTED_ENV = [
  {name: "CARGO", reason: "names an executable that a Freight build must not reach"},
  {name: "CARGO_MAKEFLAGS", reason: "names the jobserver of the build"},
  {name: "CARGO_TARGET_DIR", reason: "configures Cargo, set by the recording"},
  {name: "CARGO_BUILD_RUSTC_WRAPPER", reason: "configures Cargo, set by the recording"},
  {name: "CARGO_BUILD_JOBS", reason: "configures Cargo, set by the recording"},
  {name: "XSH_MODULE_PATH", reason: "configures Freight, set by the recording"},
  {name: "SSL_CERT_DIR", reason: "Cargo's bundled OpenSSL sets it in its own process"},
  {name: "SSL_CERT_FILE", reason: "Cargo's bundled OpenSSL sets it in its own process"},
  {name: "PWD", reason: "set by the program that starts the recording"},
  {name: "SHLVL", reason: "set by the shell of Freight's bootstrap"},
]

pure flag_value(argv: List[Str], flag: Str) -> Str {
  for index, word in argv {
    return argv[index + 1] when word == flag and index + 1 < argv.len()
  }
  ""
}

pure flag_values(argv: List[Str], flag: Str) -> List[Str] {
  collect {
    for index, word in argv {
      yield argv[index + 1] when word == flag and index + 1 < argv.len()
    }
  }
}

pure unit_hash(step: Step) -> Str {
  let out = flag_value(step.argv, "--out-dir")
  let dir = if out == "" { step.env.get("OUT_DIR") ?? "" } else { out }
  let parts = dir.split("/")
  if parts.len() < 2 { "" } else { parts[parts.len() - 2] }
}

pure unit_key(step: Step) -> Str {
  let package = f"{step.env.get("CARGO_PKG_NAME") ?? ""} {step.env.get("CARGO_PKG_VERSION") ?? ""}"
  if "--crate-name" not in step.argv {
    let features = [name for name in step.env.keys() if name.starts_with("CARGO_FEATURE_")]
    return f"run {package} for {step.env.get("TARGET") ?? ""} [{features.join(",")}] opt {step.env.get("OPT_LEVEL") ?? ""}"
  }
  let features = [cfg for cfg in flag_values(step.argv, "--cfg") if cfg.starts_with("feature=")]
  let types = flag_values(step.argv, "--crate-type").join(",")
  let opt = [word for word in flag_values(step.argv, "-C") if word.starts_with("opt-level=")].join("")
  f"compile {package} {flag_value(step.argv, "--crate-name")} ({types}) for {flag_value(step.argv, "--target")} [{features.join(",")}] {opt}"
}

pure settle(text: Str, target_dir: Str, names: Map[Str]) -> Str {
  var out = text.replace(target_dir, with: "<target>")
  for found in rx"[0-9a-f]{16}".find(text) {
    let name = names.get(found.text) ?? ""
    if name != "" {
      out = out.replace(found.text, with: f"<{name}>")
    }
  }
  out
}

pure settled_argv(argv: List[Str], target_dir: Str, names: Map[Str]) -> List[Str] {
  var out: List[Str] = []
  var searches: List[Str] = []
  var index = 0
  while index < argv.len() {
    let word = argv[index]
    if word == "-L" and index + 1 < argv.len() and argv[index + 1].starts_with("dependency=") {
      searches += [settle(argv[index + 1], target_dir, names)]
      index += 2
      continue
    }
    if ! searches.is_empty() {
      out += searches |> sort()
      searches = []
    }
    out += [if word.starts_with("metadata=") { "metadata=<hash>" } else { settle(word, target_dir, names) }]
    index += 1
  }
  out.extend(searches |> sort())
}

# With Kache as the wrapper, the run that the build asked for is Kache's, not the rustc below it.
pure outer_steps(recording: Recording) -> List[Step] {
  if true in [Path(step.program).name() == "kache" for step in recording.steps] {
    [step for step in recording.steps if Path(step.program).name() != "rustc"]
  } else {
    recording.steps
  }
}

pure runs(recording: Recording, target_dir: Str) -> Result[Map[List[Run]], Error] {
  var names: Map[Str] = {}
  let steps = outer_steps(recording)
  for step in steps {
    let hash = unit_hash(step)
    if hash == "" {
      return Err(RecordError.Malformed(f"no unit directory in {unit_key(step)}"))
    }
    names[hash] = unit_key(step)
  }
  var found: Map[List[Run]] = {}
  let none: List[Run] = []
  for step in steps {
    let key = unit_key(step)
    var env: Map[Str] = {}
    for entry in step.env {
      env[entry.key] = settle(entry.value, target_dir, names)
    }
    let run_row = Run(argv: settled_argv(step.argv, target_dir, names), env:, cwd: settle(step.cwd, target_dir, names))
    found[key] = (found.get(key) ?? none).push(run_row)
  }
  found
}

pure sorted_runs(rows: List[Run]) -> Result[List[Run], Error] {
  let keyed = [{text: json.encode(row.argv)?, row} for row in rows]
  [item.row for item in keyed |> sort-by .text]
}

pure run_differences(key: Str, reference: Run, freight: Run) -> Result[List[Difference], Error] {
  let accepted = [item.name for item in ACCEPTED_ENV]
  var found: List[Difference] = []
  if reference.argv != freight.argv {
    let ours = set.from(freight.argv)
    let theirs = set.from(reference.argv)
    let missing = [word for word in reference.argv if word not in ours]
    let extra = [word for word in freight.argv if word not in theirs]
    let detail = if missing.is_empty() and extra.is_empty() {
      {reference: json.encode(reference.argv)?, freight: json.encode(freight.argv)?}
    } else {
      {reference: json.encode(missing)?, freight: json.encode(extra)?}
    }
    found += [Difference(key:, what: "argv", reference: detail.reference, freight: detail.freight)]
  }
  if reference.cwd != freight.cwd {
    found += [Difference(key:, what: "cwd", reference: reference.cwd, freight: freight.cwd)]
  }
  for name in set.from(reference.env.keys().extend(freight.env.keys())) {
    continue when name in accepted
    let theirs = reference.env.get(name) ?? "<unset>"
    let ours = freight.env.get(name) ?? "<unset>"
    # A compile inherits RUSTC from the recording that chose the toolchain; a build script gets it from Cargo.
    continue when name == "RUSTC" and key.starts_with("compile ") and ours == "<unset>"

    if theirs != ours {
      found += [Difference(key:, what: f"env {name}", reference: theirs, freight: ours)]
    }
  }
  found
}

## Compare Cargo's runs with Freight's, unit by unit.
export pure compare(
  reference: Recording, reference_target: Str, freight: Recording, freight_target: Str,
) -> Result[Comparison, Error] {
  let expected = runs(reference, reference_target)?
  let actual = runs(freight, freight_target)?
  var differences: List[Difference] = []
  var compared = 0
  let none: List[Run] = []
  for entry in expected {
    let theirs = sorted_runs(entry.value)?
    let ours = sorted_runs(actual.get(entry.key) ?? none)?
    if theirs.len() != ours.len() {
      differences += [
        Difference(key: entry.key, what: "runs", reference: f"{theirs.len()}", freight: f"{ours.len()}"),
      ]
      continue
    }
    for index, theirs_run in theirs {
      compared += 1
      differences += run_differences(entry.key, theirs_run, ours[index])?
    }
  }
  for entry in actual {
    if entry.key not in expected {
      differences += [Difference(key: entry.key, what: "runs", reference: "0", freight: f"{entry.value.len()}")]
    }
  }
  Comparison(compared:, differences:)
}

## The units that a recorded build ran, by the names that comparisons use.
export pure units_run(recording: Recording) -> List[Str] {
  [key for key in set.from([unit_key(step) for step in outer_steps(recording)])] |> sort()
}
