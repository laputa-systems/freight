##! Runs Cargo once and writes the build it would do as a capture document. This is the only Freight program besides the recorder that starts Cargo.
use capture_model as model
use capture_source

## Input that Freight does not replay.
error CaptureError = Unsupported | Malformed

type RawDependency = {index: Int, extern_crate_name: Str, noprelude: Bool, nounused: Bool}

type RawProfile = {
  name: Str,
  opt_level: Str,
  lto: Str,
  codegen_backend: Str?,
  codegen_units: Int?,
  debuginfo: Any,
  split_debuginfo: Str?,
  debug_assertions: Bool,
  overflow_checks: Bool,
  rpath: Bool,
  incremental: Bool,
  panic: Str,
  strip: Any,
  trim_paths: Any,
}

type RawUnit = {
  pkg_id: Str,
  target: model.Target,
  profile: RawProfile,
  platform: Str?,
  mode: Str,
  features: List[Str],
  dependencies: List[RawDependency],
}

type RawGraph = {version: Int, units: List[Any], roots: List[Int]}

type RawParts = {profile: Any, dependencies: List[Any]}

type NamedWord = {Named: Str}

type RawTarget = {name: Str, kind: List[Str], crate_types: List[Str]}

type RawPackage = {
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
  features: Map[Any],
  manifest_path: Str,
  targets: List[RawTarget],
}

type RawMetadata = {packages: List[RawPackage], workspace_root: Str}

type LintFlag = {priority: Int, name: Str, flag: Str}

const UNIT_FIELDS = ["pkg_id", "target", "profile", "platform", "mode", "features", "dependencies"]
const PROFILE_FIELDS = [
  "name", "opt_level", "lto", "codegen_backend", "codegen_units", "debuginfo", "split_debuginfo", "debug_assertions",
  "overflow_checks", "rpath", "incremental", "panic", "strip", "trim_paths",
]
const DEPENDENCY_FIELDS = ["index", "extern_crate_name", "public", "noprelude", "nounused"]
const TARGET_CONFIG_FIELDS = ["linker", "rustflags", "rustdocflags", "runner", "ar"]

# Cargo adds `-Z unstable-options` for any other.
const EDITIONS = ["2015", "2018", "2021", "2024"]

# Cargo asks for the cfgs of a compile with every crate type, and rustc drops `crt-static` when one of them is dynamic.
const QUERIED_CRATE_TYPES = ["bin", "rlib", "dylib", "cdylib", "staticlib", "proc-macro"]

pure known_fields(what: Str, value: Any, known: List[Str]) -> Result[Unit, Error] {
  for name in value.require(Map[Any])?.keys() {
    if name not in known {
      return Err(CaptureError.Unsupported(f"{what} has field '{name}'"))
    }
  }
}

pure settled(what: Str, value: Any) -> Result[Any, Error] {
  match value.require(Map[Any]) {
    Ok(fields) => {
      for name in ["resolved", "deferred"] {
        if name in fields {
          return fields.get(name)
        }
      }
      Err(CaptureError.Unsupported(f"{what} is {json.encode(value)?}"))
    }
    Err(_) => Ok(value)
  }
}

pure strip_word(value: Any) -> Result[Str, Error] {
  let inner = settled("strip", value)?
  match inner {
    word is Str => Ok(if word == "None" { "none" } else { word })
    else => Ok(inner.require(NamedWord)?.Named)
  }
}

pure debuginfo_word(value: Any) -> Result[Str, Error] {
  let inner = settled("debuginfo", value)?
  match inner {
    level is Int => Ok(if level == 0 { "none" } else { f"{level}" })
    word is Str => Ok(word)
    else => Err(CaptureError.Unsupported(f"debuginfo is {json.encode(value)?}"))
  }
}

pure checked_unit(raw: Any) -> Result[model.BuildUnit, Error] {
  known_fields("a unit", raw, UNIT_FIELDS)?
  let unit = raw.require(RawUnit)?
  let what = f"{unit.pkg_id} ({unit.target.name})"
  let fields = raw.require(RawParts)?
  known_fields(f"the profile of {what}", fields.profile, PROFILE_FIELDS)?
  for dependency in fields.dependencies {
    known_fields(f"a dependency of {what}", dependency, DEPENDENCY_FIELDS)?
  }
  if unit.target.edition not in EDITIONS {
    return Err(CaptureError.Unsupported(f"edition {unit.target.edition} of {what}"))
  }
  if unit.mode not in ["build", "run-custom-build"] {
    return Err(CaptureError.Unsupported(f"unit mode '{unit.mode}' of {what}"))
  }
  if json.encode(unit.profile.trim_paths)? != "\"none\"" {
    return Err(CaptureError.Unsupported(f"trim-paths in {what}"))
  }
  if unit.profile.incremental {
    return Err(CaptureError.Unsupported(f"incremental compilation in {what}"))
  }
  let {name, opt_level, lto, debug_assertions, overflow_checks, rpath, incremental, panic, ..} = unit.profile
  let dependencies = [
    model.Dependency(
      index: dep.index, extern_crate_name: dep.extern_crate_name, noprelude: dep.noprelude, nounused: dep.nounused,
    ) for dep in unit.dependencies
  ]
  model.BuildUnit(
    package: unit.pkg_id,
    target: unit.target,
    profile: model.Profile(
      name:, opt_level:, lto:, debug_assertions:, overflow_checks:, rpath:, incremental:, panic:,
      codegen_backend: unit.profile.codegen_backend ?? "",
      codegen_units: unit.profile.codegen_units ?? 0,
      debuginfo: debuginfo_word(unit.profile.debuginfo)?,
      split_debuginfo: unit.profile.split_debuginfo ?? "",
      strip: strip_word(unit.profile.strip)?,
    ),
    platform: unit.platform ?? "",
    mode: unit.mode,
    features: unit.features,
    dependencies:,
  )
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
  let lints = (toml.read(manifest)?.require(Map[Any])?.get("lints") ?? {}).require(Map[Any])?
  if ! ("workspace" in lints) {
    return lint_flags(lints)
  }
  let root = toml.read(workspace_root / "Cargo.toml")?.require(Map[Any])?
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

proc checked_package(raw: RawPackage, workspace_root: Path) -> Result[model.Package, Error] {
  let manifest = Path(raw.manifest_path)
  let root = manifest.parent()
  let local = raw.source == null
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
  let library_kinds = ["lib", "rlib", "dylib", "cdylib", "staticlib", "proc-macro"]
  let kinds = [kind for target in raw.targets for kind in target.kind]
  model.Package(
    name: raw.name,
    root: root.display(),
    manifest_path: raw.manifest_path,
    local:,
    links: raw.links ?? "",
    features: raw.features.keys(),
    lints: if local { package_lints(manifest, workspace_root)? } else { [] },
    env:,
    has_lib: true in [kind in library_kinds for kind in kinds],
    has_build_script: "custom-build" in kinds,
    bins: [target.name for target in raw.targets if "bin" in target.kind],
  )
}

pure flag_words(value: Any) -> Result[List[Str], Error] {
  match value {
    text is Str => Ok(text.words())
    else => value.require(List[Str])
  }
}

pure requested_target(arguments: List[Str]) -> Result[Str, Error] {
  var found: List[Str] = []
  for index, word in arguments {
    if word == "--target" and index + 1 < arguments.len() {
      found += [arguments[index + 1]]
    }
    if word.starts_with("--target=") {
      found += [word.replace("--target=", with: "")]
    }
  }
  if found.len() > 1 {
    return Err(CaptureError.Unsupported("more than one --target"))
  }
  if found.is_empty() { "" } else { found[0] }
}

type TargetSettings = {linkers: Map[Str], rustflags: Map[List[Str]]}

pure target_settings(config: Map[Any]) -> Result[TargetSettings, Error] {
  var linkers: Map[Str] = {}
  var rustflags: Map[List[Str]] = {}
  for entry in (config.get("target") ?? {}).require(Map[Any])? {
    let table = entry.value.require(Map[Any])?
    for name in table.keys() {
      if name not in TARGET_CONFIG_FIELDS {
        return Err(CaptureError.Unsupported(f"configuration target.{entry.key}.{name}"))
      }
    }
    if entry.key.starts_with("cfg(") and ("linker" in table or "rustflags" in table) {
      return Err(CaptureError.Unsupported(f"configuration target.'{entry.key}'"))
    }
    if "linker" in table {
      linkers[entry.key] = table.get("linker")?.require(Str)?
    }
    if "rustflags" in table {
      rustflags[entry.key] = flag_words(table.get("rustflags")?)?
    }
  }
  {linkers, rustflags}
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

proc rustflags_for(triple: Str, settings: TargetSettings, config: Map[Any]) [env, error] -> Result[List[Str], Error] {
  if e"CARGO_ENCODED_RUSTFLAGS" is Ok(_) or e"RUSTFLAGS" is Ok(_) {
    return Err(CaptureError.Unsupported("RUSTFLAGS in the environment; put them in Cargo's configuration"))
  }
  if triple in settings.rustflags {
    return settings.rustflags.get(triple)
  }
  flag_words((config.get("build") ?? {}).require(Map[Any])?.get("rustflags") ?? [])
}

## Capture the build that `cargo build CARGO_ARGS` does in `project` with the toolchain at `toolchain`, and write it to `out`.
cli main(toolchain: Path, project: Path, out: Path, ...cargo_args: List[Str]) {
  let cargo = toolchain / "bin/cargo"
  let rustc = toolchain / "bin/rustc"
  let documents = cd (project) {
    env ({RUSTC: rustc.display()}) {
      let graph = run.text $cargo build --locked --offline --unit-graph -Z unstable-options @cargo_args
      let metadata = run.text $cargo metadata --format-version 1 --locked --offline
      let config = run.text $cargo -Z unstable-options config get --format json
      {graph, metadata, config}
    }?
  }?
  let version = run.text $rustc -vV
  if "nightly" not in version {
    fail "unsupported toolchain: Freight replays the build directory layout of nightly Cargo only"
  }
  let hosts = [line.replace("host: ", with: "") for line in version.lines() if line.starts_with("host: ")]
  let host = hosts[0]

  let raw_graph = json.decode(documents.graph)?.require(RawGraph)?
  if raw_graph.version != 1 {
    fail f"unsupported unit graph version {raw_graph.version}"
  }
  let units = [checked_unit(unit)? for unit in raw_graph.units]
  let metadata = json.decode(documents.metadata)?.require(RawMetadata)?
  let config = json.decode(documents.config)?.require(Map[Any])?

  let requested = requested_target(cargo_args)?
  let settings = target_settings(config)?
  let target = if requested == "" { host } else { requested }
  let target_rustflags = rustflags_for(target, settings, config)?

  let used = set.from([unit.package for unit in units])
  var packages: Map[model.Package] = {}
  for package in metadata.packages {
    if package.id in used {
      packages[package.id] = checked_package(package, Path(metadata.workspace_root))?
    }
  }

  var split_debuginfo: Map[List[Str]] = {}
  var cfgs: Map[List[Str]] = {}
  var libdirs: Map[Str] = {}
  for triple in set.from([host, target]) {
    split_debuginfo[triple] = (run.text $rustc --target $triple -Z unstable-options --print split-debuginfo).lines()
    libdirs[triple] = (run.text $rustc --target $triple --print target-libdir).trim()
    let flags = if triple == target { target_rustflags } else { [] }
    let crate_types = [word for name in QUERIED_CRATE_TYPES for word in ["--crate-type", name]]
    let printed = run.text $rustc - --crate-name ___ --target $triple @flags @crate_types --print cfg
    cfgs[triple] = [line for line in printed.lines() if line != "proc_macro"]
    let probe = run.capture --text $rustc - --crate-name ___ --target $triple @flags @crate_types --print file-names
    for unit in units {
      continue unless (if unit.platform == "" { host } else { unit.platform }) == triple

      for crate_type in unit.target.crate_types {
        if f"unsupported crate type `{crate_type}`" in probe.stderr {
          fail f"unsupported: {unit.target.name} is a {crate_type}, which {triple} cannot produce"
        }
      }
    }
  }

  let root = Path(metadata.workspace_root)
  let manifests = [Path(package.manifest_path) for package in metadata.packages if package.source == null]
  let cargo_home = Path(e"CARGO_HOME" ?? f"{e"HOME"?}/.cargo")
  let deciding = [root / "Cargo.toml", root / "Cargo.lock", @manifests, @capture_source.config_files(path.absolute(project)?, cargo_home)]
  let sources = [capture_source.describe(file)? for file in set.from(deciding)]

  let capture = model.Capture(
    version: model.CAPTURE_VERSION,
    sources:,
    toolchain: toolchain.display(),
    rustc_version: version,
    host:,
    requested_target: requested,
    workspace_root: metadata.workspace_root,
    linkers: settings.linkers,
    host_rustflags: if requested == "" { target_rustflags } else { [] },
    target_rustflags:,
    split_debuginfo:,
    cfgs:,
    libdirs:,
    config_env: config_env(config)?,
    packages:,
    units:,
    roots: raw_graph.roots,
  )
  out.write_atomic(json.encode(capture)? + "\n")
  print f"captured {units.len()} units from {packages.len()} packages"
}
