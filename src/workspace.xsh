##! A workspace's packages and the edges between them, from its manifests, its lockfile and the unpacked sources of its dependencies.
use capture_document
use checkouts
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

## A workspace. `members` and `defaults` are package IDs: all members, and those that Cargo builds without `--workspace`. `packages` has those that apply to the host or the target, and `details` also the other local ones. The rest is what the plan depends on besides manifests: `layouts` has every local package's by its directory, `folders` the directories in each one that a member pattern names, and `above` the manifests that would make this project part of another workspace. With `one_answer`, a package has the same features for the host and the target, and the dependencies of all platforms count: that is Cargo's resolver 1.
export type Workspace = {
  root: Path,
  document: Map[Any],
  packages: Map[Package],
  members: List[Str],
  defaults: List[Str],
  details: List[capture_document.PackageDetails],
  layouts: Map[manifest.Layout],
  folders: Map[List[Str]],
  above: List[Path],
  one_answer: Bool,
}

## The two platforms of a build.
export type Platforms = {host: Str, requested: Str, cfgs: Map[List[Str]]}

type Local = {manifest: manifest.Manifest, layout: manifest.Layout, member: Bool}

const WORKSPACE_FIELDS = [
  "members", "default-members", "exclude", "resolver", "package", "dependencies", "lints", "metadata",
]
const VIRTUAL_FIELDS = ["workspace", "profile", "patch"]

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

# A git repository's name stands for a package of the same name.
pure package_id(item: lockfile.Locked) -> Str {
  let source = lockfile.declared(item.source)
  if lockfile.is_git(source) and source.split("?")[0].split("/")[-1] == item.name {
    f"{source}#{item.version}"
  } else {
    f"{source}#{item.name}@{item.version}"
  }
}

pure is_pattern(name: Str) -> Bool {
  "*" in name or "?" in name or "[" in name
}

## The names of the directories in `dir`.
export proc folder(dir: Path) -> Result[List[Str], Error] {
  [entry.name for entry in fs.children(dir, ordered: true)? if entry.path.is_dir()?]
}

proc folders(root: Path, patterns: List[Str]) -> Result[Map[List[Str]], Error] {
  var found: Map[List[Str]] = {}
  for pattern in patterns {
    continue when ! is_pattern(pattern)

    let base = Path(pattern).parent().display()
    if Path(pattern).name() != "*" or is_pattern(base) {
      return Err(tables.unsupported(f"the workspace member pattern '{pattern}'"))
    }
    let dir = (root / base).normalize()
    found[dir.display()] = folder(dir)?
  }
  found
}

pure directories(root: Path, patterns: List[Str], known: Map[List[Str]]) -> Result[List[Path], Error] {
  collect {
    for pattern in patterns {
      if is_pattern(pattern) {
        let dir = (root / Path(pattern).parent()).normalize()
        for name in known.get(dir.display())? {
          yield dir / name
        }
      } else {
        yield (root / pattern).normalize()
      }
    }
  }
}

proc resolver(document: Map[Any], shared: Map[Any]) -> Result[Str, Error] {
  let package = tables.table(document, "package")?
  let edition = match package.get("edition") ?? "2015" {
    text is Str => text
    else => tables.text(tables.table(shared, "package")?, "edition", missing: "2015")?
  }
  let implied = if edition == "2024" { "3" } else if edition == "2021" { "2" } else { "1" }
  tables.text(shared, "resolver", missing: tables.text(package, "resolver", missing: implied)?)
}

# Packages with a directory by their keys in the lockfile: the members, what they reach through path dependencies, and `patched`. A member's path dependency inside the workspace is a member too.
proc local_packages(
  root: Path, document: Map[Any], shared: manifest.Shared, locked: Map[lockfile.Locked], known_folders: Map[List[Str]],
  patched: List[Path], standard: Bool,
) -> Result[Map[Local], Error] {
  let listed = directories(root, tables.words(shared.workspace, "members")?, known_folders)?
  var members = [dir for dir in listed if ! checkouts.is_excluded(root, dir, shared.workspace)?]
  members += [root] when "package" in document
  var others = patched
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
    if member and dir != root and "workspace" in own {
      return Err(tables.PlanError.Malformed(f"the member {dir.display()} has a workspace of its own"))
    }
    let known = if member { shared } else { {...shared, root: dir, workspace: tables.table(own, "workspace")?} }
    tables.only(known.workspace, WORKSPACE_FIELDS, f"the workspace table in {dir.display()}")?
    let layout = manifest.layout(dir, untested: standard)?
    let package = manifest.parse(own, dir, layout, "", known, untested: standard)?
    let key = lockfile.key(package.name, package.version, "")
    if key not in locked {
      return Err(stale(f"it does not list {package.name} {package.version}"))
    }
    let id = path_id(dir, package.name, package.version)?
    found[key] = Local(manifest: {...package, details: {...package.details, id: id}}, layout:, member:)
    for item in package.requirements {
      continue when item.path == ""

      let to = Path(item.path)
      if member and to.starts_with(root) and ! checkouts.is_excluded(root, to, shared.workspace)? {
        members += [to]
      } else {
        others += [to]
      }
    }
  }
  found
}

# Whether a locked package is what a manifest asks for, before anything is patched.
pure fits(wanted: manifest.Requirement, key: Str, item: lockfile.Locked, locals: Map[Local]) -> Result[Bool, Error] {
  if item.name != wanted.package or ! semver.accepts(wanted.version, item.version)? {
    return Ok(false)
  }
  if wanted.path == "" { lockfile.declared(item.source) == wanted.source } else { key in locals and locals.get(key)?.manifest.root == Path(wanted.path) }
}

proc active_patches(patches: List[manifest.Requirement], unused: List[lockfile.UnusedPatch], locked: Map[lockfile.Locked]) -> Result[List[manifest.Requirement], Error] {
  var active: List[manifest.Requirement] = []
  var matched: List[lockfile.UnusedPatch] = []
  for patch in patches {
    var candidates: List[lockfile.UnusedPatch] = []
    for item in unused {
      continue when item.name != patch.package or ! semver.accepts(patch.version, item.version)?
      if patch.path != "" and item.source == null {
        let local = toml.read(Path(patch.path) / "Cargo.toml")?.require(Map[Any])?
        let package = tables.table(local, "package")?
        if tables.text(package, "name")? == item.name and tables.text(package, "version")? == item.version { candidates += [item] }
      } else if patch.path == "" and item.source != null and lockfile.declared(item.source) == patch.source {
        candidates += [item]
      }
    }
    if candidates.len() > 1 { return Err(tables.unsupported(f"ambiguous unused patch {patch.name}")) }
    if candidates.is_empty() {
      active += [patch]
    } else {
      let item = candidates[0]
      if item in matched or true in [entry.name == item.name for entry in locked.values()] {
        return Err(stale(f"unused patch {item.name} may affect the package graph"))
      }
      matched += [item]
    }
  }
  if matched.len() != unused.len() { return Err(stale("an unused patch is not declared")) }
  active
}

# The locked packages that take the place of those from crates.io, by name and version.
pure replacements(
  patches: List[manifest.Requirement], locked: Map[lockfile.Locked], locals: Map[Local],
) -> Result[Map[Str], Error] {
  var found: Map[Str] = {}
  for patch in patches {
    let keys = [key for {key, value} in locked if fits(patch, key, value, locals)?]
    if keys.is_empty() {
      return Err(stale(f"it does not list the patch {patch.name}"))
    }
    if keys.len() > 1 {
      return Err(tables.unsupported(f"the patch {patch.name}, which {keys.len()} locked versions satisfy"))
    }
    let item = locked.get(keys[0])?
    let release = f"{item.name} {item.version}"
    if release in found {
      return Err(tables.PlanError.Malformed(f"two patches are {release}"))
    }
    found[release] = keys[0]
  }
  found
}

pure candidates(
  wanted: manifest.Requirement, among: List[Str], locked: Map[lockfile.Locked], locals: Map[Local], replaced: Map[Str],
) -> Result[List[Str], Error] {
  collect {
    for key in among {
      let item = locked.get(key)?
      let patch = replaced.get(f"{item.name} {item.version}") ?? ""
      if wanted.source != manifest.CRATES_IO or patch == "" {
        yield key when fits(wanted, key, item, locals)?
      } else if key == patch {
        yield key when item.name == wanted.package and semver.accepts(wanted.version, item.version)?
      }
    }
  }
}

## Read the workspace in `root`. `locked` is its lockfile, `unpacked` the directory of each package that has a checksum, by that checksum, `commits` the files of each commit, by its id, and `registries` the index of each registry that the configuration names. With `testing`, the members have their dev-dependencies. `standard` is for the workspace of the standard library.
export proc read(
  root: Path, locked: Map[lockfile.Locked], unpacked: Map[Path], commits: Map[checkouts.Checkout],
  registries: Map[Str], on: Platforms, testing: Bool, standard: Bool = false,
) -> Result[Workspace, Error] {
  let document = toml.read(root / "Cargo.toml")?.require(Map[Any])?
  let shared = manifest.Shared(root:, workspace: tables.table(document, "workspace")?, registries:)
  tables.only(shared.workspace, WORKSPACE_FIELDS, "the workspace table")?
  if "package" not in document {
    tables.only(document, if standard { VIRTUAL_FIELDS.push("cargo-features") } else { VIRTUAL_FIELDS }, "the workspace manifest")?
  }
  var above: List[Path] = []
  if "workspace" not in document {
    var dir = root.parent()
    while dir != dir.parent() {
      above += [dir / "Cargo.toml"]
      dir = dir.parent()
    }
  }
  for file in above {
    if file.exists()? {
      return Err(tables.unsupported(f"a project below another manifest, {file.display()}"))
    }
  }
  let version = resolver(document, shared.workspace)?
  if version not in (if standard { ["1"] } else { ["2", "3"] }) {
    return Err(tables.unsupported(f"feature resolver {version}"))
  }
  let patterns = tables.words(shared.workspace, "members")?.extend(tables.words(shared.workspace, "default-members")?)
  let known_folders = folders(root, patterns)?
  let patch_tables = tables.table(document, "patch")?
  for source in patch_tables.keys() {
    if source != "crates-io" {
      return Err(tables.unsupported(f"[patch.'{source}'], which replaces packages of something else than crates-io"))
    }
  }
  let patches = [
    manifest.replacement(name, value, shared)?
    for {key: name, value} in tables.table(patch_tables, "crates-io")?
  ]
  let unused_patches = lockfile.unused(root / "Cargo.lock")?
  let selected_patches = active_patches(patches, unused_patches, locked)?
  let patched = [Path(patch.path) for patch in selected_patches if patch.path != ""]
  let locals = local_packages(root, document, shared, locked, known_folders, patched, standard)?
  let replaced = replacements(selected_patches, locked, locals)?

  var ids: Map[Str] = {}
  for {key, value: item} in locked {
    if item.source == "" and key not in locals {
      return Err(stale(f"it lists {item.name} {item.version}, which the workspace does not have"))
    }
    ids[key] = if item.source == "" {
      locals.get(key)?.manifest.details.id
    } else {
      package_id(item)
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
      let checkout = if lockfile.is_git(item.source) { commits.get(lockfile.commit(item.source))? } else { null }
      let dir = if let commit = checkout { checkouts.directory(commit, item.name, item.source)? } else { unpacked.get(item.checksum)? }
      let document = toml.read(dir / "Cargo.toml")?.require(Map[Any])?
      let around = if let commit = checkout {
        checkouts.shared(commit, dir, document, registries)?
      } else {
        manifest.Shared(root: dir, workspace: {}, registries: {})
      }
      let read = manifest.parse(document, dir, manifest.layout(dir, untested: true)?, item.source, around, untested: true)?
      # What a package of a repository finds by a path is of the same commit.
      let requirements = [
        if wanted.path == "" { wanted } else { {...wanted, path: "", source: lockfile.declared(item.source)} }
        for wanted in read.requirements
      ]
      {...read, requirements: requirements, details: {...read.details, id: id}}
    }
    if own.name != item.name or own.version != item.version {
      return Err(tables.PlanError.Malformed(f"{own.path.display()} is not {item.name} {item.version}"))
    }

    var edges: List[Edge] = []
    var names: Map[List[Str]] = {}
    var unlocked: List[Str] = []
    var claimed = set.from([key])
    for wanted in own.requirements {
      if wanted.source == manifest.CRATES_IO and true in [patch.name == wanted.package for patch in unused_patches] {
        return Err(stale(f"unused patch {wanted.package} may affect a dependency"))
      }
      let found = candidates(wanted, item.dependencies, locked, locals, replaced)?
      if found.is_empty() {
        if member or (! wanted.optional and wanted.kind != manifest.Dev) {
          return Err(stale(f"{item.name} {item.version} needs {wanted.package} {wanted.version}"))
        }
        unlocked += [wanted.name]
        continue
      }
      if found.len() > 1 {
        return Err(tables.unsupported(f"the dependency {wanted.name} of {item.name}, which {found.len()} locked versions satisfy"))
      }
      let to = found[0]
      let name = if wanted.renamed { wanted.name.replace("-", with: "_") } else { "" }
      claimed = claimed.add(to)
      names = names.push(ids.get(to)?, name)
      continue when wanted.kind == manifest.Dev and ! (testing and member)

      for platform in ["", on.requested] {
        let condition = f"{platform} {wanted.platform}"
        if condition not in active {
          active[condition] = platforms.applies(wanted.platform, if platform == "" { on.host } else { platform }, on.cfgs.get(platform)?)?
        }
      }
      let on_host = active.get(f" {wanted.platform}")?
      let on_target = active.get(f"{on.requested} {wanted.platform}")?
      if on_host or on_target or standard {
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
  let chosen = directories(root, tables.words(shared.workspace, "default-members")?, known_folders)?
  let defaults = if ! chosen.is_empty() {
    [local.manifest.details.id for local in locals.values() if local.manifest.root in chosen]
  } else if "package" in document {
    [local.manifest.details.id for local in locals.values() if local.manifest.root == root]
  } else {
    members
  }
  let used = [package.manifest.details for package in packages.values()]
  let unused = [local.manifest.details for local in locals.values() if local.manifest.details.id not in packages]
  var layouts: Map[manifest.Layout] = {}
  for local in locals.values() {
    layouts[local.manifest.root.display()] = local.layout
  }
  Workspace(
    root:, document:, packages:, members:, defaults:, details: used.extend(unused), layouts:, folders: known_folders, above:,
    one_answer: standard,
  )
}
