##! Turns a captured build into Buildlib tasks: file names, unit hashes, rustc arguments, environments and dependencies, by the rules of the Cargo that `docs/differences.md` names.
use c_build as make
use capture_model as model
use launch_model as launch
use profiles

## A capture that Freight cannot build.
export error GraphError = Unsupported | Malformed

## Where and how a captured build runs. An empty `wrapper` runs rustc directly.
export type Settings = {
  target_dir: Str,
  xsh: Path,
  launcher: Path,
  wrapper: Str,
  config_env: Map[Str],
}

## The tasks of a build. `early` names, for a task, the dependencies whose metadata is enough for it to start. `primary` holds the hashes of the compiles whose package the build was asked for. `programs` holds the test programs in the order in which Cargo runs them, `doctests` what tests the examples in the documentation of a library, and `binaries` those that a test can start.
export type Plan = {
  tasks: List[make.MakeTask], early: Map[List[Str]], primary: List[Str], programs: List[TestProgram], doctests: List[TestProgram],
  binaries: List[Binary],
}

## A binary of the build, by its file name. `reach` holds the directories of the local packages that it is compiled from.
export type Binary = {name: Str, reach: List[Str]}

## What is known of a test program before it is built. Its variables come from the build scripts whose results are in `scripts`, then `env`, then `defaults` for a variable that is still not set. `searched` holds the results of all build scripts, whose directories below `root` it finds libraries in, before those in `library_dirs`. It can run when the tasks in `needs` are finished. `reach` holds the directories of the local packages that it is compiled from. For the `doc` kind, the examples of a library, the program is rustdoc with `arguments`, and it also needs the words of the build scripts.
export type TestProgram = {
  package: Str,
  kind: Str,
  target: Str,
  executable: Str,
  arguments: List[Str],
  runner: List[Str],
  cwd: Str,
  env: Map[Str],
  defaults: Map[Str],
  scripts: List[Str],
  searched: List[Str],
  root: Str,
  library_dirs: List[Str],
  scratch: Str,
  own_main: Bool,
  needs: List[Str],
  reach: List[Str],
}

type Names = {hash: Str, dir: Str, task: Str}
type Closure = {to_link: List[Int], plugins: List[Int]}
type Pending = {index: Int, lto: Str}

const LINKABLE = ["lib", "rlib", "dylib", "proc-macro"]
const PIPELINED = ["lib", "rlib"]

pure crate_name(target: model.Target) -> Str {
  target.name.replace("-", with: "_")
}

pure has_own_main(package: model.Package, unit: model.BuildUnit) -> Bool {
  (if is_library(unit) { "lib" } else { f"{unit.target.kind[0]} {unit.target.name}" }) in package.own_main
}

pure is_script(unit: model.BuildUnit) -> Bool {
  "custom-build" in unit.target.kind
}

pure is_run(unit: model.BuildUnit) -> Bool {
  unit.mode == "run-custom-build"
}

pure for_host(unit: model.BuildUnit) -> Bool {
  is_script(unit) or "proc-macro" in unit.target.kind
}

pure is_test(unit: model.BuildUnit) -> Bool {
  unit.mode == "test"
}

# rustdoc builds and runs these itself, after everything else.
pure is_doctest(unit: model.BuildUnit) -> Bool {
  unit.mode == "doctest"
}

pure is_library(unit: model.BuildUnit) -> Bool {
  ! any_of(unit.target.kind, ["bin", "example", "test", "custom-build"])
}

# A test is a program, whatever its target is otherwise.
pure crate_types(unit: model.BuildUnit) -> List[Str] {
  if is_test(unit) or is_doctest(unit) { ["bin"] } else { unit.target.crate_types }
}

pure is_executable(unit: model.BuildUnit) -> Bool {
  "bin" in unit.target.kind or ("example" in unit.target.kind and unit.target.crate_types == ["bin"])
}

pure any_of(types: List[Str], wanted: List[Str]) -> Bool {
  true in [crate_type in wanted for crate_type in types]
}

pure is_linkable(unit: model.BuildUnit) -> Bool {
  is_library(unit) and any_of(unit.target.crate_types, LINKABLE)
}

pure needs_objects(unit: model.BuildUnit) -> Bool {
  false in [crate_type in PIPELINED for crate_type in crate_types(unit)]
}

## The unit indices with every dependency before its dependents.
export pure build_order(units: List[model.BuildUnit]) -> Result[List[Int], Error] {
  var state: Map[Int] = {}
  var order: List[Int] = []
  for start in range(units.len()) {
    var stack = [start]
    while ! stack.is_empty() {
      let index = stack[stack.len() - 1]
      let key = f"{index}"
      let seen = state.get(key) ?? 0
      if seen == 2 {
        stack = stack[0..stack.len() - 1]
        continue
      }
      if seen == 1 {
        state[key] = 2
        order += [index]
        stack = stack[0..stack.len() - 1]
        continue
      }
      state[key] = 1
      for dependency in units[index].dependencies {
        let next = state.get(f"{dependency.index}") ?? 0
        if next == 1 {
          return Err(GraphError.Malformed(f"cycle through {units[index].package}"))
        }
        if next == 0 {
          stack += [dependency.index]
        }
      }
    }
  }
  order
}

pure object_lto(types: List[Str]) -> Str {
  if false in [crate_type == "dylib" for crate_type in types] { "both" } else { "object" }
}

pure needs_object(types: List[Str]) -> Bool {
  any_of(types, ["bin", "staticlib", "cdylib", "dylib", "proc-macro"])
}

pure merged_lto(left: Str, right: Str) -> Str {
  return left when left == right or left.starts_with("run:")
  return right when right.starts_with("run:")
  return "off" when left == "off" or right == "off"

  "both"
}

pure unit_lto(unit: model.BuildUnit, parent: Str) -> Str {
  let types = crate_types(unit)
  return "object" when for_host(unit)

  if ! any_of(types, ["lib", "rlib", "dylib", "proc-macro"]) {
    return "object" when unit.profile.lto == "false"
    return "off" when unit.profile.lto == "off"
    return "run:" when unit.profile.lto == "true"

    return f"run:{unit.profile.lto}"
  }
  let objects = needs_object(types)
  if parent.starts_with("run:") {
    return if objects { object_lto(types) } else { "bitcode" }
  }
  return object_lto(types) when parent == "bitcode" and objects

  parent
}

pure root_lto(unit: model.BuildUnit) -> Str {
  return "object" when unit.profile.lto == "false" or for_host(unit)
  return "off" when unit.profile.lto == "off"

  if needs_object(unit.target.crate_types) { object_lto(unit.target.crate_types) } else { "bitcode" }
}

## Which of rustc's LTO modes each unit takes: `object`, `bitcode`, `both`, `off` or `run:KIND`.
export pure lto_modes(units: List[model.BuildUnit], roots: List[Int]) -> Map[Str] {
  var modes: Map[Str] = {}
  for root in roots {
    var stack = [Pending(index: root, lto: root_lto(units[root]))]
    while ! stack.is_empty() {
      let item = stack[stack.len() - 1]
      stack = stack[0..stack.len() - 1]
      let key = f"{item.index}"
      let wanted = unit_lto(units[item.index], item.lto)
      let known = modes.get(key) ?? ""
      let mode = if known == "" { wanted } else { merged_lto(wanted, known) }
      continue when mode == known

      modes[key] = mode
      for dependency in units[item.index].dependencies {
        stack += [Pending(index: dependency.index, lto: mode)]
      }
    }
  }
  modes
}

pure profile_dir(name: Str) -> Result[Str, Error] {
  match name {
    "dev" => Ok("debug")
    "test" => Ok("debug")
    else => if profiles.may_ask(name) { Ok(name) } else { Err(GraphError.Unsupported(f"profile '{name}'")) }
  }
}

pure artifact_dir(settings: Settings, platform: Str, profile: Str) -> Result[Str, Error] {
  let base = if platform == "" { settings.target_dir } else { f"{settings.target_dir}/{platform}" }
  f"{base}/{profile_dir(profile)?}"
}

pure package_of(capture: model.Capture, unit: model.BuildUnit) -> Result[model.Package, Error] {
  match capture.packages.get(unit.package) {
    Ok(package) => Ok(package)
    Err(_) => Err(GraphError.Malformed(f"no package {unit.package}"))
  }
}

pure root_flags(capture: model.Capture, index: Int) -> List[Str] {
  if index in capture.roots { capture.root_flags } else { [] }
}

pure unit_names(
  capture: model.Capture, settings: Settings, order: List[Int], modes: Map[Str],
) -> Result[Map[Names], Error] {
  var names: Map[Names] = {}
  for index in order {
    let unit = capture.units[index]
    let package = package_of(capture, unit)?
    let dependencies = [names.get(f"{dependency.index}")?.hash for dependency in unit.dependencies]
    let identity = json.encode({
      package: unit.package.replace(capture.workspace_root, with: "."),
      target: unit.target.name,
      kind: unit.target.kind,
      mode: unit.mode,
      platform: unit.platform,
      features: unit.features,
      # The directory shows it, and what `dev` and `test` compile alike is one unit.
      profile: {...unit.profile, name: ""},
      lto: modes.get(f"{index}") ?? "",
      rustc: capture.rustc_version,
      rustflags: if unit.platform == "" { capture.host_rustflags } else { capture.target_rustflags },
      root_flags: root_flags(capture, index),
      dependencies: dependencies |> sort(),
    })?
    let hash = bytes.from_text(identity).sha256().hex()[0..16]
    let dir = f"{artifact_dir(settings, unit.platform, unit.profile.name)?}/build/{package.name}/{hash}"
    names[f"{index}"] = Names(hash:, dir:, task: f"{package.name}-{hash}")
  }
  names
}

pure file_suffix(unit: model.BuildUnit, hash: Str) -> Str {
  let has_own_name = is_script(unit) or is_executable(unit) or any_of(unit.target.kind, ["dylib", "cdylib"])
  if has_own_name and ! is_test(unit) { "" } else { f"-{hash}" }
}

# The compiler leaves out what the target cannot be given.
pure produced(capture: model.Capture, unit: model.BuildUnit) -> List[Str] {
  let impossible = capture.impossible.get(if unit.platform == "" { capture.host } else { unit.platform }) ?? []
  [crate_type for crate_type in crate_types(unit) if crate_type not in impossible]
}

pure output_files(unit: model.BuildUnit, names: Names, types: List[Str]) -> Result[List[Str], Error] {
  let name = crate_name(unit.target)
  let suffix = file_suffix(unit, names.hash)
  let base = f"{names.dir}/out/lib{name}{suffix}"
  collect {
    for crate_type in types {
      yield match crate_type {
        "bin" => f"{names.dir}/out/{name}{suffix}"
        "lib" => f"{base}.rlib"
        "rlib" => f"{base}.rlib"
        "dylib" => f"{base}.so"
        "cdylib" => f"{base}.so"
        "proc-macro" => f"{base}.so"
        "staticlib" => f"{base}.a"
        else => { return Err(GraphError.Unsupported(f"crate type '{crate_type}'")) }
      }
    }
  }
}

pure link_outputs(capture: model.Capture, unit: model.BuildUnit, names: Names) -> Result[List[Str], Error] {
  output_files(unit, names, produced(capture, unit))
}

pure has_metadata(unit: model.BuildUnit) -> Bool {
  ! is_script(unit) and any_of(crate_types(unit), ["lib", "rlib", "dylib"])
}

pure metadata_output(unit: model.BuildUnit, names: Names) -> Str {
  f"{names.dir}/out/lib{crate_name(unit.target)}{file_suffix(unit, names.hash)}.rmeta"
}

pure needs_only_metadata(unit: model.BuildUnit, dependency: model.BuildUnit) -> Bool {
  ! is_run(unit) and is_linkable(dependency) and ! needs_objects(unit) and ! needs_objects(dependency)
}

pure early_dependencies(units: List[model.BuildUnit], names: Map[Names]) -> Result[Map[List[Str]], Error] {
  var early: Map[List[Str]] = {}
  for index, unit in units {
    let enough = [
      names.get(f"{dependency.index}")?.task for dependency in unit.dependencies
      if needs_only_metadata(unit, units[dependency.index])
    ]
    let own = names.get(f"{index}")?
    if ! enough.is_empty() {
      early[own.task] = enough
    }
  }
  early
}

pure extern_files(capture: model.Capture, unit: model.BuildUnit, dependency: model.BuildUnit, names: Names) -> Result[List[Str], Error] {
  if needs_only_metadata(unit, dependency) {
    return [metadata_output(dependency, names)]
  }
  let linkable = output_files(dependency, names, [name for name in produced(capture, dependency) if name in LINKABLE])?
  if has_metadata(dependency) { linkable.push(metadata_output(dependency, names)) } else { linkable }
}

pure lto_words(mode: Str) -> List[Str] {
  match mode {
    "object" => ["-C", "embed-bitcode=no"]
    "bitcode" => ["-C", "linker-plugin-lto"]
    "both" => []
    "off" => ["-C", "lto=off", "-C", "embed-bitcode=no"]
    "run:" => ["-C", "lto"]
    else => ["-C", mode.replace("run:", with: "lto=")]
  }
}

pure profile_words(capture: model.Capture, unit: model.BuildUnit, mode: Str) -> List[Str] {
  let profile = unit.profile
  let triple = if unit.platform == "" { capture.host } else { unit.platform }
  let supported = capture.split_debuginfo.get(triple) ?? []
  collect {
    if profile.opt_level != "0" {
      yield @["-C", f"opt-level={profile.opt_level}"]
    }
    if profile.panic != "unwind" {
      yield @["-C", f"panic={profile.panic}"]
    }
    if profile.panic == "immediate-abort" {
      yield @["-Z", "unstable-options"]
    }
    yield @lto_words(mode)
    if profile.codegen_backend != "" {
      yield @["-Z", f"codegen-backend={profile.codegen_backend}"]
    }
    if profile.codegen_units != 0 {
      yield @["-C", f"codegen-units={profile.codegen_units}"]
    }
    if profile.debuginfo != "none" {
      yield @["-C", f"debuginfo={profile.debuginfo}"]
      if profile.split_debuginfo in supported {
        yield @["-C", f"split-debuginfo={profile.split_debuginfo}"]
      }
    }
  }
}

pure check_words(profile: model.Profile) -> List[Str] {
  let assertions = profile.debug_assertions
  let overflow = profile.overflow_checks
  collect {
    if profile.opt_level != "0" and assertions {
      yield @["-C", "debug-assertions=on"]
    }
    if profile.opt_level == "0" and ! assertions {
      yield @["-C", "debug-assertions=off"]
    }
    if overflow and ! assertions {
      yield @["-C", "overflow-checks=on"]
    }
    if assertions and ! overflow {
      yield @["-C", "overflow-checks=off"]
    }
  }
}

pure source_argument(capture: model.Capture, package: model.Package, unit: model.BuildUnit) -> Str {
  let prefix = capture.workspace_root + "/"
  if package.local and unit.target.src_path.starts_with(prefix) {
    unit.target.src_path.replace(prefix, with: "")
  } else {
    unit.target.src_path
  }
}

pure compile_cwd(capture: model.Capture, package: model.Package, unit: model.BuildUnit) -> Str {
  if package.local and unit.target.src_path.starts_with(capture.workspace_root + "/") {
    capture.workspace_root
  } else {
    package.root
  }
}

pure search_dirs(units: List[model.BuildUnit], index: Int, names: Map[Names]) -> Result[List[Str], Error] {
  var dirs: Set[Str] = set.empty()
  var visited: Set[Int] = set.empty()
  var stack = [
    dependency.index for dependency in units[index].dependencies if ! is_script(units[dependency.index])
  ]
  while ! stack.is_empty() {
    let current = stack[stack.len() - 1]
    stack = stack[0..stack.len() - 1]
    if current in visited {
      continue
    }
    visited = visited.add(current)
    continue when "proc-macro" in units[current].target.kind

    for dependency in units[current].dependencies {
      continue when is_script(units[dependency.index])

      dirs = dirs.add(names.get(f"{dependency.index}")?.dir + "/out")
      stack += [dependency.index]
    }
  }
  [dir for dir in dirs] |> sort()
}

pure script_closures(capture: model.Capture, order: List[Int]) -> Result[Map[Closure], Error] {
  var closures: Map[Closure] = {}
  for index in order {
    let unit = capture.units[index]
    var to_link: List[Int] = []
    var plugins: List[Int] = []
    if ! is_script(unit) {
      for dependency in unit.dependencies {
        if is_run(capture.units[dependency.index]) and dependency.index not in to_link {
          to_link += [dependency.index]
        }
      }
    }
    let sorted_dependencies = [
      {index: dependency.index, name: package_of(capture, capture.units[dependency.index])?.name}
      for dependency in unit.dependencies
    ] |> sort-by .name
    for dependency in sorted_dependencies {
      let below = closures.get(f"{dependency.index}")?
      if for_host(capture.units[dependency.index]) {
        plugins += [entry for entry in below.to_link if entry not in plugins]
      } else if is_linkable(capture.units[dependency.index]) {
        to_link += [entry for entry in below.to_link if entry not in to_link]
      }
    }
    closures[f"{index}"] = Closure(to_link:, plugins:)
  }
  closures
}

pure envify(name: Str) -> Str {
  name.upper().replace("-", with: "_")
}

pure base_env(settings: Settings, package: model.Package) -> Map[Str] {
  var env = package.env
  env["CARGO_MANIFEST_DIR"] = package.root
  env["CARGO_MANIFEST_PATH"] = package.manifest_path
  for entry in settings.config_env {
    if entry.key not in env {
      env[entry.key] = entry.value
    }
  }
  env
}

pure result_file(names: Names) -> Str {
  f"{names.dir}/run/result.json"
}

pure env_file(settings: Settings, names: Names) -> Str {
  f"{env_dir(settings)}/{names.task}"
}

## Where the launcher records the inherited variables that each task read.
export pure env_dir(settings: Settings) -> Path {
  Path(settings.target_dir) / ".freight/env"
}

pure linker_for(capture: model.Capture, unit: model.BuildUnit) -> Str {
  capture.linkers.get(if unit.platform == "" { capture.host } else { unit.platform }) ?? ""
}

# Where a test can write files, below the directory of its platform.
pure scratch_dir(settings: Settings, unit: model.BuildUnit) -> Str {
  if unit.platform == "" { f"{settings.target_dir}/tmp" } else { f"{settings.target_dir}/{unit.platform}/tmp" }
}

# The variables that tell an integration test where the programs of its package are.
pure program_paths(settings: Settings, package: model.Package, unit: model.BuildUnit) -> Result[Map[Str], Error] {
  let dir = artifact_dir(settings, unit.platform, unit.profile.name)?
  {["CARGO_BIN_EXE_" + name]: f"{dir}/{name}" for name in package.bins}
}

pure runner_for(capture: model.Capture, triple: Str) -> Result[List[Str], Error] {
  for target in capture.runners.keys() {
    if target.starts_with("cfg(") {
      return Err(GraphError.Unsupported(f"configuration target.'{target}'.runner"))
    }
  }
  let none: List[Str] = []
  let words = capture.runners.get(triple) ?? none
  if ! words.is_empty() and "/" in words[0] and ! words[0].starts_with("/") {
    return Err(GraphError.Unsupported(f"the runner {words[0]}, a path that depends on where it is configured"))
  }
  words
}

# For each unit, the directories of the local packages that it is compiled from.
pure reaches(capture: model.Capture, order: List[Int]) -> Result[Map[List[Str]], Error] {
  var found: Map[List[Str]] = {}
  for index in order {
    let unit = capture.units[index]
    let package = package_of(capture, unit)?
    var roots: List[Str] = if package.local { [package.root] } else { [] }
    for {index: below} in unit.dependencies {
      roots += [root for root in found.get(f"{below}")? if root not in roots]
    }
    found[f"{index}"] = roots
  }
  found
}

pure test_programs(
  capture: model.Capture, settings: Settings, names: Map[Names], closures: Map[Closure], reach: Map[List[Str]],
) -> Result[List[TestProgram], Error] {
  let all = [index for index in range(capture.units.len())]
  let runs = [names.get(f"{index}")? for index in all if is_run(capture.units[index])]
  let searched = [result_file(name) for name in runs]
  let scripts_done = [name.task for name in runs]
  # An integration test can look for the binary of another package without saying so.
  let binaries = [
    names.get(f"{index}")?.task for index in all
    if "bin" in capture.units[index].target.kind and ! is_test(capture.units[index]) and ! is_run(capture.units[index])
  ]
  collect {
    for index, unit in capture.units {
      continue unless is_test(unit)

      let package = package_of(capture, unit)?
      let own = names.get(f"{index}")?
      let triple = if unit.platform == "" { capture.host } else { unit.platform }
      let root = artifact_dir(settings, unit.platform, unit.profile.name)?
      let shared = [
        names.get(f"{other}")?.dir + "/out" for other in range(capture.units.len())
        if capture.units[other].platform == unit.platform and "dylib" in capture.units[other].target.kind
      ] |> sort()
      let is_integration = "test" in unit.target.kind
      let programs = if is_integration { program_paths(settings, package, unit)? } else { {} }
      yield TestProgram(
        package: package.name,
        kind: if is_library(unit) { "lib" } else { unit.target.kind[0] },
        target: unit.target.name,
        executable: link_outputs(capture, unit, own)?[0],
        arguments: [],
        runner: runner_for(capture, triple)?,
        cwd: package.root,
        env: {...base_env({...settings, config_env: {}}, package), ...programs},
        defaults: settings.config_env,
        scripts: [
          result_file(names.get(f"{entry}")?) for entry in closures.get(f"{index}")?.to_link
          if capture.units[entry].package == unit.package
        ],
        searched:,
        root:,
        library_dirs: [root, @shared, @toolchain_dirs(capture, package, triple)?],
        scratch: if is_integration { scratch_dir(settings, unit) } else { "" },
        own_main: has_own_main(package, unit),
        needs: [own.task, @scripts_done, @if is_integration { binaries } else { [] }],
        reach: reach.get(f"{index}")?,
      )
    }
  }
}

# Where a program of `package` finds the toolchain's shared libraries. Cargo keeps them away from a standard library that it builds itself, except for procedural macros.
pure toolchain_dirs(capture: model.Capture, package: model.Package, triple: Str) -> Result[List[Str], Error] {
  if capture.builds_standard and ! package.has_proc_macro { [] } else { [capture.libdirs.get(triple)?] }
}

pure extern_words(capture: model.Capture, unit: model.BuildUnit, names: Map[Names]) -> Result[List[Str], Error] {
  collect {
    for dependency in unit.dependencies {
      let other = capture.units[dependency.index]
      continue unless is_linkable(other)

      let options = [
        word for {word, set} in [
          {word: "priv", set: dependency.private}, {word: "noprelude", set: dependency.noprelude}, {word: "nounused", set: dependency.nounused},
        ] if set
      ]
      let prefix = if options.is_empty() { "" } else { options.join(",") + ":" }
      for file in extern_files(capture, unit, other, names.get(f"{dependency.index}")?)? {
        yield @["--extern", f"{prefix}{dependency.extern_crate_name}={file}"]
      }
    }
  }
}

pure feature_words(package: model.Package, unit: model.BuildUnit) -> List[Str] {
  let declared = [f"\"{feature}\"" for feature in package.features].join(", ")
  let enabled = [word for feature in unit.features for word in ["--cfg", f"feature=\"{feature}\""]]
  [@enabled, "--check-cfg", "cfg(docsrs,test)", "--check-cfg", f"cfg(feature, values({declared}))"]
}

# Where the build script of a unit's package wrote its files.
pure script_output(units: List[model.BuildUnit], unit: model.BuildUnit, names: Map[Names]) -> Result[Map[Str], Error] {
  {["OUT_DIR"]: names.get(f"{dependency.index}")?.dir + "/out" for dependency in unit.dependencies if is_run(units[dependency.index])}
}

# What tests the examples of each library that the build was asked for, as `cargo test --doc` does.
pure doctests(
  capture: model.Capture, settings: Settings, names: Map[Names], modes: Map[Str], closures: Map[Closure], reach: Map[List[Str]],
) -> Result[List[TestProgram], Error] {
  let runs = [names.get(f"{index}")? for index in range(capture.units.len()) if is_run(capture.units[index])]
  collect {
    for index, unit in capture.units {
      continue unless is_doctest(unit)

      let package = package_of(capture, unit)?
      let runner = runner_for(capture, if unit.platform == "" { capture.host } else { unit.platform })?
      let linker = linker_for(capture, unit)
      let root = artifact_dir(settings, "", unit.profile.name)?
      let arguments = collect {
        yield f"--edition={unit.target.edition}"
        for crate_type in unit.target.crate_types {
          yield @["--crate-type", crate_type]
        }
        yield @["--crate-name", crate_name(unit.target)]
        yield @["--test", source_argument(capture, package, unit), "--test-run-directory", package.root]
        if unit.platform != "" {
          yield @["--target", unit.platform]
        }
        if ! runner.is_empty() {
          yield @["--test-runtool", runner[0]]
          for word in runner[1..] {
            yield @["--test-runtool-arg", word]
          }
        }
        if linker != "" {
          yield @["-C", f"linker={linker}"]
        }
        yield @extern_words(capture, unit, names)?
        if "proc-macro" in unit.target.kind {
          yield @["--extern", "proc_macro"]
        }
        for dir in search_dirs(capture.units, index, names)? {
          yield @["-L", f"dependency={dir}"]
        }
        yield @lto_words(modes.get(f"{index}") ?? "")
        yield @feature_words(package, unit)
      }
      yield TestProgram(
        package: package.name,
        kind: "doc",
        target: unit.target.name,
        executable: f"{capture.toolchain}/bin/rustdoc",
        arguments:,
        runner: [],
        cwd: compile_cwd(capture, package, unit),
        env: {...base_env({...settings, config_env: {}}, package), ...script_output(capture.units, unit, names)?},
        defaults: settings.config_env,
        scripts: [
          result_file(names.get(f"{entry}")?) for entry in closures.get(f"{index}")?.to_link
          if capture.units[entry].package == unit.package
        ],
        searched: [result_file(name) for name in runs],
        root:,
        library_dirs: [root, @toolchain_dirs(capture, package, capture.host)?],
        scratch: "",
        own_main: false,
        needs: [
          @[names.get(f"{dependency.index}")?.task for dependency in unit.dependencies], @[name.task for name in runs],
        ],
        reach: reach.get(f"{index}")?,
      )
    }
  }
}

pure compile_task(
  capture: model.Capture, settings: Settings, index: Int, names: Map[Names], mode: Str, closure: Closure,
  primary: Set[Str], signals: Bool,
) -> Result[make.MakeTask, Error] {
  let units = capture.units
  let unit = units[index]
  let package = package_of(capture, unit)?
  let own = names.get(f"{index}")?
  let name = crate_name(unit.target)
  let suffix = file_suffix(unit, own.hash)
  let linker = linker_for(capture, unit)
  let out_dir = f"{own.dir}/out"
  let rustc = f"{capture.toolchain}/bin/rustc"

  let words = collect {
    if settings.wrapper != "" {
      yield settings.wrapper
    }
    yield @[rustc, "--crate-name", name]
    yield f"--edition={unit.target.edition}"
    yield source_argument(capture, package, unit)
    yield @["--error-format=json", "--json=diagnostic-rendered-ansi,artifacts,future-incompat,unused-externs-silent"]
    if ! is_test(unit) {
      for crate_type in unit.target.crate_types {
        yield @["--crate-type", crate_type]
      }
    }
    if has_metadata(unit) {
      yield @["--emit=dep-info,metadata,link", "-Z", "embed-metadata=no"]
    } else {
      yield "--emit=dep-info,link"
    }
    if "proc-macro" in unit.target.kind or ("dylib" in crate_types(unit) and unit.package not in primary) {
      yield @["-C", "prefer-dynamic"]
    }
    yield @profile_words(capture, unit, mode)
    yield @package.lints
    yield @check_words(unit.profile)
    if is_test(unit) {
      yield @if has_own_main(package, unit) { ["--cfg", "test"] } else { ["--test"] }
    }
    yield @feature_words(package, unit)
    yield @["-C", f"metadata={own.hash}"]
    if suffix != "" {
      yield @["-C", f"extra-filename={suffix}"]
    }
    if unit.profile.rpath {
      yield @["-C", "rpath"]
    }
    yield @["--out-dir", out_dir]
    if unit.platform != "" {
      yield @["--target", unit.platform]
    }
    if linker != "" {
      yield @["-C", f"linker={linker}"]
    }
    if unit.profile.strip != "none" {
      yield @["-C", f"strip={unit.profile.strip}"]
    }
    if package.standard {
      yield @["-Z", "force-unstable-if-unmarked"]
    }
    for dir in search_dirs(units, index, names)? {
      yield @["-L", f"dependency={dir}"]
    }
    if unit.platform != "" {
      yield @["-L", f"dependency={artifact_dir(settings, "", unit.profile.name)?}/build/{package.name}/{own.hash}/out"]
    }
    yield @extern_words(capture, unit, names)?
    if "proc-macro" in unit.target.kind {
      yield @["--extern", "proc_macro"]
    }
    if true in [dependency.private or dependency.noprelude or dependency.nounused for dependency in unit.dependencies] {
      yield @["-Z", "unstable-options"]
    }
    if ! package.local {
      yield @["--cap-lints", "allow"]
    }
    yield @root_flags(capture, index)
    yield @if unit.platform == "" { capture.host_rustflags } else { capture.target_rustflags }
    if is_test(unit) and is_library(unit) {
      yield "-Adead_code_pub_in_binary"
    }
    yield "--force-warn=unused_crate_dependencies"
  }

  var env = base_env(settings, package)
  env["CARGO_CRATE_NAME"] = name
  if package.standard {
    env["RUSTC_BOOTSTRAP"] = "1"
  }
  if is_executable(unit) {
    env["CARGO_BIN_NAME"] = unit.target.name
  }
  if "test" in unit.target.kind {
    env["CARGO_TARGET_TMPDIR"] = scratch_dir(settings, unit)
    for entry in program_paths(settings, package, unit)? {
      env[entry.key] = entry.value
    }
  }
  env = {...env, ...script_output(units, unit, names)?}

  let linked = link_outputs(capture, unit, own)?
  let dir = artifact_dir(settings, unit.platform, unit.profile.name)?
  let into = if "example" in unit.target.kind { f"{dir}/examples" } else { dir }
  let uplift = if is_test(unit) {
    []
  } else if is_executable(unit) {
    [launch.Uplift(from: linked[0], to: f"{into}/{unit.target.name}")]
  } else if index in capture.roots or "dylib" in unit.target.crate_types {
    [
      launch.Uplift(from: file, to: f"{into}/{Path(file).name().replace(suffix, with: "")}")
      for file in linked if ! file.ends_with(".rlib")
    ]
  } else {
    []
  }
  let link_for = collect {
    yield "all"
    if "bin" in unit.target.kind {
      yield @["bin", f"bin={unit.target.name}"]
    }
    if "test" in unit.target.kind {
      yield "test"
    }
    if "example" in unit.target.kind and is_executable(unit) {
      yield "example"
    }
    if "cdylib" in unit.target.kind and ! is_test(unit) {
      yield "cdylib"
    }
  }
  let depfile = f"{out_dir}/{name}{suffix}.d"
  let stamp = Path(f"{own.dir}/stamp")
  let spec = launch.CompileSpec(
    epoch: launch.LAUNCH_EPOCH,
    kind: .Compile,
    unit: own.dir,
    env_file: env_file(settings, own),
    target_dir: settings.target_dir,
    scripts: [
      launch.ScriptUse(result: result_file(names.get(f"{entry}")?), own: units[entry].package == unit.package)
      for entry in closure.to_link
    ],
    plugins: [result_file(names.get(f"{entry}")?) for entry in closure.plugins],
    link_for:,
    pass_libraries: (is_library(unit) or ! package.has_lib) and ! is_script(unit),
    depfile:,
    uplift:,
    early_signal: if signals { make.early_signal(stamp).display() } else { "" },
  )
  let produced = if has_metadata(unit) { linked.push(metadata_output(unit, own)) } else { linked }
  {
    name: own.task,
    outputs: [Path(file) for file in [f"{own.dir}/started", @produced, @[pair.to for pair in uplift]]],
    inputs: [],
    deps: [names.get(f"{dependency.index}")?.task for dependency in unit.dependencies],
    argv: [settings.xsh, settings.launcher, "--", json.encode(spec)?, @words],
    cwd: Path(compile_cwd(capture, package, unit)),
    env: json.decode(json.encode(env)?)?.require(Record)?,
    depfile: Path(f"{own.dir}/depfile"),
    stamp: stamp,
  }
}

pure cfg_env(capture: model.Capture, unit: model.BuildUnit) -> Map[Str] {
  let triple = if unit.platform == "" { capture.host } else { unit.platform }
  var values: Map[List[Str]] = {feature: unit.features}
  if unit.profile.debug_assertions {
    values["debug_assertions"] = []
  }
  let none: List[Str] = []
  for line in capture.cfgs.get(triple) ?? none {
    let cut = line.split("=")
    continue when cut[0] == "debug_assertions"

    let known = values.get(cut[0]) ?? none
    values[cut[0]] = if cut.len() == 1 { none } else { known.push(cut[1..].join("=").replace("\"", with: "")) }
  }
  var env: Map[Str] = {}
  for entry in values {
    env["CARGO_CFG_" + envify(entry.key)] = entry.value.join(",")
  }
  env
}

pure script_task(
  capture: model.Capture, settings: Settings, index: Int, names: Map[Names], closure: Closure,
) -> Result[make.MakeTask, Error] {
  let units = capture.units
  let unit = units[index]
  let package = package_of(capture, unit)?
  let own = names.get(f"{index}")?
  let programs = [
    names.get(f"{dependency.index}")?.dir for dependency in unit.dependencies
    if is_script(units[dependency.index]) and ! is_run(units[dependency.index])
  ]
  if programs.len() != 1 {
    return Err(GraphError.Unsupported(f"{package.name} runs {programs.len()} build scripts in one unit"))
  }
  let triple = if unit.platform == "" { capture.host } else { unit.platform }
  let linker = linker_for(capture, unit)

  var env = base_env(settings, package)
  for entry in cfg_env(capture, unit) {
    env[entry.key] = entry.value
  }
  for feature in unit.features {
    env["CARGO_FEATURE_" + envify(feature)] = "1"
  }
  env["OUT_DIR"] = f"{own.dir}/out"
  env["TARGET"] = triple
  env["HOST"] = capture.host
  env["DEBUG"] = if unit.profile.debuginfo == "none" { "false" } else { "true" }
  env["OPT_LEVEL"] = unit.profile.opt_level
  env["PROFILE"] = if capture.release { "release" } else { "debug" }
  env["RUSTC"] = f"{capture.toolchain}/bin/rustc"
  env["RUSTDOC"] = "rustdoc"
  env["RUSTC_WRAPPER"] = settings.wrapper
  env["CARGO_TRIM_PATHS_SCOPE"] = "none"
  env["CARGO_TRIM_PATHS_REMAP"] = ""
  let flags = if unit.platform == "" { capture.host_rustflags } else { capture.target_rustflags }
  env["CARGO_ENCODED_RUSTFLAGS"] = flags.join("\u{1f}")
  if linker != "" {
    env["RUSTC_LINKER"] = linker
  }
  if package.links != "" {
    env["CARGO_MANIFEST_LINKS"] = package.links
  }

  let metadata = collect {
    for dependency in unit.dependencies {
      let other = units[dependency.index]
      let links = package_of(capture, other)?.links
      if is_run(other) and links != "" {
        yield launch.ScriptMetadata(links: envify(links), result: result_file(names.get(f"{dependency.index}")?))
      }
    }
  }
  let spec = launch.ScriptSpec(
    epoch: launch.LAUNCH_EPOCH,
    kind: .Script,
    unit: own.dir,
    env_file: env_file(settings, own),
    out_dir: f"{own.dir}/out",
    target_dir: settings.target_dir,
    library_path: [artifact_dir(settings, "", unit.profile.name)?, @toolchain_dirs(capture, package, capture.host)?].join(":"),
    metadata:,
    plugins: [result_file(names.get(f"{entry}")?) for entry in closure.plugins],
    local: package.local,
    bins: package.bins,
    has_cdylib: true in [
      "cdylib" in other.target.crate_types for other in units if other.package == unit.package
    ],
  )
  {
    name: own.task,
    outputs: [Path(f"{own.dir}/started"), Path(result_file(own))],
    inputs: [],
    deps: [names.get(f"{dependency.index}")?.task for dependency in unit.dependencies],
    argv: [
      settings.xsh, settings.launcher, "--", json.encode(spec)?, f"{programs[0]}/out/{crate_name(unit.target)}",
    ],
    cwd: Path(package.root),
    env: json.decode(json.encode(env)?)?.require(Record)?,
    depfile: Path(f"{own.dir}/depfile"),
    stamp: Path(f"{own.dir}/stamp"),
  }
}

pure check_paths(capture: model.Capture, settings: Settings) -> Result[Unit, Error] {
  let roots = [package.value.root for package in capture.packages]
  for dir in [settings.target_dir, capture.workspace_root, @roots] {
    if rx"[\s:\\]".matches(dir) {
      return Err(GraphError.Unsupported(f"a space, colon or backslash in the path {dir}"))
    }
  }
}

## The Buildlib tasks that build `capture`, in unit order.
export pure build_plan(capture: model.Capture, settings: Settings) -> Result[Plan, Error] {
  if capture.version != model.CAPTURE_VERSION {
    return Err(GraphError.Unsupported(f"capture version {capture.version}"))
  }
  for unit in capture.units {
    if unit.profile.incremental {
      return Err(GraphError.Unsupported(f"incremental compilation, which {unit.package} asks for"))
    }
  }
  check_paths(capture, settings)?
  let order = build_order(capture.units)?
  let modes = lto_modes(capture.units, capture.roots)
  let names = unit_names(capture, settings, order, modes)?
  let closures = script_closures(capture, order)?
  let primary = set.from([capture.units[root].package for root in capture.roots])
  let early = early_dependencies(capture.units, names)?
  let signalling = set.from([name for entry in early for name in entry.value])
  let tasks: List[make.MakeTask] = collect {
    for index, unit in capture.units {
      continue when is_doctest(unit)

      let closure = closures.get(f"{index}")?
      yield if is_run(unit) {
        script_task(capture, settings, index, names, closure)?
      } else {
        let signals = names.get(f"{index}")?.task in signalling
        compile_task(capture, settings, index, names, modes.get(f"{index}") ?? "", closure, primary, signals)?
      }
    }
  }
  let asked: List[Str] = collect {
    for index, unit in capture.units {
      yield names.get(f"{index}")?.hash when unit.package in primary and ! is_run(unit) and ! is_doctest(unit)
    }
  }
  let reach = reaches(capture, order)?
  let binaries = [
    Binary(name: capture.units[index].target.name, reach: reach.get(f"{index}")?) for index in range(capture.units.len())
    if "bin" in capture.units[index].target.kind and ! is_test(capture.units[index])
  ]
  Plan(
    tasks:, early:, primary: asked, programs: test_programs(capture, settings, names, closures, reach)?,
    doctests: doctests(capture, settings, names, modes, closures, reach)?, binaries:,
  )
}
