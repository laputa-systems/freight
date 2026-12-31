##! Cargo.lock, version 4.
use crates
use git_checkout
use semver
use tables

## A locked package. A package without a `source` is a directory of the workspace, and only one from a registry has a `checksum`. `order` sorts as Cargo orders packages, and `dependencies` holds the keys of others.
export type Locked = {name: Str, version: Str, source: Str, checksum: Str, order: Str, dependencies: List[Str]}

type RawLocked = {name: Str, version: Str, source: Str?, checksum: Str?, dependencies: List[Str]?}

type RawLockfile = {version: Int, package: List[Any]}

## The key of a package among the locked ones.
export pure key(name: Str, version: Str, source: Str) -> Str {
  f"{name} {version} ({source})"
}

# Cargo leaves out the version and the source of a dependency when the name is enough.
pure chosen(keys: List[Str], wanted: Str) -> Result[Str, Error] {
  let found = [candidate for candidate in keys if candidate == wanted or candidate.starts_with(wanted + " ")]
  if found.len() != 1 {
    return Err(tables.PlanError.Malformed(f"Cargo.lock lists the dependency '{wanted}', which names {found.len()} packages"))
  }
  found[0]
}

## Read a lockfile as a map from keys to packages.
export proc read(file: Path) -> Result[Map[Locked], Error] {
  let document = toml.read(file)?
  tables.only(document.require(Map[Any])?, ["version", "package"], "Cargo.lock")?
  let raw = document.require(RawLockfile)?
  if raw.version != 4 {
    return Err(tables.unsupported(f"version {raw.version} of Cargo.lock"))
  }
  var listed: List[RawLocked] = []
  var by_name: Map[List[Str]] = {}
  for value in raw.package {
    tables.only(
      value.require(Map[Any])?, ["name", "version", "source", "checksum", "dependencies"], "a package of Cargo.lock",
    )?
    let package = value.require(RawLocked)?
    listed += [package]
    by_name = by_name.push(package.name, key(package.name, package.version, package.source ?? ""))
  }
  var packages: Map[Locked] = {}
  for package in listed {
    let source = package.source ?? ""
    packages[key(package.name, package.version, source)] = Locked(
      name: package.name, version: package.version, source:, checksum: package.checksum ?? "",
      order: f"{package.name}\t{semver.sort_key(package.version)?}\t{source}",
      dependencies: [chosen(by_name.get(wanted.split(" ")[0]) ?? [], wanted)? for wanted in package.dependencies ?? []],
    )
  }
  packages
}

## Whether a package with this source comes from a git repository.
export pure is_git(source: Str) -> Bool {
  source.starts_with("git+")
}

## What a manifest says about where a package comes from. A lockfile adds the commit of a git source.
export pure declared(source: Str) -> Str {
  if is_git(source) { source.split("#")[0] } else { source }
}

## The full id of a git source's commit.
export pure commit(source: Str) -> Str {
  source.split("#")[-1]
}

## The commits that the lockfile takes packages from.
export pure commits(locked: Map[Locked]) -> List[git_checkout.Commit] {
  let sources = set.from([item.source for item in locked.values() if is_git(item.source)])
  [
    git_checkout.Commit(url: declared(source).replace("git+", with: "").split("?")[0], id: commit(source))
    for source in sources
  ]
}

## The locked packages from registries.
export pure external(locked: Map[Locked]) -> List[crates.Crate] {
  [
    crates.Crate(name: item.name, version: item.version, source: item.source, sha256: item.checksum)
    for item in locked.values() if item.source != "" and ! is_git(item.source)
  ]
}
