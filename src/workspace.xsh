##! A workspace's packages and the edges between them, from its manifests, its lockfile and the unpacked sources of its dependencies.
use capture_document
use lockfile
use manifest
use platforms
use semver
use tables

## A dependency on the package `to`, with what one manifest table says about it and where it applies.
export type Edge = {to: Str, requirement: manifest.Requirement, on_host: Bool, on_target: Bool}

## A package of the build. `order` sorts as Cargo orders packages, and so do the edges. `names` holds the names that the manifest gives each dependency, empty for the crate's own, and `unlocked` the optional dependencies that the lockfile leaves out.
export type Package = {
  id: Str,
  order: Str,
  manifest: manifest.Manifest,
  local: Bool,
  member: Bool,
  edges: List[Edge],
  names: Map[List[Str]],
  unlocked: List[Str],
}

## A workspace. `members` and `defaults` are package IDs: all members, and those that Cargo builds without `--workspace`. `packages` has those that apply to the host or the target, and `details` also the other local ones.
export type Workspace = {
  root: Path,
  document: Map[Any],
  packages: Map[Package],
  members: List[Str],
  defaults: List[Str],
  details: List[capture_document.PackageDetails],
}

## The two platforms of a build.
export type Platforms = {host: Str, target: Str, cfgs: Map[List[Str]]}

type Local = {manifest: manifest.Manifest, member: Bool}

const WORKSPACE_FIELDS = [
  "members", "default-members", "exclude", "resolver", "package", "dependencies", "lints", "metadata",
]
const VIRTUAL_FIELDS = ["workspace", "profile"]

pure stale(what: Str) -> Error {
  tables.PlanError.Stale(f"Cargo.lock is out of date: {what}")
}

pure path_id(root: Path, name: Str, version: Str) -> Result[Str, Error] {
  let dir = root.display()
  if ! rx"^[A-Za-z0-9/._~+@-]+$".matches(dir) {
    return Err(tables.unsupported(f"the characters of the directory {dir}"))
  }
  if root.name() == name { f"path+file://{dir}#{version}" } else { f"path+file://{dir}#{name}@{version}" }
}

proc directories(root: Path, patterns: List[Str]) -> Result[List[Path], Error] {
  var found: List[Path] = []
  for pattern in patterns {
    if ! ("*" in pattern or "?" in pattern or "[" in pattern) {
      found += [(root / pattern).normalize()]
      continue
    }
    let base = Path(pattern).parent().display()
    if Path(pattern).name() != "*" or "*" in base or "?" in base or "[" in base {
      return Err(tables.unsupported(f"the workspace member pattern '{pattern}'"))
    }
    for entry in fs.children(root / base)? {
      found += [(root / base / entry.name).normalize()] when entry.path.is_dir()?
    }
  }
  found
}

# An exclusion covers what is below it, except below a member that is listed without a pattern.
pure is_excluded(root: Path, dir: Path, shared: manifest.Shared) -> Result[Bool, Error] {
  let excluded = [dir.starts_with(root / item) for item in tables.words(shared.workspace, "exclude")?]
  let listed = [dir.starts_with(root / item) for item in tables.words(shared.workspace, "members")?]
  true in excluded and true not in listed
}

proc check_resolver(document: Map[Any], shared: Map[Any]) -> Result[Unit, Error] {
  let package = tables.table(document, "package")?
  let edition = match package.get("edition") ?? "2015" {
    text is Str => text
    else => tables.text(tables.table(shared, "package")?, "edition", missing: "2015")?
  }
  let implied = if edition == "2024" { "3" } else if edition == "2021" { "2" } else { "1" }
  let version = tables.text(shared, "resolver", missing: tables.text(package, "resolver", missing: implied)?)?
  if version not in ["2", "3"] {
    return Err(tables.unsupported(f"feature resolver {version}"))
  }
}

# Packages with a directory by their keys in the lockfile: the members, and what they reach through path dependencies. A member's path dependency inside the workspace is a member too.
proc local_packages(
  root: Path, document: Map[Any], shared: manifest.Shared, locked: Map[lockfile.Locked],
) -> Result[Map[Local], Error] {
  let listed = directories(root, tables.words(shared.workspace, "members")?)?
  var members = [dir for dir in listed if ! is_excluded(root, dir, shared)?]
  members += [root] when "package" in document
  var others: List[Path] = []
  var found: Map[Local] = {}
  var seen = set.from([root / "no package"])
  while ! (members.is_empty() and others.is_empty()) {
    let member = ! members.is_empty()
    let dir = if member { members[0] } else { others[0] }
    if member {
      members = members[1..]
    } else {
      others = others[1..]
    }
    continue when dir in seen

    seen = seen.add(dir)
    let own = if dir == root { document } else { toml.read(dir / "Cargo.toml")?.require(Map[Any])? }
    if dir != root and "workspace" in own {
      return Err(tables.unsupported(f"the path dependency {dir.display()}, which has a workspace of its own"))
    }
    let known = if member { shared } else { manifest.Shared(root: dir, workspace: {}) }
    let package = manifest.parse(own, dir, "", known)?
    let key = lockfile.key(package.name, package.version, "")
    if key not in locked {
      return Err(stale(f"it does not list {package.name} {package.version}"))
    }
    let id = path_id(dir, package.name, package.version)?
    found[key] = Local(manifest: {...package, details: {...package.details, id: id}}, member:)
    for item in package.requirements {
      continue when item.path == ""

      let to = Path(item.path)
      if member and to.starts_with(root) and ! is_excluded(root, to, shared)? {
        members += [to]
      } else {
        others += [to]
      }
    }
  }
  found
}

pure fits(wanted: manifest.Requirement, key: Str, item: lockfile.Locked, locals: Map[Local]) -> Result[Bool, Error] {
  if item.name != wanted.package or ! semver.accepts(wanted.version, item.version)? {
    return Ok(false)
  }
  if wanted.path == "" { item.source != "" } else { key in locals and locals.get(key)?.manifest.root == Path(wanted.path) }
}

## Read the workspace in `root`. `crates` holds the unpacked crates.io packages as NAME-VERSION.
export proc read(root: Path, crates: Path, on: Platforms) -> Result[Workspace, Error] {
  let document = toml.read(root / "Cargo.toml")?.require(Map[Any])?
  let shared = manifest.Shared(root:, workspace: tables.table(document, "workspace")?)
  tables.only(shared.workspace, WORKSPACE_FIELDS, "the workspace table")?
  if "package" not in document {
    tables.only(document, VIRTUAL_FIELDS, "the workspace manifest")?
  }
  if "workspace" not in document {
    var dir = root.parent()
    while dir != dir.parent() {
      if (dir / "Cargo.toml").exists()? {
        return Err(tables.unsupported(f"a project below another manifest, {(dir / "Cargo.toml").display()}"))
      }
      dir = dir.parent()
    }
  }
  check_resolver(document, shared.workspace)?
  let locked = lockfile.read(root / "Cargo.lock")?
  let locals = local_packages(root, document, shared, locked)?

  var ids: Map[Str] = {}
  for {key, value: item} in locked {
    if item.source not in ["", lockfile.CRATES_IO] {
      return Err(tables.unsupported(f"the source {item.source} of {item.name}"))
    }
    if item.source == "" and key not in locals {
      return Err(stale(f"it lists {item.name} {item.version}, which the workspace does not have"))
    }
    ids[key] = if item.source == "" {
      locals.get(key)?.manifest.details.id
    } else {
      f"{item.source}#{item.name}@{item.version}"
    }
  }

  let first = [entry.key for entry in locals if entry.value.member]
  var pending = first
  var reached = set.from(pending)
  var next = 0
  while next < pending.len() {
    for to in locked.get(pending[next])?.dependencies {
      if to not in reached {
        reached = reached.add(to)
        pending += [to]
      }
    }
    next += 1
  }
  for {key, value: item} in locked {
    if key not in reached {
      return Err(stale(f"nothing needs {item.name} {item.version}"))
    }
  }

  var active: Map[Bool] = {}
  var packages: Map[Package] = {}
  pending = first
  next = 0
  while next < pending.len() {
    let key = pending[next]
    let item = locked.get(key)?
    let id = ids.get(key)?
    next += 1
    continue when id in packages

    let local = key in locals
    let member = local and locals.get(key)?.member
    let own = if local {
      locals.get(key)?.manifest
    } else {
      let dir = crates / f"{item.name}-{item.version}"
      if ! (dir / "Cargo.toml").exists()? {
        return Err(tables.PlanError.Malformed(f"{item.name} {item.version} is not unpacked in {crates.display()}"))
      }
      let unshared = manifest.Shared(root: dir, workspace: {})
      let read = manifest.parse(toml.read(dir / "Cargo.toml")?.require(Map[Any])?, dir, item.source, unshared)?
      {...read, details: {...read.details, id: id}}
    }
    if own.name != item.name or own.version != item.version {
      return Err(tables.PlanError.Malformed(f"{own.path.display()} is not {item.name} {item.version}"))
    }

    var edges: List[Edge] = []
    var names: Map[List[Str]] = {}
    var unlocked: List[Str] = []
    var claimed = set.from([key])
    for wanted in own.requirements {
      let candidates = [
        to for to in item.dependencies
        if fits(wanted, to, locked.get(to)?, locals)?
      ]
      if candidates.is_empty() {
        if member or (! wanted.optional and wanted.kind != manifest.Dev) {
          return Err(stale(f"{item.name} {item.version} needs {wanted.package} {wanted.version}"))
        }
        unlocked += [wanted.name]
        continue
      }
      if candidates.len() > 1 {
        return Err(tables.unsupported(f"the dependency {wanted.name} of {item.name}, which {candidates.len()} locked versions satisfy"))
      }
      let to = candidates[0]
      let name = if wanted.renamed { wanted.name.replace("-", with: "_") } else { "" }
      claimed = claimed.add(to)
      names = names.push(ids.get(to)?, name)
      continue when wanted.kind == manifest.Dev

      for triple in [on.host, on.target] {
        let condition = f"{triple} {wanted.platform}"
        if condition not in active {
          active[condition] = platforms.applies(wanted.platform, triple, on.cfgs.get(triple)?)?
        }
      }
      let on_host = active.get(f"{on.host} {wanted.platform}")?
      let on_target = active.get(f"{on.target} {wanted.platform}")?
      if on_host or on_target {
        edges += [Edge(to: ids.get(to)?, requirement: wanted, on_host:, on_target:)]
        pending += [to]
      }
    }
    for to in item.dependencies {
      if to not in claimed {
        return Err(stale(f"{item.name} {item.version} does not need {to}"))
      }
    }
    packages[id] = Package(id:, order: item.order, manifest: own, local:, member:, edges:, names:, unlocked:)
  }

  let members = [ids.get(key)? for key in first]
  let chosen = directories(root, tables.words(shared.workspace, "default-members")?)?
  let defaults = if ! chosen.is_empty() {
    [local.manifest.details.id for local in locals.values() if local.manifest.root in chosen]
  } else if "package" in document {
    [local.manifest.details.id for local in locals.values() if local.manifest.root == root]
  } else {
    members
  }
  let used = [package.manifest.details for package in packages.values()]
  let unused = [local.manifest.details for local in locals.values() if local.manifest.details.id not in packages]
  Workspace(root:, document:, packages:, members:, defaults:, details: used.extend(unused))
}
