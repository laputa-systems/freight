##! The parts of a capture document that do not depend on who worked out its units: package details, settings from Cargo's configuration and the compiler's answers.
use capture_model as model
use capture_source
use platforms

## Input that Freight does not replay.
export error CaptureError = Unsupported | Malformed

## A crate target as `cargo metadata` lists it.
export type TargetDetails = {name: Str, kind: List[Str], crate_types: List[Str]}

## A package as `cargo metadata` lists it.
export type PackageDetails = {
  id: Str,
  name: Str,
  version: Str,
  source: Str?,
  authors: List[Str],
  description: Str?,
  homepage: Str?,
  repository: Str?,
  license: Str?,
  license_file: Str?,
  readme: Str?,
  rust_version: Str?,
  links: Str?,
  features: Map[List[Str]],
  manifest_path: Str,
  targets: List[TargetDetails],
}

## Cargo's own directory, which can hold a configuration file.
export proc cargo_home() -> Result[Path, Error] {
  Path(e"CARGO_HOME" ?? f"{e"HOME"?}/.cargo")
}

type LintFlag = {priority: Int, name: Str, flag: Str}

## The compiler of a build and what it and Cargo's configuration say about the host and the target. `rejected` holds what the compiler printed about the crate types it cannot produce.
export type Compiler = {
  toolchain: Str,
  version: Str,
  host: Str,
  requested_target: Str,
  target: Str,
  linkers: Map[Str],
  runners: Map[List[Str]],
  target_rustflags: List[Str],
  config_env: Map[model.ConfigEnv],
  split_debuginfo: Map[List[Str]],
  cfgs: Map[List[Str]],
  libdirs: Map[Str],
  rejected: Map[Str],
}

const TARGET_CONFIG_FIELDS = ["linker", "rustflags", "rustdocflags", "runner", "ar"]

# Cargo asks for the cfgs of a compile with every crate type, and rustc drops `crt-static` when one of them is dynamic.
const QUERIED_CRATE_TYPES = ["bin", "rlib", "dylib", "cdylib", "staticlib", "proc-macro"]

## Fail when a decoded table has a field that is not known.
export pure known_fields(what: Str, value: Any, known: List[Str]) -> Result[Unit, Error] {
  for name in value.require(Map[Any])?.keys() {
    if name not in known {
      return Err(CaptureError.Unsupported(f"{what} has field '{name}'"))
    }
  }
}

pure lint_flags(lints: Map[Any]) -> Result[List[Str], Error] {
  var flags: List[LintFlag] = []
  var check_cfgs: List[Str] = []
  for tool in lints {
    continue when tool.key == "cargo"
    for lint in tool.value.require(Map[Any])? {
      let {level, priority} = match lint.value {
        word is Str => {level: word, priority: 0}
        else => {
          let table = lint.value.require(Map[Any])?
          {level: table.get("level")?.require(Str)?, priority: (table.get("priority") ?? 0).require(Int)?}
        }
      }
      let name = if tool.key == "rust" { lint.key } else { f"{tool.key}::{lint.key}" }
      flags += [LintFlag(priority:, name: lint.key, flag: f"--{level}={name}")]
      if tool.key == "rust" and lint.key == "unexpected_cfgs" and ! (lint.value is Str) {
        let words = (lint.value.require(Map[Any])?.get("check-cfg") ?? []).require(List[Str])?
        for word in words {
          check_cfgs += ["--check-cfg", word]
        }
      }
    }
  }
  let ordered = flags |> sort-by(desc: true) .name |> sort-by .priority
  [flag.flag for flag in ordered].extend(check_cfgs)
}

proc package_lints(manifest: Path, workspace_root: Path) -> Result[List[Str], Error] {
  let own = toml.read(manifest)?.require(Map[Any])?
  let lints = (own.get("lints") ?? {}).require(Map[Any])?
  if ! ("workspace" in lints) {
    return lint_flags(lints)
  }
  let root = if "workspace" in own { own } else { toml.read(workspace_root / "Cargo.toml")?.require(Map[Any])? }
  let shared = (root.get("workspace") ?? {}).require(Map[Any])?.get("lints") ?? {}
  lint_flags(shared.require(Map[Any])?)
}

pure version_parts(version: Str) -> Map[Str] {
  let without_build = version.split("+")[0]
  let cut = without_build.split("-")
  let numbers = cut[0].split(".")
  {
    CARGO_PKG_VERSION: version,
    CARGO_PKG_VERSION_MAJOR: numbers[0],
    CARGO_PKG_VERSION_MINOR: numbers[1],
    CARGO_PKG_VERSION_PATCH: numbers[2],
    CARGO_PKG_VERSION_PRE: cut[1..].join("-"),
  }
}

# `harness` is the one key of a target that neither the unit graph nor `cargo metadata` shows.
proc targets_with_main(manifest: Path) -> Result[List[Str], Error] {
  let own = toml.read(manifest)?.require(Map[Any])?
  collect {
    let library = (own.get("lib") ?? {}).require(Map[Any])?
    if ! (library.get("harness") ?? true).require(Bool)? {
      yield "lib"
    }
    for kind in ["bin", "example", "test"] {
      for table in (own.get(kind) ?? []).require(List[Map[Any]])? {
        if ! (table.get("harness") ?? true).require(Bool)? {
          yield f"{kind} {table.get("name")?.require(Str)?}"
        }
      }
    }
  }
}

const LIBRARY_KINDS = ["lib", "rlib", "dylib", "cdylib", "staticlib", "proc-macro"]

## Whether a target of these kinds is a package's library.
export pure is_library_kind(kinds: List[Str]) -> Bool {
  true in [kind in LIBRARY_KINDS for kind in kinds]
}

proc package_record(raw: PackageDetails, workspace_root: Path) -> Result[model.Package, Error] {
  let manifest = Path(raw.manifest_path)
  let root = manifest.parent()
  let standard = model.is_standard(raw.id)
  let local = raw.source == null and ! standard
  var env = version_parts(raw.version)
  env["CARGO_PKG_NAME"] = raw.name
  env["CARGO_PKG_AUTHORS"] = raw.authors.join(":")
  env["CARGO_PKG_DESCRIPTION"] = raw.description ?? ""
  env["CARGO_PKG_HOMEPAGE"] = raw.homepage ?? ""
  env["CARGO_PKG_REPOSITORY"] = raw.repository ?? ""
  env["CARGO_PKG_LICENSE"] = raw.license ?? ""
  env["CARGO_PKG_LICENSE_FILE"] = raw.license_file ?? ""
  env["CARGO_PKG_README"] = raw.readme ?? ""
  env["CARGO_PKG_RUST_VERSION"] = raw.rust_version ?? ""
  let kinds = [kind for target in raw.targets for kind in target.kind]
  model.Package(
    name: raw.name,
    root: root.display(),
    manifest_path: raw.manifest_path,
    local:,
    standard:,
    links: raw.links ?? "",
    features: raw.features.keys(),
    lints: if local { package_lints(manifest, workspace_root)? } else { [] },
    env:,
    has_lib: is_library_kind(kinds),
    has_proc_macro: "proc-macro" in kinds,
    has_build_script: "custom-build" in kinds,
    bins: [target.name for target in raw.targets if "bin" in target.kind],
    own_main: if local { targets_with_main(manifest)? } else { [] },
  )
}

pure flag_words(value: Any) -> Result[List[Str], Error] {
  match value {
    text is Str => Ok(text.words())
    else => value.require(List[Str])
  }
}

type TargetSettings = {linker: Str, runner: List[Str], rustflags: List[Str]}

# The value that `tables`, the table of the target itself first and then those of its conditions, have for `name`. Only the conditions can contradict each other.
pure chosen(tables: List[Map[Any]], name: Str, triple: Str) -> Result[Any, Error] {
  return tables[0].get(name) when name in tables[0]
  let given = [table.get(name)? for table in tables if name in table]
  if given.len() > 1 {
    return Err(CaptureError.Unsupported(f"{given.len()} conditions in Cargo's configuration that give {triple} a {name}"))
  }
  if given.is_empty() { "" } else { given[0] }
}

# What the configuration says for the target `triple`, whose compiler reports `cfgs`.
pure target_settings(config: Map[Any], triple: Str, cfgs: List[Str]) -> Result[TargetSettings, Error] {
  let sections = (config.get("target") ?? {}).require(Map[Any])?
  var own: Map[Any] = {}
  var conditional: List[Map[Any]] = []
  for key in sections.keys() |> sort() {
    let table = sections.get(key)?.require(Map[Any])?
    for name in table.keys() {
      if name not in TARGET_CONFIG_FIELDS {
        return Err(CaptureError.Unsupported(f"configuration target.{key}.{name}"))
      }
    }
    if key == triple {
      own = table
    } else if platforms.applies(key, triple, cfgs)? {
      conditional += [table]
    }
  }
  let tables = [own, @conditional]
  let flags = [word for table in tables for word in flag_words(table.get("rustflags") ?? [])?]
  TargetSettings(
    linker: chosen(tables, "linker", triple)?.require(Str)?, runner: flag_words(chosen(tables, "runner", triple)?)?,
    rustflags: if flags.is_empty() { flag_words((config.get("build") ?? {}).require(Map[Any])?.get("rustflags") ?? [])? } else { flags },
  )
}

proc config_env(config: Map[Any]) [error] -> Result[Map[model.ConfigEnv], Error] {
  var entries: Map[model.ConfigEnv] = {}
  for entry in (config.get("env") ?? {}).require(Map[Any])? {
    entries[entry.key] = match entry.value {
      text is Str => model.ConfigEnv(value: text, force: false)
      else => {
        let table = entry.value.require(Map[Any])?
        if (table.get("relative") ?? false).require(Bool)? {
          return Err(CaptureError.Unsupported(f"relative configuration env.{entry.key}"))
        }
        model.ConfigEnv(value: table.get("value")?.require(Str)?, force: (table.get("force") ?? false).require(Bool)?)
      }
    }
  }
  entries
}

## The compiler flags that the environment gives one build, or null. Cargo then takes none from its configuration, also when they are empty.
export proc environment_rustflags() -> Result[List[Str]?, Error] {
  if let Ok(encoded) = e"CARGO_ENCODED_RUSTFLAGS" {
    return if encoded == "" { [] } else { encoded.split("\u{1f}") }
  }
  if let Ok(words) = e"RUSTFLAGS" {
    return [word.trim() for word in words.split(" ") if word.trim() != ""]
  }
  null
}

# What the compiler says of `triple` when it gets `flags`.
proc cfgs_of(rustc: Path, triple: Str, flags: List[Str]) -> Result[List[Str], Error] {
  let crate_types = [word for name in QUERIED_CRATE_TYPES for word in ["--crate-type", name]]
  let printed = run.text $rustc - --crate-name ___ --target $triple @flags @crate_types --print cfg < /dev/null
  [line for line in printed.lines() if line != "proc_macro"]
}

# The flags for `triple`. Those of the configuration can depend on a condition that they change themselves.
proc flags_of(rustc: Path, triple: Str, config: Map[Any]) -> Result[List[Str], Error] {
  let first = target_settings(config, triple, cfgs_of(rustc, triple, [])?)?.rustflags
  let second = target_settings(config, triple, cfgs_of(rustc, triple, first)?)?.rustflags
  if first != second {
    return Err(CaptureError.Unsupported(f"compiler flags for {triple} that change which of them apply"))
  }
  first
}

## Ask the toolchain's compiler what a build for `requested` needs to know; an empty `requested` is a build without `--target`. `given` holds the flags of this one build, which replace those of the configuration.
export proc compiler(
  toolchain: Path, config: Map[Any], requested: Str, given: List[Str]?,
) -> Result[Compiler, Error] {
  let rustc = toolchain / "bin/rustc"
  let version = run.text $rustc -vV
  if "nightly" not in version {
    return Err(CaptureError.Unsupported("the toolchain: Freight replays the build directory layout of nightly Cargo only"))
  }
  let hosts = [line.replace("host: ", with: "") for line in version.lines() if line.starts_with("host: ")]
  let host = hosts[0]
  let target = if requested == "" { host } else { requested }
  let target_rustflags = given ?? flags_of(rustc, target, config)?
  var split_debuginfo: Map[List[Str]] = {}
  var cfgs: Map[List[Str]] = {}
  var libdirs: Map[Str] = {}
  var rejected: Map[Str] = {}
  var linkers: Map[Str] = {}
  var runners: Map[List[Str]] = {}
  for triple in set.from([host, target]) {
    split_debuginfo[triple] = (run.text $rustc --target $triple -Z unstable-options --print split-debuginfo).lines()
    libdirs[triple] = (run.text $rustc --target $triple --print target-libdir).trim()
    let flags = if triple == target { target_rustflags } else { [] }
    let crate_types = [word for name in QUERIED_CRATE_TYPES for word in ["--crate-type", name]]
    cfgs[triple] = cfgs_of(rustc, triple, flags)?
    let {linker, runner, ..} = target_settings(config, triple, cfgs.get(triple)?)?
    linkers[triple] = linker when linker != ""
    runners[triple] = runner when ! runner.is_empty()
    let probe = run.capture --text $rustc - --crate-name ___ --target $triple @flags @crate_types --print file-names < /dev/null
    rejected[triple] = probe.stderr
  }
  Compiler(
    toolchain: toolchain.display(), version:, host:, requested_target: requested, target:, linkers:, runners:,
    target_rustflags:, config_env: config_env(config)?, split_debuginfo:, cfgs:, libdirs:, rejected:,
  )
}

## Put the document together for a build started in `project`. `packages` lists every locked package with a path and may list more than the units use. `release` says that the units' profile starts at Cargo's release profile. `root_flags` are extra compiler flags for the one unit that the build is for.
export proc document(
  tools: Compiler, project: Path, workspace_root: Path, packages: List[PackageDetails], units: List[model.BuildUnit],
  roots: List[Int], release: Bool, root_flags: List[Str],
) -> Result[model.Capture, Error] {
  if ! root_flags.is_empty() and roots.len() != 1 {
    return Err(CaptureError.Unsupported(f"compiler flags after '--' for {roots.len()} targets; they are for one"))
  }
  let impossible = {
    [triple]: [name for name in QUERIED_CRATE_TYPES if f"unsupported crate type `{name}`" in printed]
    for {key: triple, value: printed} in tools.rejected
  }
  for unit in units {
    let triple = if unit.platform == "" { tools.host } else { unit.platform }
    if false not in [name in impossible.get(triple)? for name in unit.target.crate_types] {
      return Err(CaptureError.Unsupported(f"{unit.target.name} is a {unit.target.crate_types.join(" and ")}, which {triple} cannot produce"))
    }
  }
  let used = set.from([unit.package for unit in units])
  var records: Map[model.Package] = {}
  for package in packages {
    if package.id in used {
      records[package.id] = package_record(package, workspace_root)?
    }
  }
  let manifests = [Path(package.manifest_path) for package in packages if package.source == null and ! model.is_standard(package.id)]
  let toolchain = Path(tools.toolchain)
  let deciding = [
    toolchain / "bin/rustc", toolchain / "lib", workspace_root / "Cargo.toml", workspace_root / "Cargo.lock", @manifests,
    @capture_source.config_files(path.absolute(project)?, cargo_home()?),
  ]
  model.Capture(
    version: model.CAPTURE_VERSION,
    sources: [capture_source.describe(file)? for file in set.from(deciding)],
    toolchain: tools.toolchain,
    rustc_version: tools.version,
    host: tools.host,
    requested_target: tools.requested_target,
    workspace_root: workspace_root.display(),
    linkers: tools.linkers,
    runners: tools.runners,
    host_rustflags: if tools.requested_target == "" { tools.target_rustflags } else { [] },
    target_rustflags: tools.target_rustflags,
    impossible:,
    release:,
    root_flags:,
    split_debuginfo: tools.split_debuginfo,
    cfgs: tools.cfgs,
    libdirs: tools.libdirs,
    builds_standard: true in [model.is_standard(unit.package) for unit in units],
    config_env: tools.config_env,
    packages: records,
    units:,
    roots:,
  )
}

## Write the document to `out`.
export proc save(capture: model.Capture, out: Path) -> Result[Unit, Error] {
  out.write_atomic(json.encode(capture)? + "\n")
  print f"captured {capture.units.len()} units from {capture.packages.len()} packages"
}
