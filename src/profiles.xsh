##! The compiler settings that a profile gives each package.
use capture_model as model
use tables

## A profile's settings for one unit. A deferred value is Cargo's own choice, which it settles once it knows the other units.
export type Settings = {profile: model.Profile, debuginfo_deferred: Bool, strip_deferred: Bool}

## A profile of the workspace, with the tables of those that it inherits from below its own. `release` says that they start at Cargo's release profile and not at its dev profile.
export type Chosen = {name: Str, release: Bool, table: Map[Any]}

# Cargo refuses these as names, or they are directories that it uses itself.
const RESERVED = ["bench", "build", "debug", "doc", "examples", "incremental", "deps", "package", "test", "tmp"]

const NAME = rx"^[A-Za-z0-9_-]+$"

const OVERRIDE_FIELDS = [
  "opt-level", "debug", "split-debuginfo", "strip", "debug-assertions", "overflow-checks", "incremental",
  "codegen-units", "codegen-backend",
]
const PROFILE_FIELDS = [
  "opt-level", "debug", "split-debuginfo", "strip", "debug-assertions", "overflow-checks", "incremental",
  "codegen-units", "codegen-backend", "lto", "panic", "rpath", "build-override", "package",
]

pure initial(name: Str, release: Bool) -> model.Profile {
  let development = ! release
  model.Profile(
    name:, opt_level: if development { "0" } else { "3" }, lto: "false", codegen_backend: "", codegen_units: 0,
    debuginfo: if development { "2" } else { "none" }, split_debuginfo: "", debug_assertions: development,
    overflow_checks: development, rpath: false, incremental: development, panic: "unwind", strip: "none",
  )
}

pure debug_word(value: Any) -> Result[Str, Error] {
  match value {
    on is Bool => Ok(if on { "2" } else { "none" })
    level is Int => if level in [0, 1, 2] {
      Ok(if level == 0 { "none" } else { f"{level}" })
    } else {
      Err(tables.PlanError.Malformed(f"debug = {level}"))
    }
    word is Str => match word {
      "none" => Ok("none")
      "limited" => Ok("1")
      "full" => Ok("2")
      "line-tables-only" => Ok(word)
      "line-directives-only" => Ok(word)
      else => Err(tables.PlanError.Malformed(f"debug = '{word}'"))
    }
    else => Err(tables.PlanError.Malformed("the type of debug in a profile"))
  }
}

pure lto_word(value: Any) -> Result[Str, Error] {
  match value {
    on is Bool => Ok(if on { "true" } else { "false" })
    word is Str => Ok(if word in ["off", "n", "no", "none"] { "off" } else { word })
    else => Err(tables.PlanError.Malformed("the type of lto in a profile"))
  }
}

pure strip_word(value: Any) -> Result[Str, Error] {
  match value {
    on is Bool => Ok(if on { "symbols" } else { "none" })
    word is Str => Ok(word)
    else => Err(tables.PlanError.Malformed("the type of strip in a profile"))
  }
}

pure level_word(value: Any) -> Result[Str, Error] {
  match value {
    level is Int => Ok(f"{level}")
    word is Str => Ok(word)
    else => Err(tables.PlanError.Malformed("the type of opt-level in a profile"))
  }
}

pure overlaid(on: Settings, table: Map[Any]) -> Result[Settings, Error] {
  let old = on.profile
  let deferred = on.debuginfo_deferred and "debug" not in table
  Settings(
    profile: model.Profile(
      name: old.name,
      opt_level: level_word(table.get("opt-level") ?? old.opt_level)?,
      lto: if "lto" in table { lto_word(table.get("lto")?)? } else { old.lto },
      codegen_backend: tables.text(table, "codegen-backend", missing: old.codegen_backend)?,
      codegen_units: (table.get("codegen-units") ?? old.codegen_units).require(Int)?,
      debuginfo: if "debug" in table { debug_word(table.get("debug")?)? } else { old.debuginfo },
      split_debuginfo: tables.text(table, "split-debuginfo", missing: old.split_debuginfo)?,
      debug_assertions: tables.flag(table, "debug-assertions", old.debug_assertions)?,
      overflow_checks: tables.flag(table, "overflow-checks", old.overflow_checks)?,
      rpath: tables.flag(table, "rpath", old.rpath)?,
      incremental: tables.flag(table, "incremental", old.incremental)?,
      panic: tables.text(table, "panic", missing: old.panic)?,
      strip: if "strip" in table { strip_word(table.get("strip")?)? } else { old.strip },
    ),
    debuginfo_deferred: deferred,
    strip_deferred: on.strip_deferred and "strip" not in table,
  )
}

pure joined(lower: Map[Any], upper: Map[Any]) -> Result[Map[Any], Error] {
  var both = lower
  for {key, value} in upper {
    both[key] = if key in lower and value.require(Map[Any]) is Ok(_) {
      joined(tables.table(lower, key)?, value.require(Map[Any])?)?
    } else {
      value
    }
  }
  both
}

pure own_table(document: Map[Any], config: Map[Any], name: Str) -> Result[Map[Any], Error] {
  let both = joined(
    tables.table(tables.table(document, "profile")?, name)?, tables.table(tables.table(config, "profile")?, name)?,
  )?
  tables.only(both, if name in ["dev", "release", "test"] { PROFILE_FIELDS } else { PROFILE_FIELDS.push("inherits") }, f"profile {name}")?
  tables.only(tables.table(both, "build-override")?, OVERRIDE_FIELDS, f"profile {name}.build-override")?
  for {key, value} in tables.table(both, "package")? {
    tables.only(value.require(Map[Any])?, OVERRIDE_FIELDS, f"profile {name}.package.{key}")?
    if key != "*" and ! rx"^[A-Za-z0-9_-]+(@[0-9][^ ]*)?$".matches(key) {
      return Err(tables.unsupported(f"the package specification of profile {name}.package.'{key}'"))
    }
  }
  both
}

## Whether a caller may ask for the profile `name`. `test` is only for what `cargo test` builds by itself.
export pure may_ask(name: Str) -> Bool {
  NAME.matches(name) and name not in RESERVED
}

## The profile `name` of the workspace: its table and those that it inherits from, each with the configuration's on top. `test` inherits from `dev`.
export pure chosen(document: Map[Any], config: Map[Any], name: Str) -> Result[Chosen, Error] {
  var table = own_table(document, config, name)?
  var seen = [name]
  while seen[seen.len() - 1] not in ["dev", "release"] {
    let last = seen[seen.len() - 1]
    let base = if last == "test" { "dev" } else { tables.text(own_table(document, config, last)?, "inherits", missing: "")? }
    return Err(tables.PlanError.Malformed(f"the profile {last} does not exist or does not say what it inherits from")) when base == ""
    return Err(tables.PlanError.Malformed(f"the profile {name} inherits from itself")) when base in seen
    table = joined(own_table(document, config, base)?, table)?
    seen += [base]
  }
  Chosen(name:, release: seen[seen.len() - 1] == "release", table:)
}

## The settings of a unit of the package `package` `version`. `on_host` is for units that only run during the build, `unwind` for those that must be able to unwind, and `incremental` is what the environment or the configuration says instead of the profile.
export pure settings(
  chosen: Chosen, package: Str, version: Str, member: Bool, local: Bool, on_host: Bool, unwind: Bool, incremental: Bool?,
) -> Result[Settings, Error] {
  let {name, release, table} = chosen
  var found = overlaid(Settings(profile: initial(name, release), debuginfo_deferred: false, strip_deferred: true), table)?
  if on_host {
    found = {
      ...found,
      profile: {...found.profile, opt_level: "0", codegen_units: 0},
      debuginfo_deferred: true,
    }
    found = overlaid(found, tables.table(table, "build-override")?)?
  }
  let overrides = tables.table(table, "package")?
  if ! member {
    found = overlaid(found, tables.table(overrides, "*")?)?
  }
  let named = [key for key in overrides.keys() if key in [package, f"{package}@{version}"]]
  if named.len() > 1 {
    return Err(tables.PlanError.Malformed(f"two overrides of profile {name} name {package}"))
  }
  for key in named {
    found = overlaid(found, tables.table(overrides, key)?)?
  }
  {
    ...found,
    profile: {
      ...found.profile,
      panic: if unwind { "unwind" } else { found.profile.panic },
      incremental: local and (incremental ?? found.profile.incremental),
    },
  }
}

## The settings of running a build script for a unit with these.
export pure for_running(settings: Settings) -> Settings {
  let {name, opt_level, debuginfo, debug_assertions, ..} = settings.profile
  Settings(
    profile: model.Profile(
      name:, opt_level:, lto: "false", codegen_backend: "", codegen_units: 0, debuginfo:, split_debuginfo: "",
      debug_assertions:, overflow_checks: false, rpath: false, incremental: false, panic: "unwind", strip: "none",
    ),
    debuginfo_deferred: settings.debuginfo_deferred,
    strip_deferred: true,
  )
}

pure bit(value: Bool) -> Str {
  if value { "1" } else { "0" }
}

pure place(word: Str, order: List[Str]) -> Str {
  for index, known in order {
    return f"{index}" when known == word
  }
  f"{order.len()}{word}"
}

## Text that sorts as Cargo orders profiles.
export pure sort_key(profile: model.Profile) -> Result[Str, Error] {
  let units = f"{profile.codegen_units}"
  [
    profile.name, profile.opt_level, place(profile.lto, ["off", "false", "true"]), profile.codegen_backend,
    "0".repeat(10 - units.byte_len())? + units,
    place(profile.debuginfo, ["none", "line-directives-only", "line-tables-only", "1", "2"]), profile.split_debuginfo,
    bit(profile.debug_assertions), bit(profile.overflow_checks), bit(profile.rpath), bit(profile.incremental),
    place(profile.panic, ["unwind", "abort", "immediate-abort"]), place(profile.strip, ["none"]),
  ].join("\t")
}
