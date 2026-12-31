##! Runs Cargo once and writes the build it would do as a capture document. This is the only Freight program besides the recorder that starts Cargo.
use capture_document
use capture_model as model
use profiles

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

type RawMetadata = {packages: List[capture_document.PackageDetails], workspace_root: Str}

const UNIT_FIELDS = ["pkg_id", "target", "profile", "platform", "mode", "features", "dependencies"]
const PROFILE_FIELDS = [
  "name", "opt_level", "lto", "codegen_backend", "codegen_units", "debuginfo", "split_debuginfo", "debug_assertions",
  "overflow_checks", "rpath", "incremental", "panic", "strip", "trim_paths",
]
const DEPENDENCY_FIELDS = ["index", "extern_crate_name", "public", "noprelude", "nounused"]

# Cargo adds `-Z unstable-options` for any other.
const EDITIONS = ["2015", "2018", "2021", "2024"]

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
  capture_document.known_fields("a unit", raw, UNIT_FIELDS)?
  let unit = raw.require(RawUnit)?
  let what = f"{unit.pkg_id} ({unit.target.name})"
  let fields = raw.require(RawParts)?
  capture_document.known_fields(f"the profile of {what}", fields.profile, PROFILE_FIELDS)?
  for dependency in fields.dependencies {
    capture_document.known_fields(f"a dependency of {what}", dependency, DEPENDENCY_FIELDS)?
  }
  if unit.target.edition not in EDITIONS {
    return Err(CaptureError.Unsupported(f"edition {unit.target.edition} of {what}"))
  }
  if unit.mode not in ["build", "test", "doctest", "run-custom-build"] {
    return Err(CaptureError.Unsupported(f"unit mode '{unit.mode}' of {what}"))
  }
  if json.encode(unit.profile.trim_paths)? != "\"none\"" {
    return Err(CaptureError.Unsupported(f"trim-paths in {what}"))
  }
  let {kind, crate_types, src_path, edition, ..} = unit.target
  let {name, opt_level, lto, debug_assertions, overflow_checks, rpath, incremental, panic, ..} = unit.profile
  let dependencies = [
    model.Dependency(
      index: dep.index, extern_crate_name: dep.extern_crate_name, noprelude: dep.noprelude, nounused: dep.nounused,
    ) for dep in unit.dependencies
  ]
  model.BuildUnit(
    package: unit.pkg_id,
    target: model.Target(kind:, crate_types:, name: unit.target.name, src_path:, edition:),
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

# `cargo metadata` lists only the packages that these turn on.
pure feature_arguments(arguments: List[Str]) -> List[Str] {
  var found: List[Str] = []
  var takes_value = false
  for word in arguments {
    let is_option = word in ["--all-features", "--no-default-features", "--features", "-F"] or word.starts_with("--features=")
    if is_option or takes_value {
      found += [word]
    }
    takes_value = word in ["--features", "-F"]
  }
  found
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

## Capture the build that `cargo build CARGO_ARGS` does in `project` with the toolchain at `toolchain`, and write it to `out`. With a `--` among CARGO_ARGS it is `cargo rustc CARGO_ARGS`, and with `--tests` it is `cargo test --no-run CARGO_ARGS`.
cli main(toolchain: Path, project: Path, out: Path, tests = false, ...cargo_args: List[Str]) {
  let cargo = toolchain / "bin/cargo"
  let rustc = toolchain / "bin/rustc"
  let cut = [index for index in range(cargo_args.len()) if cargo_args[index] == "--"]
  let own_args = if cut.is_empty() { cargo_args } else { cargo_args[..cut[0]] }
  let root_flags = if cut.is_empty() { [] } else { cargo_args[cut[0] + 1..] }
  let command = if tests { ["test", "--no-run"] } else if cut.is_empty() { ["build"] } else { ["rustc"] }
  let chosen_features = feature_arguments(own_args)
  let documents = cd (project) {
    env ({RUSTC: rustc.display()}) {
      let graph = run.text $cargo @command --locked --offline --unit-graph -Z unstable-options @cargo_args
      let metadata = run.text $cargo metadata --format-version 1 --locked --offline @chosen_features
      let config = run.text $cargo -Z unstable-options config get --format json
      {graph, metadata, config}
    }?
  }?
  let raw_graph = json.decode(documents.graph)?.require(RawGraph)?
  if raw_graph.version != 1 {
    fail f"unsupported unit graph version {raw_graph.version}"
  }
  let units = [checked_unit(unit)? for unit in raw_graph.units]
  let metadata = json.decode(documents.metadata)?.require(RawMetadata)?
  let config = json.decode(documents.config)?.require(Map[Any])?

  let requested = requested_target(own_args)?
  let tools = capture_document.compiler(toolchain, config, requested, capture_document.environment_rustflags()?)?
  let workspace = toml.read(Path(metadata.workspace_root) / "Cargo.toml")?.require(Map[Any])?
  let profile = profiles.chosen(workspace, config, units[raw_graph.roots[0]].profile.name)?
  let capture = capture_document.document(
    tools, project, Path(metadata.workspace_root), metadata.packages, units, raw_graph.roots, profile.release, root_flags,
  )?
  capture_document.save(capture, out)?
}
