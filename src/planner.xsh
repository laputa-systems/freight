##! Works out the build that Cargo would do, without starting Cargo.
use capture_document
use capture_model as model
use capture_source
use checkouts
use configuration
use crates
use features
use followed_cargo
use git_checkout
use inputs
use lockfile
use profiles
use standard
use tables
use units
use workspace

## The arguments of `cargo build` or, with `testing`, of `cargo test --no-run` that a plan depends on. `profile` is empty for the one that Cargo takes by itself. `library` is null without `-Z build-std`. `root_flags` are the compiler flags after `--`, as `cargo rustc` takes them.
export type Options = {
  testing: Bool,
  profile: Str,
  all_members: Bool,
  packages: List[Str],
  only: units.Filter,
  target: Str,
  features: features.Request,
  library: standard.Wanted?,
  root_flags: List[Str],
}

## What to plan: the build of the workspace in `root` with a toolchain. `crates` is where the locked crates are unpacked.
export type Request = {toolchain: Str, root: Str, crates: Str, options: Options, ambient: configuration.Ambient}

## The arguments of `cargo build`, taken apart. With `offline`, no crate is downloaded.
export type Arguments = {options: Options, offline: Bool}

## A finished plan. `inputs` is null when a file changed while it was read, so that nobody can tell later which state was planned.
export type Planned = {capture: model.Capture, inputs: inputs.Inputs?}

## Read the arguments of `cargo build` or, with `testing`, of `cargo test`. One that the planner does not know is an error.
export pure arguments(words: List[Str], testing: Bool) -> Result[Arguments, Error] {
  var asked: List[Str] = []
  var all_members = false
  var offline = false
  var target = ""
  var packages: List[Str] = []
  var only = units.DEFAULT
  var root_flags: List[Str] = []
  var names: List[Str] = []
  var all = false
  var default = true
  var unstable: Map[List[Str]] = {}
  var index = 0
  while index < words.len() {
    let cut = words[index].split("=", maxsplit: 1)
    let word = cut[0]
    index += 1
    if word.starts_with("-Z") {
      var option = words[index - 1].byte_slice(2)
      if option == "" and index < words.len() {
        option = words[index]
        index += 1
      }
      let parts = option.split("=", maxsplit: 1)
      if parts[0] not in ["build-std", "build-std-features"] {
        return Err(tables.unsupported(f"the argument -Z {parts[0]}"))
      }
      unstable[parts[0]] = if parts.len() > 1 { [name for name in parts[1].split(",") if name != ""] } else { [] }
      continue
    }
    match word {
      "--release" => { asked += ["release"] }
      "-r" => { asked += ["release"] }
      "--workspace" => { all_members = true }
      "--offline" => { offline = true }
      # A lockfile that does not fit is always an error here.
      "--locked" => {}
      "--all-features" => { all = true }
      "--no-default-features" => { default = false }
      "--lib" => { only = {...only, lib: true} }
      "--bins" => { only = {...only, all_bins: true} }
      "--" => {
        if testing {
          return Err(tables.unsupported("arguments after '--' for tests that it only builds"))
        }
        root_flags = words[index..]
        break
      }
      else => {
        if word == "--tests" and testing {
          only = {...only, all_tests: true}
          continue
        }
        if word == "--doc" and testing {
          only = {...only, examples_in_docs: true}
          continue
        }
        if word not in ["--target", "--profile", "--features", "-F", "--package", "-p", "--bin", "--test"] or (word == "--test" and ! testing) {
          return Err(tables.unsupported(f"the argument {word}"))
        }
        var value = ""
        if cut.len() > 1 {
          value = cut[1]
        } else if index < words.len() {
          value = words[index]
          index += 1
        }
        if value == "" {
          return Err(tables.PlanError.Malformed(f"{word} needs a value"))
        }
        if word == "--profile" {
          return Err(tables.unsupported(f"--profile {value}")) when ! profiles.may_ask(value)
          asked += [value]
        } else if word in ["--package", "-p"] {
          packages += [value]
        } else if word == "--bin" {
          only = {...only, bins: only.bins.push(value)}
        } else if word == "--test" {
          only = {...only, tests: only.tests.push(value)}
        } else if word != "--target" {
          names += value.replace(",", with: " ").words()
        } else if target != "" {
          return Err(tables.unsupported("more than one --target"))
        } else {
          target = value
        }
      }
    }
  }
  return Err(tables.PlanError.Malformed(f"two profiles: {asked.join(" and ")}")) when set.from(asked).len() > 1
  let library: standard.Wanted? = if let Ok(crates) = unstable.get("build-std") {
    standard.Wanted(crates:, features: unstable.get("build-std-features") ?? standard.DEFAULT_FEATURES)
  } else {
    null
  }
  if library != null and only.examples_in_docs {
    return Err(tables.unsupported("--doc with -Z build-std"))
  }
  Arguments(
    options: Options(
      testing:, profile: if asked.is_empty() { "" } else { asked[0] }, all_members:, packages:, only:, target:, features: features.Request(names:, all:, default:),
      library:, root_flags:,
    ),
    offline:,
  )
}

# The members that Cargo builds with these options.
pure selection(space: workspace.Workspace, options: Options) -> Result[List[Str], Error] {
  return Ok(space.members) when options.all_members
  return Ok(space.defaults) when options.packages.is_empty()
  let named = [{id: id, name: space.packages.get(id)?.manifest.name} for id in space.members]
  for name in options.packages {
    if name not in [member.name for member in named] {
      return Err(tables.unsupported(f"-p {name}, which names no member of the workspace"))
    }
  }
  Ok([member.id for member in named if member.name in options.packages])
}

pure incremental(config: Map[Any], ambient: configuration.Ambient) -> Result[Bool?, Error] {
  if let asked = ambient.incremental {
    return asked == "1"
  }
  let build = tables.table(config, "build")?
  if "incremental" in build {
    return build.get("incremental")?.require(Bool)?
  }
  if ambient.ci { false } else { null }
}

# Cargo refuses a package that asks for a newer compiler. The standard library in a toolchain is made for its compiler.
pure check_compiler(version: Str, space: workspace.Workspace, plan: units.Plan) -> Result[Unit, Error] {
  let own = [number as Int for number in version.words()[1].split("-")[0].split(".")]
  for id in set.from([unit.package for unit in plan.units if ! model.is_standard(unit.package)]) {
    let package = space.packages.get(id)?.manifest
    continue when package.rust_version == ""

    let wanted = [number as Int for number in package.rust_version.split(".")]
    for index, number in wanted {
      if number > own[index] {
        return Err(tables.PlanError.Malformed(f"{package.name} {package.version} needs rustc {package.rust_version}"))
      }
      break when number < own[index]
    }
  }
}

# What Cargo takes for rustdoc and Freight does not.
const RUSTDOC_VARIABLES = ["RUSTDOC", "RUSTDOCFLAGS", "CARGO_ENCODED_RUSTDOCFLAGS", "CARGO_BUILD_RUSTDOC", "CARGO_BUILD_RUSTDOCFLAGS"]

pure check_rustdoc(config: Map[Any]) -> Result[Unit, Error] {
  for {key: name, value} in tables.table(config, "target")?.set("build", tables.table(config, "build")?) {
    let table = value.require(Map[Any])?
    for field in ["rustdoc", "rustdocflags"] {
      return Err(tables.unsupported(f"{field} for {name} in Cargo's configuration")) when field in table
    }
  }
}

## Describe the build that `cargo build` does in `project`, the root of a workspace.
export proc request(toolchain: Path, project: Path, cache: Path, options: Options) -> Result[Request, Error] {
  if options.only.examples_in_docs {
    for name in RUSTDOC_VARIABLES {
      return Err(tables.unsupported(f"{name} in the environment")) when (env.get(name) ?? "") != ""
    }
  }
  Request(
    toolchain: path.absolute(toolchain)?.display(), root: path.absolute(project)?.resolve()?.display(),
    crates: path.absolute(cache)?.display(), options:, ambient: configuration.ambient()?,
  )
}

## Plan a build. The locked crates that the cache does not have yet are downloaded into it, unless `offline` is set.
export proc plan(request: Request, offline: Bool) -> Result[Planned, Error] {
  let started = time.now()
  let {options, ambient, ..} = request
  let target = capture_document.requested(ambient.given, options.target)
  if options.library != null and target == "" {
    return Err(tables.PlanError.Malformed("-Z build-std needs --target"))
  }
  let root = Path(request.root)
  let cargo_home = Path(ambient.cargo_home)
  let keeps_debuginfo = followed_cargo.keeps_debuginfo(Path(request.toolchain))?
  let absent = [file.display() for file in capture_source.config_files(root, cargo_home) if ! file.exists()?]
  let config = configuration.read(root, cargo_home)?
  check_rustdoc(config)? when options.only.examples_in_docs
  let tools = capture_document.compiler(Path(request.toolchain), config, target, ambient.given)?
  let locked = lockfile.read(root / "Cargo.lock")?
  let unpacked = crates.unpacked(lockfile.external(locked), Path(request.crates), offline:)?
  let trees = git_checkout.checked_out(lockfile.commits(locked), Path(request.crates), offline:)?
  let commits = {[entry.key]: checkouts.read(entry.value)? for entry in trees}
  let registries = configuration.registries(config)?
  let on = workspace.Platforms(host: tools.host, requested: target, cfgs: tools.cfgs)
  let space = workspace.read(root, locked, unpacked, commits, registries, on, options.testing)?
  let library = if let wanted = options.library { standard.read(Path(request.toolchain), wanted, on)? } else { null }
  let selected = selection(space, options)?
  let unified = if ambient.unified { space.members } else { selected }
  let name = if options.profile != "" { options.profile } else if options.testing { "test" } else { "dev" }
  let profile = profiles.chosen(space.document, config, name)?
  let found = units.plan(
    space, features.resolve(space, unified, options.features)?,
    units.Goal(
      selected:, only: options.only, testing: options.testing, profile:,
      incremental: incremental(config, ambient)?, target: tools.target, explicit_target: target != "",
      keeps_debuginfo:, library:,
    ),
  )?
  check_compiler(tools.version, space, found)?
  let details = if library == null { space.details } else { space.details.extend(library.details) }
  let capture = capture_document.document(tools, root, root, details, found.units, found.roots, profile.release, options.root_flags)?
  let decide = space.above.push(followed_cargo.record(Path(request.toolchain)))
  let sources = capture.sources.extend([capture_source.describe(file)? for file in decide])
  let looked_for = absent.extend([file.display() for file in space.above])
  Planned(
    capture:,
    inputs: if inputs.settled(sources, looked_for, started) {
      inputs.Inputs(
        sources:, layouts: space.layouts, folders: space.folders,
        crates: [package.root for package in capture.packages.values() if ! package.local],
      )
    } else {
      null
    },
  )
}
