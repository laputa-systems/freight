##! Compares the compiler and build-script runs of two recorded builds: Cargo's, and Freight's.

## A recording that cannot be matched.
error CompareError = Malformed

type Step = {program: Str, argv: List[Str], env: Map[Str], cwd: Str}
type Recording = {programs: Map[Int], steps: List[Step]}
type Accepted = {name: Str, reason: Str}
type NamedRun = {key: Str, argv: List[Str], env: Map[Str], cwd: Str}
type Run = {argv: List[Str], env: Map[Str], cwd: Str}
type Difference = {key: Str, what: Str, reference: Str, freight: Str}

## Variables that may differ, with the reason. `docs/differences.md` explains each one.
const ACCEPTED_ENV = [
  {name: "CARGO", reason: "names an executable that a Freight build must not reach"},
  {name: "CARGO_MAKEFLAGS", reason: "Freight has no jobserver"},
  {name: "CARGO_TARGET_DIR", reason: "configures Cargo, set by the recording"},
  {name: "CARGO_BUILD_RUSTC_WRAPPER", reason: "configures Cargo, set by the recording"},
  {name: "CARGO_BUILD_JOBS", reason: "configures Cargo, set by the recording"},
  {name: "XSH_MODULE_PATH", reason: "configures Freight, set by the recording"},
  {name: "SSL_CERT_DIR", reason: "Cargo's bundled OpenSSL sets it in its own process"},
  {name: "SSL_CERT_FILE", reason: "Cargo's bundled OpenSSL sets it in its own process"},
  {name: "PWD", reason: "set by the program that starts the recording"},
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

pure runs(recording: Recording, target_dir: Str) -> Result[Map[List[Run]], Error] {
  var names: Map[Str] = {}
  let outer = [step for step in recording.steps if Path(step.program).name() == "kache"]
  let steps = if outer.is_empty() {
    recording.steps
  } else {
    [step for step in recording.steps if Path(step.program).name() != "rustc"]
  }
  for step in steps {
    let hash = unit_hash(step)
    if hash == "" {
      return Err(CompareError.Malformed(f"no unit directory in {unit_key(step)}"))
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

## Print every difference between two recordings and exit 1 when there is one.
cli main(reference: Path, reference_target: Str, freight: Path, freight_target: Str) {
  let expected = runs(json.read(reference)?.require(Recording)?, reference_target)?
  let actual = runs(json.read(freight)?.require(Recording)?, freight_target)?
  var differences: List[Difference] = []
  var compared = 0
  for entry in expected {
    let theirs = sorted_runs(entry.value)?
    let ours = sorted_runs(actual.get(entry.key) ?? [])?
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
  for row in differences {
    print f"{row.key}\n  {row.what}\n    cargo   {row.reference}\n    freight {row.freight}"
  }
  print f"{compared} runs compared, {differences.len()} differences"
  exit 1 unless differences.is_empty()
}
