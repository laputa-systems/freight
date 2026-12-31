##! The packages of the standard library, which `-Z build-std` builds from the toolchain's sources.
use capture_document
use capture_model as model
use features
use lockfile
use tables
use workspace

## What `-Z build-std` and `-Z build-std-features` ask for. No `crates` means what `std` needs.
export type Wanted = {crates: List[Str], features: List[Str]}

## The features without `-Z build-std-features`.
export const DEFAULT_FEATURES = ["panic-unwind", "backtrace", "default"]

## The packages of the library with what is turned on in them. Every unit for the target depends on `roots`, and in a build with a test harness also on `harness`, which is empty when the caller did not ask for `std`.
export type Library = {
  packages: Map[workspace.Package],
  details: List[capture_document.PackageDetails],
  activated: features.Activated,
  roots: List[Str],
  harness: Str,
}

# Cargo adds what each of these needs.
pure crates_of(wanted: List[Str]) -> List[Str] {
  let asked = if wanted.is_empty() { ["std"] } else { wanted }
  let needed = if "std" in asked {
    ["std", "core", "alloc", "proc_macro", "panic_unwind", "compiler_builtins"]
  } else if "core" in asked {
    ["compiler_builtins"]
  } else {
    []
  }
  set.from([@asked, @needed]).to_list()
}

# Cargo builds no dynamic standard library.
pure static_only(names: List[Str]) -> List[Str] {
  [name for name in names if name != "dylib"]
}

# The user's packages can be the same as those of the library, which get IDs of their own. None of the library's is a member of the user's workspace.
pure renamed(package: workspace.Package) -> workspace.Package {
  var names: Map[List[Str]] = {}
  for {key, value} in package.names {
    names[model.standard(key)] = value
  }
  let {details, targets, ..} = package.manifest
  {
    ...package,
    id: model.standard(package.id),
    local: false,
    member: false,
    edges: [{...edge, to: model.standard(edge.to)} for edge in package.edges],
    names: names,
    manifest: {
      ...package.manifest,
      details: {...details, id: model.standard(package.id)},
      targets: [
        {...item, target: {...item.target, kind: static_only(item.target.kind), crate_types: static_only(item.target.crate_types)}}
        for item in targets
      ],
    },
  }
}

## Read the library's workspace in the toolchain, whose `vendor` directory has the crates that it uses.
export proc read(toolchain: Path, wanted: Wanted, on: workspace.Platforms) -> Result[Library, Error] {
  let root = model.library(toolchain)
  let locked = lockfile.read(root / "Cargo.lock")?
  let vendored = {
    [crate.sha256]: root / f"vendor/{crate.name}-{crate.version}" for crate in lockfile.external(locked)
  }
  let read = workspace.read(root, locked, vendored, {}, {}, on, false, standard: true)?
  var packages: Map[workspace.Package] = {}
  var ids: Map[Str] = {}
  for package in read.packages.values() {
    let own = renamed(package)
    packages[own.id] = own
    ids[own.manifest.name] = own.id
  }
  let space = {...read, packages: packages}
  let activated = features.resolve(
    space, [ids.get("sysroot")?], features.Request(names: wanted.features, all: false, default: false),
  )?
  let crates = crates_of(wanted.crates)
  for name in crates {
    return Err(tables.PlanError.Malformed(f"-Z build-std={name}, which the standard library does not have")) when name not in ids
  }
  let roots = [ids.get(name)? for name in crates]
  var found = activated.features
  for id in roots {
    # Cargo builds a crate that it was asked for even if the library's features leave it out.
    let key = features.place(id, false)
    found[key] = [] when key not in found
  }
  Library(
    packages:, details: [package.manifest.details for package in packages.values()],
    activated: {...activated, features: found}, roots:, harness: if "std" in crates { ids.get("test")? } else { "" },
  )
}
