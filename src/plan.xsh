##! Works out the build that Cargo would do and writes it as a capture document, without starting Cargo.
use capture_document
use configuration
use crates
use features
use lockfile
use profiles
use tables
use units
use workspace

type Options = {release: Bool, all_members: Bool, offline: Bool, target: Str, request: features.Request}

pure options(arguments: List[Str]) -> Result[Options, Error] {
  var release = false
  var all_members = false
  var offline = false
  var target = ""
  var names: List[Str] = []
  var all = false
  var default = true
  var index = 0
  while index < arguments.len() {
    let cut = arguments[index].split("=", maxsplit: 1)
    let word = cut[0]
    index += 1
    match word {
      "--release" => { release = true }
      "-r" => { release = true }
      "--workspace" => { all_members = true }
      "--offline" => { offline = true }
      "--all-features" => { all = true }
      "--no-default-features" => { default = false }
      else => {
        if word not in ["--target", "--features", "-F"] {
          return Err(tables.unsupported(f"the argument {word}"))
        }
        var value = ""
        if cut.len() > 1 {
          value = cut[1]
        } else if index < arguments.len() {
          value = arguments[index]
          index += 1
        }
        if value == "" {
          return Err(tables.PlanError.Malformed(f"{word} needs a value"))
        }
        if word != "--target" {
          names += value.replace(",", with: " ").words()
        } else if target != "" {
          return Err(tables.unsupported("more than one --target"))
        } else {
          target = value
        }
      }
    }
  }
  Options(release:, all_members:, offline:, target:, request: features.Request(names:, all:, default:))
}

proc incremental(config: Map[Any]) -> Result[Bool?, Error] {
  if e"CARGO_INCREMENTAL" is Ok(_) {
    return e"CARGO_INCREMENTAL"? == "1"
  }
  let build = tables.table(config, "build")?
  if "incremental" in build {
    return build.get("incremental")?.require(Bool)?
  }
  if e"CI" is Ok(_) or e"TF_BUILD" is Ok(_) { false } else { null }
}

# Cargo refuses a package that asks for a newer compiler.
pure check_compiler(version: Str, space: workspace.Workspace, plan: units.Plan) -> Result[Unit, Error] {
  let own = [number as Int for number in version.words()[1].split("-")[0].split(".")]
  for id in set.from([unit.package for unit in plan.units]) {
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

## Plan the build that `cargo build CARGO_ARGS` does in `project`, the root of a workspace, with the toolchain at `toolchain`, and write it to `out`. The locked crates that `cache` does not have yet are downloaded into it, unless CARGO_ARGS has `--offline`.
cli main(toolchain: Path, project: Path, cache: Path, out: Path, ...cargo_args: List[Str]) {
  let asked = options(cargo_args)?
  let root = path.absolute(project)?.resolve()?
  let config = configuration.read(root, Path(e"CARGO_HOME" ?? f"{e"HOME"?}/.cargo"))?
  let tools = capture_document.compiler(toolchain, config, asked.target)?
  let locked = lockfile.read(root / "Cargo.lock")?
  let unpacked = crates.unpacked(lockfile.external(locked), cache, offline: asked.offline)?
  let space = workspace.read(root, locked, unpacked, {host: tools.host, target: tools.target, cfgs: tools.cfgs})?
  let selected = if asked.all_members { space.members } else { space.defaults }
  let profile = if asked.release { "release" } else { "dev" }
  let plan = units.plan(
    space, features.resolve(space, selected, asked.request)?,
    units.Goal(
      selected:, profile:, profile_table: profiles.table(space.document, config, profile)?,
      incremental: incremental(config)?, target: tools.target, explicit_target: asked.target != "",
    ),
  )?
  for unit in plan.units {
    if unit.profile.incremental {
      return Err(tables.unsupported(f"incremental compilation, which {unit.package} asks for"))
    }
  }
  check_compiler(tools.version, space, plan)?
  capture_document.save(
    capture_document.document(tools, project, root, space.details, plan.units, plan.roots)?, out,
  )?
}
