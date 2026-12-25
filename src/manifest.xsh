##! Cargo.toml as a build without Cargo needs it: inherited fields filled in, targets found and dependency tables put together.
use capture_document
use capture_model as model
use tables

## Which kind of table a dependency comes from.
export enum Kind { Normal, Build, Dev }

## A dependency as one table of a manifest declares it. `name` is its name in that table, and `path` is a directory or empty.
export type Requirement = {
  name: Str,
  package: Str,
  renamed: Bool,
  version: Str,
  path: Str,
  kind: Kind,
  platform: Str,
  optional: Bool,
  default_features: Bool,
  features: List[Str],
}

## A target and the features without which Cargo leaves it out.
export type CrateTarget = {target: model.Target, required_features: List[Str]}

## A package's manifest. `features` includes the features that optional dependencies imply.
export type Manifest = {
  root: Path,
  path: Path,
  name: Str,
  version: Str,
  rust_version: Str,
  links: Str,
  features: Map[List[Str]],
  requirements: List[Requirement],
  targets: List[CrateTarget],
  details: capture_document.PackageDetails,
}

## The root manifest's shared tables. `root` is its directory.
export type Shared = {root: Path, workspace: Map[Any]}

const MANIFEST_FIELDS = [
  "package", "lib", "bin", "example", "test", "bench", "features", "dependencies", "build-dependencies",
  "dev-dependencies", "target", "lints", "workspace", "profile", "badges",
]
const PACKAGE_FIELDS = [
  "name", "version", "edition", "rust-version", "authors", "description", "documentation", "readme", "homepage",
  "repository", "license", "license-file", "keywords", "categories", "build", "links", "exclude",
  "include", "publish", "metadata", "default-run", "autolib", "autobins", "autoexamples", "autotests", "autobenches",
  "resolver",
]
const TARGET_FIELDS = [
  "name", "path", "test", "doctest", "bench", "doc", "harness", "required-features", "crate-type", "proc-macro",
  "doc-scrape-examples",
]
const DEPENDENCY_FIELDS = [
  "version", "path", "features", "default-features", "optional", "package", "workspace",
]
const DEPENDENCY_TABLES = ["dependencies", "build-dependencies", "dev-dependencies"]
const EDITIONS = ["2015", "2018", "2021", "2024"]
const README_FILES = ["README.md", "README.txt", "README"]

## A binary that Cargo finds by its file name.
export type Found = {name: Str, path: Str}

## What a package's directory says about its targets. `readme` is empty without a readme file.
export type Layout = {library: Bool, main: Bool, script: Bool, readme: Str, programs: List[Found]}

## Look at the package in `root`. Nothing else about its files matters to a plan.
export proc layout(root: Path) -> Result[Layout, Error] {
  let dir = root / "src/bin"
  let programs: List[Found] = collect {
    if dir.exists()? {
      for entry in fs.children(dir, ordered: true)? {
        continue when entry.name.starts_with(".")

        if entry.kind == "dir" {
          yield Found(name: entry.name, path: f"src/bin/{entry.name}/main.rs") when (entry.path / "main.rs").exists()?
        } else if entry.name.ends_with(".rs") {
          yield Found(name: entry.name.byte_slice(0, entry.name.byte_len() - 3), path: f"src/bin/{entry.name}")
        }
      }
    }
  }
  let readmes = [name for name in README_FILES if (root / name).exists()?]
  Layout(
    library: (root / "src/lib.rs").exists()?, main: (root / "src/main.rs").exists()?,
    script: (root / "build.rs").exists()?, readme: if readmes.is_empty() { "" } else { readmes[0] }, programs:,
  )
}

pure is_inherited(value: Any) -> Bool {
  match value.require(Map[Any]) {
    Ok(fields) => (fields.get("workspace") ?? false) is true
    Err(_) => false
  }
}

pure inherited(package: Map[Any], shared: Shared, what: Str) -> Result[Map[Any], Error] {
  let from = tables.table(shared.workspace, "package")?
  var full: Map[Any] = {}
  for {key, value} in package {
    if ! is_inherited(value) {
      full[key] = value
      continue
    }
    if key in ["readme", "license-file"] {
      return Err(tables.unsupported(f"an inherited '{key}' in {what}"))
    }
    if key not in from {
      return Err(tables.PlanError.Malformed(f"{what} inherits '{key}', which the workspace does not set"))
    }
    full[key] = from.get(key)?
  }
  full
}

pure detailed(value: Any) -> Result[Map[Any], Error] {
  match value {
    version is Str => {
      let table: Map[Any] = {version: version}
      Ok(table)
    }
    else => value.require(Map[Any])
  }
}

pure requirement(
  name: Str, declared: Any, kind: Kind, platform: Str, root: Path, edition: Str, shared: Shared, what: Str,
) -> Result[Requirement, Error] {
  let own = detailed(declared)?
  tables.only(own, DEPENDENCY_FIELDS, f"the dependency {name} of {what}")?
  let inherits = tables.flag(own, "workspace", false)?
  var table = own
  var base = root
  if inherits {
    let offered = tables.table(shared.workspace, "dependencies")?
    if name not in offered {
      return Err(tables.PlanError.Malformed(f"{what} inherits the dependency {name}, which the workspace does not set"))
    }
    let common = detailed(offered.get(name)?)?
    tables.only(common, DEPENDENCY_FIELDS, f"the workspace dependency {name}")?
    base = shared.root
    table = common.set("features", tables.words(common, "features")?.extend(tables.words(own, "features")?))
    table["optional"] = own.get("optional") ?? false
    let asked = own.get("default-features")
    if asked is Ok(_) and (edition == "2024" or asked? is true) {
      table["default-features"] = asked?
    }
  }
  let path = tables.text(table, "path")?
  Requirement(
    name:,
    package: tables.text(table, "package", missing: name)?,
    renamed: "package" in table,
    version: tables.text(table, "version")?,
    path: if path == "" { "" } else { (base / path).normalize().display() },
    kind:,
    platform:,
    optional: tables.flag(table, "optional", false)?,
    default_features: tables.flag(table, "default-features", true)?,
    features: tables.words(table, "features")?,
  )
}

pure requirements(
  manifest: Map[Any], root: Path, edition: Str, shared: Shared, what: Str,
) -> Result[List[Requirement], Error] {
  var found: List[Requirement] = []
  var sections = [{platform: "", tables: manifest}]
  for {key: platform, value} in tables.table(manifest, "target")? {
    let section = value.require(Map[Any])?
    tables.only(section, DEPENDENCY_TABLES, f"target.'{platform}' of {what}")?
    sections += [{platform, tables: section}]
  }
  for section in sections {
    for field in DEPENDENCY_TABLES {
      let kind = match field {
        "build-dependencies" => Build
        "dev-dependencies" => Dev
        else => Normal
      }
      for {key: name, value: declared} in tables.table(section.tables, field)? {
        found += [requirement(name, declared, kind, section.platform, root, edition, shared, what)?]
      }
    }
  }
  found
}

# Cargo names a feature after every optional dependency that no feature lists as `dep:NAME`.
pure feature_table(manifest: Map[Any], wanted: List[Requirement]) -> Result[Map[List[Str]], Error] {
  var features: Map[List[Str]] = {}
  for {key, value} in tables.table(manifest, "features")? {
    features[key] = value.require(List[Str])?
  }
  let listed = set.from([word for words in features.values() for word in words if word.starts_with("dep:")])
  for item in wanted {
    if item.optional and item.name not in features and f"dep:{item.name}" not in listed {
      features[item.name] = [f"dep:{item.name}"]
    }
  }
  features
}

pure library(
  manifest: Map[Any], package: Map[Any], root: Path, files: Layout, edition: Str, what: Str,
) -> Result[List[CrateTarget], Error] {
  let declared = "lib" in manifest
  let inferred = files.library and tables.flag(package, "autolib", true)?
  if ! declared and ! inferred {
    return Ok([])
  }
  let table = tables.table(manifest, "lib")?
  tables.only(table, TARGET_FIELDS, f"the library of {what}")?
  let path = tables.text(table, "path", missing: "src/lib.rs")?
  if "path" not in table and ! files.library {
    return Err(tables.PlanError.Malformed(f"the library of {what} has no src/lib.rs"))
  }
  let crate_types = if tables.flag(table, "proc-macro", false)? {
    ["proc-macro"]
  } else if "crate-type" in table {
    tables.words(table, "crate-type")?
  } else {
    ["lib"]
  }
  let name = tables.text(table, "name", missing: tables.text(package, "name")?.replace("-", with: "_"))?
  [
    CrateTarget(
      target: model.Target(
        kind: crate_types, crate_types:, name:, src_path: (root / Path(path).normalize()).display(), edition:,
      ),
      required_features: [],
    ),
  ]
}

type Program = {name: Str, path: Str, required_features: List[Str]}

pure programs(
  manifest: Map[Any], package: Map[Any], root: Path, files: Layout, edition: Str, what: Str,
) -> Result[List[CrateTarget], Error] {
  let main = if files.main { [Found(name: tables.text(package, "name")?, path: "src/main.rs")] } else { [] }
  let found = [Program(name: item.name, path: item.path, required_features: []) for item in main.extend(files.programs)]
  var chosen: List[Program] = []
  for value in (manifest.get("bin") ?? []).require(List[Any])? {
    let table = value.require(Map[Any])?
    tables.only(table, TARGET_FIELDS, f"a binary of {what}")?
    let name = tables.text(table, "name")?
    var path = tables.text(table, "path")?
    if path == "" {
      let candidates = [item.path for item in found if item.name == name]
      if candidates.len() != 1 {
        return Err(tables.PlanError.Malformed(f"the binary {name} of {what} needs a path"))
      }
      path = candidates[0]
    }
    chosen += [Program(name:, path:, required_features: tables.words(table, "required-features")?)]
  }
  if tables.flag(package, "autobins", ! ("bin" in manifest) or edition != "2015")? {
    let names = [item.name for item in chosen]
    let paths = [item.path for item in chosen]
    chosen = chosen.extend([item for item in found if item.name not in names and item.path not in paths])
  }
  [
    CrateTarget(
      target: model.Target(
        kind: ["bin"], crate_types: ["bin"], name: item.name, src_path: (root / Path(item.path).normalize()).display(),
        edition:,
      ),
      required_features: item.required_features,
    )
    for item in chosen |> sort-by .name
  ]
}

pure build_script(package: Map[Any], root: Path, files: Layout, edition: Str) -> Result[List[CrateTarget], Error] {
  let path = match package.get("build") ?? files.script {
    name is Str => name
    present is Bool => if present { "build.rs" } else { "" }
    else => { return Err(tables.unsupported(f"several build scripts in {root.display()}")) }
  }
  if path == "" {
    return Ok([])
  }
  [
    CrateTarget(
      target: model.Target(
        kind: ["custom-build"], crate_types: ["bin"], name: "build-script-" + Path(path).with_ext("").name(),
        src_path: (root / Path(path).normalize()).display(), edition:,
      ),
      required_features: [],
    ),
  ]
}

pure readme(package: Map[Any], files: Layout) -> Result[Str?, Error] {
  match package.get("readme") ?? null {
    name is Str => name
    shown is Bool => if shown { "README.md" } else { null }
    else => if files.readme == "" { null } else { files.readme }
  }
}

pure optional(package: Map[Any], field: Str) -> Result[Str?, Error] {
  if field in package { package.get(field)?.require(Str)? } else { null }
}

## Read the manifest of the package in `root`, whose files are `files`. `source` is its source in the lockfile, empty for a path. The caller fills in the package ID.
export pure parse(document: Map[Any], root: Path, files: Layout, source: Str, shared: Shared) -> Result[Manifest, Error] {
  let path = root / "Cargo.toml"
  let what = path.display()
  tables.only(document, MANIFEST_FIELDS, what)?
  let package = inherited(tables.table(document, "package")?, shared, what)?
  tables.only(package, PACKAGE_FIELDS, f"the package table of {what}")?
  let name = tables.text(package, "name")?
  let version = tables.text(package, "version", missing: "0.0.0")?
  let edition = tables.text(package, "edition", missing: "2015")?
  if edition not in EDITIONS {
    return Err(tables.unsupported(f"edition {edition} of {what}"))
  }
  let wanted = requirements(document, root, edition, shared, what)?
  let features = feature_table(document, wanted)?
  let targets = [
    @library(document, package, root, files, edition, what)?, @programs(document, package, root, files, edition, what)?,
    @build_script(package, root, files, edition)?,
  ]
  if targets.is_empty() or targets[0].target.kind == ["custom-build"] {
    return Err(tables.PlanError.Malformed(f"{what} has no library and no binary"))
  }
  Manifest(
    root:,
    path:,
    name:,
    version:,
    rust_version: tables.text(package, "rust-version")?,
    links: tables.text(package, "links")?,
    features:,
    requirements: wanted,
    targets:,
    details: capture_document.PackageDetails(
      id: "",
      name:,
      version:,
      source: if source == "" { null } else { source },
      authors: tables.words(package, "authors")?,
      description: optional(package, "description")?,
      homepage: optional(package, "homepage")?,
      repository: optional(package, "repository")?,
      license: optional(package, "license")?,
      license_file: optional(package, "license-file")?,
      readme: readme(package, files)?,
      rust_version: optional(package, "rust-version")?,
      links: optional(package, "links")?,
      features:,
      manifest_path: what,
      targets: [
        capture_document.TargetDetails(name: item.target.name, kind: item.target.kind, crate_types: item.target.crate_types)
        for item in targets
      ],
    ),
  )
}
