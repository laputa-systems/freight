##! Cargo's configuration files, merged as Cargo merges them.
use capture_document
use capture_source
use tables

const FIELDS = [
  "alias", "build", "cache", "cargo-new", "credential-alias", "doc", "env", "future-incompat", "http", "install",
  "net", "profile", "registries", "registry", "resolver", "source", "target", "term",
]
const BUILD_FIELDS = [
  "build-dir", "incremental", "jobs", "rustc-wrapper", "rustdoc", "rustdocflags", "rustflags", "target-dir",
]

# Cargo reads these as configuration too.
const VARIABLES = rx"^CARGO_(BUILD_(TARGET|RUSTFLAGS|INCREMENTAL|RUSTC)|PROFILE_.*|REGISTRIES_.*_INDEX|TARGET_(D[^I].*|[^D].*)|UNSTABLE_.*|HOST_.*|PATHS)$"

# Cargo ignores the choice without the switch.
const UNIFICATION_SWITCH = "CARGO_UNSTABLE_FEATURE_UNIFICATION"
const UNIFICATION = "CARGO_RESOLVER_FEATURE_UNIFICATION"

# These change what rustc says about itself.
const COMPILER_VARIABLES = ["LD_LIBRARY_PATH", "RUSTC_BOOTSTRAP", "RUST_TARGET_PATH"]

## The variables that a plan depends on. `incremental` is null when CARGO_INCREMENTAL is not set. With `unified`, the features that any member turns on count, not only those of the packages that are built.
export type Ambient = {
  cargo_home: Str, incremental: Str?, ci: Bool, compiler: Map[Str], given: capture_document.Environment, unified: Bool,
}

proc unified() -> Result[Bool, Error] {
  let switch = e"CARGO_UNSTABLE_FEATURE_UNIFICATION" ?? ""
  let choice = e"CARGO_RESOLVER_FEATURE_UNIFICATION" ?? ""
  if switch == "" and choice == "" {
    return false
  }
  if switch != "true" {
    return Err(tables.unsupported(f"{UNIFICATION} without {UNIFICATION_SWITCH}=true in the environment"))
  }
  match choice {
    "" => Ok(false)
    "selected" => Ok(false)
    "workspace" => Ok(true)
    else => Err(tables.unsupported(f"{UNIFICATION}={choice} in the environment"))
  }
}

## Read the variables that a plan depends on. One that Cargo takes as configuration is an error.
export proc ambient() -> Result[Ambient, Error] {
  var compiler: Map[Str] = {}
  for entry in env.entries()? {
    let name = entry.name.utf8()?
    if name != UNIFICATION_SWITCH and VARIABLES.matches(name) and ! capture_document.SETTINGS.matches(name) {
      return Err(tables.unsupported(f"{name} in the environment; put it in Cargo's configuration"))
    }
    if name in COMPILER_VARIABLES {
      compiler[name] = entry.value.utf8()?
    }
  }
  Ambient(
    cargo_home: capture_document.cargo_home()?.display(),
    incremental: if e"CARGO_INCREMENTAL" is Ok(_) { e"CARGO_INCREMENTAL"? } else { null },
    ci: e"CI" is Ok(_) or e"TF_BUILD" is Ok(_), compiler:, given: capture_document.environment()?,
    unified: unified()?,
  )
}

pure merged(lower: Any, upper: Any, what: Str) -> Result[Any, Error] {
  if lower.require(Map[Any]) is Ok(_) and upper.require(Map[Any]) is Ok(_) {
    var both = lower.require(Map[Any])?
    for {key, value} in upper.require(Map[Any])? {
      both[key] = if key in both { merged(both.get(key)?, value, f"{what}.{key}")? } else { value }
    }
    return Ok(both)
  }
  if lower.require(List[Any]) is Ok(_) and upper.require(List[Any]) is Ok(_) {
    return Ok(lower.require(List[Any])?.extend(upper.require(List[Any])?))
  }
  let alike = [
    lower.require(Str) is Ok(_) and upper.require(Str) is Ok(_), lower.require(Int) is Ok(_) and upper.require(Int) is Ok(_),
    lower.require(Bool) is Ok(_) and upper.require(Bool) is Ok(_),
  ]
  if true not in alike {
    return Err(tables.PlanError.Malformed(f"two configuration files disagree about the type of {what}"))
  }
  upper
}

## The index of each registry that the configuration names.
export pure registries(config: Map[Any]) -> Result[Map[Str], Error] {
  var found: Map[Str] = {}
  for {key, value} in tables.table(config, "registries")? {
    let index = tables.text(value.require(Map[Any])?, "index")?
    if index != "" {
      found[key] = index
    }
  }
  found
}

## Read the configuration that applies in `project`. A nearer directory wins over a farther one, and Cargo's home comes last.
export proc read(project: Path, cargo_home: Path) -> Result[Map[Any], Error] {
  let files = capture_source.config_files(path.absolute(project)?, path.absolute(cargo_home)?)
  let above = files[2..]
  let nearest_first = if files[0] in above { above } else { above.extend(files[..2]) }
  var config: Any = {}
  var env_sources: Map[Path] = {}
  var next = nearest_first.len()
  while next > 0 {
    next -= 2
    for file in [nearest_first[next + 1], nearest_first[next]] {
      if file.exists()? {
        let contents = toml.read(file)?.require(Map[Any])?
        for {key, value} in tables.table(contents, "env")? {
          if value is Str or "value" in value.require(Map[Any])? {
            env_sources[key] = file.parent().parent()
          }
        }
        config = merged(config, contents, "the configuration")?
        break
      }
    }
  }
  var result = config.require(Map[Any])?
  var env_entries = tables.table(result, "env")?
  for {key, value} in env_entries {
    continue when value is Str
    var entry = value.require(Map[Any])?
    continue unless (entry.get("relative") ?? false).require(Bool)
    let original = entry.get("value")?.require(Str)?
    let base = env_sources.get(key)?
    entry["value"] = if original.starts_with("/") { original } else { (base / original).display() }
    entry["relative"] = false
    env_entries[key] = entry
  }
  if "env" in result { result["env"] = env_entries }
  tables.only(result, FIELDS, "Cargo's configuration")?
  tables.only(tables.table(result, "build")?, BUILD_FIELDS, "build of Cargo's configuration")?
  if "feature-unification" in tables.table(result, "resolver")? {
    return Err(tables.unsupported(f"'feature-unification' in resolver of Cargo's configuration; set {UNIFICATION}"))
  }
  result
}
