##! Cargo.toml as a build without Cargo needs it: inherited fields filled in, targets found and dependency tables put together.
use capture_document
use capture_model as model
use tables

## Which kind of table a dependency comes from.
export enum Kind { Normal, Build, Dev }

## A dependency as one table of a manifest declares it. `name` is its name in that table. `public` says that the package's API shows it. `path` is a directory, or empty for a package that comes from `source`, written as a lockfile writes it but without the commit of a git source.
export type Requirement = {
  name: Str,
  package: Str,
  renamed: Bool,
  version: Str,
  path: Str,
  source: Str,
  kind: Kind,
  platform: Str,
  optional: Bool,
  default_features: Bool,
  features: List[Str],
  public: Bool,
}

## A target and the features without which Cargo leaves it out. `test` and `doctest` say whether `cargo test` tests it, and `harness` whether rustc gives its tests a `main`.
export type CrateTarget = {
  target: model.Target,
  required_features: List[Str],
  harness: Bool,
  test: Bool,
  doctest: Bool,
}

## A package's manifest. `features` includes the features that optional dependencies imply. With `tells_public`, the package says which of its dependencies are public, and the others are private.
export type Manifest = {
  root: Path,
  path: Path,
  name: Str,
  version: Str,
  rust_version: Str,
  links: Str,
  features: Map[List[Str]],
  requirements: List[Requirement],
  tells_public: Bool,
  targets: List[CrateTarget],
  details: capture_document.PackageDetails,
}

## What a manifest refers to outside itself: the workspace table in `root`, and the index of each registry that Cargo's configuration names.
export type Shared = {root: Path, workspace: Map[Any], registries: Map[Str]}

## The source of a package from crates.io, as a lockfile writes it.
export const CRATES_IO = "registry+https://github.com/rust-lang/crates.io-index"

const MANIFEST_FIELDS = [
  "cargo-features", "package", "lib", "bin", "example", "test", "bench", "features", "dependencies", "build-dependencies",
  "dev-dependencies", "target", "lints", "workspace", "profile", "badges",
  "hints", "patch",
]
const PACKAGE_FIELDS = [
  "name", "version", "edition", "rust-version", "authors", "description", "documentation", "readme", "homepage",
  "repository", "license", "license-file", "keywords", "categories", "build", "links", "exclude",
  "include", "publish", "metadata", "default-run", "autolib", "autobins", "autoexamples", "autotests", "autobenches",
  "resolver", "workspace",
]
## The crate types whose documentation rustdoc can test.
export const DOCTESTABLE = ["lib", "rlib", "proc-macro"]
const TARGET_FIELDS = [
  "name", "path", "test", "doctest", "bench", "doc", "harness", "required-features", "crate-type", "proc-macro",
  "doc-scrape-examples",
]
const DEPENDENCY_FIELDS = [
  "version", "path", "features", "default-features", "default_features", "optional", "package", "workspace", "registry",
  "registry-index", "git", "rev", "tag", "branch", "public",
]
const PATCH_FIELDS = ["version", "path", "package", "registry", "registry-index", "git", "rev", "tag", "branch"]
const GIT_REFERENCES = ["rev", "tag", "branch"]

# Cargo ignores both without an unstable option that the planner refuses.
const HINT_FIELDS = ["min-opt-level", "mostly-unused"]
const DEPENDENCY_TABLES = ["dependencies", "build-dependencies", "dev-dependencies"]
const EDITIONS = ["2015", "2018", "2021", "2024"]
const README_FILES = ["README.md", "README.txt", "README"]

## A target that Cargo finds by its file name.
export type Found = {name: Str, path: Str}

## What a package's directory says about its targets. `readme` is empty without a readme file.
export type Layout = {
  library: Bool,
  main: Bool,
  script: Bool,
  readme: Str,
  programs: List[Found],
  examples: List[Found],
  tests: List[Found],
  benches: List[Found],
}

proc found_in(root: Path, dir: Str) -> Result[List[Found], Error] {
  collect {
    if (root / dir).exists()? {
      for entry in fs.children(root / dir, ordered: true)? {
        continue when entry.name.starts_with(".")

        if entry.kind == "dir" {
          yield Found(name: entry.name, path: f"{dir}/{entry.name}/main.rs") when (entry.path / "main.rs").exists()?
        } else if entry.name.ends_with(".rs") {
          yield Found(name: entry.name.byte_slice(0, entry.name.byte_len() - 3), path: f"{dir}/{entry.name}")
        }
      }
    }
  }
}

## Look at the package in `root`. Nothing else about its files matters to a plan. With `untested`, its tests and examples are left out: nobody tests a package from a registry or one of the standard library.
export proc layout(root: Path, untested: Bool = false) -> Result[Layout, Error] {
  let readmes = [name for name in README_FILES if (root / name).exists()?]
  Layout(
    library: (root / "src/lib.rs").exists()?, main: (root / "src/main.rs").exists()?,
    script: (root / "build.rs").exists()?, readme: if readmes.is_empty() { "" } else { readmes[0] },
    programs: found_in(root, "src/bin")?, examples: if untested { [] } else { found_in(root, "examples")? },
    tests: if untested { [] } else { found_in(root, "tests")? }, benches: found_in(root, "benches")?,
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

# `default_features` is what `default-features` was called before the 2024 edition.
pure respelled(table: Map[Any], refused: Bool, what: Str) -> Result[Map[Any], Error] {
  if "default_features" not in table {
    return Ok(table)
  }
  if refused {
    return Err(tables.PlanError.Malformed(f"{what} has 'default_features', which the 2024 edition spells 'default-features'"))
  }
  if "default-features" in table { table } else { table.set("default-features", table.get("default_features")?) }
}

pure index_source(index: Str) -> Result[Str, Error] {
  if f"registry+{index}" == CRATES_IO {
    return Ok(CRATES_IO)
  }
  if ! index.starts_with("sparse+") {
    return Err(tables.unsupported(f"the registry {index}, which has no sparse index"))
  }
  if ! index.ends_with("/") {
    return Err(tables.PlanError.Malformed(f"the registry {index} does not end with a slash"))
  }
  index
}

# A lockfile escapes other characters.
const REFERENCE = rx"^[A-Za-z0-9._-]+$"

pure git_source(table: Map[Any], what: Str) -> Result[Str, Error] {
  let given = [field for field in GIT_REFERENCES if field in table]
  if given.len() > 1 or "path" in table or "registry" in table or "registry-index" in table {
    return Err(tables.PlanError.Malformed(f"{what} has more than one source"))
  }
  let repository = f"git+{tables.text(table, "git")?}"
  return Ok(repository) when given.is_empty()

  let reference = tables.text(table, given[0])?
  if ! REFERENCE.matches(reference) {
    return Err(tables.unsupported(f"the {given[0]} '{reference}' of {what}"))
  }
  f"{repository}?{given[0]}={reference}"
}

# Where Cargo looks for a dependency without a path.
pure source_of(table: Map[Any], shared: Shared, what: Str) -> Result[Str, Error] {
  return git_source(table, what) when "git" in table
  for field in GIT_REFERENCES {
    return Err(tables.PlanError.Malformed(f"{what} has '{field}' and no 'git'")) when field in table
  }
  let name = tables.text(table, "registry")?
  let index = tables.text(table, "registry-index")?
  if name != "" and index != "" {
    return Err(tables.PlanError.Malformed(f"{what} has both 'registry' and 'registry-index'"))
  }
  if index != "" {
    return index_source(index)
  }
  if name in ["", "crates-io"] {
    return Ok(CRATES_IO)
  }
  if name not in shared.registries {
    return Err(tables.PlanError.Malformed(f"{what} names the registry {name}, which Cargo's configuration does not have"))
  }
  index_source(shared.registries.get(name)?)
}

pure requirement(
  name: Str, declared: Any, kind: Kind, platform: Str, root: Path, edition: Str, shared: Shared, what: Str,
) -> Result[Requirement, Error] {
  let label = f"the dependency {name} of {what}"
  let written = detailed(declared)?
  tables.only(written, DEPENDENCY_FIELDS, label)?
  let inherits = tables.flag(written, "workspace", false)?
  let own = respelled(written, edition == "2024" and ! inherits, label)?
  var table = own
  var base = root
  if inherits {
    let offered = tables.table(shared.workspace, "dependencies")?
    if name not in offered {
      return Err(tables.PlanError.Malformed(f"{what} inherits the dependency {name}, which the workspace does not set"))
    }
    let given = detailed(offered.get(name)?)?
    tables.only(given, DEPENDENCY_FIELDS, f"the workspace dependency {name}")?
    let common = respelled(given, edition == "2024", f"the workspace dependency {name}")?
    base = shared.root
    table = common.set("features", tables.words(common, "features")?.extend(tables.words(own, "features")?))
    table["optional"] = own.get("optional") ?? false
    let asked = own.get("default-features")
    if asked is Ok(_) and (edition == "2024" or asked? is true) {
      table["default-features"] = asked?
    }
  }
  let path = tables.text(table, "path")?
  if path == "" and "version" not in table and "git" not in table {
    return Err(tables.PlanError.Malformed(f"{label} has no version and no path"))
  }
  let source = source_of(table, shared, label)?
  Requirement(
    name:,
    package: tables.text(table, "package", missing: name)?,
    renamed: "package" in table,
    version: tables.text(table, "version")?,
    path: if path == "" { "" } else { (base / path).normalize().display() },
    source: if path == "" { source } else { "" },
    kind:,
    platform:,
    optional: tables.flag(table, "optional", false)?,
    default_features: tables.flag(table, "default-features", true)?,
    features: tables.words(table, "features")?,
    public: tables.flag(table, "public", false)?,
  )
}

## Read an entry of the root manifest's `[patch.crates-io]`.
export pure replacement(name: Str, declared: Any, shared: Shared) -> Result[Requirement, Error] {
  tables.only(detailed(declared)?, PATCH_FIELDS, f"the patch {name}")?
  let found = requirement(name, declared, Normal, "", shared.root, "2024", shared, "[patch.crates-io]")?
  if found.source == CRATES_IO {
    return Err(tables.PlanError.Malformed(f"the patch {name} points to crates.io, which it replaces"))
  }
  found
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
      harness: tables.flag(table, "harness", true)?,
      test: tables.flag(table, "test", true)?,
      doctest: tables.flag(table, "doctest", true)? and true in [name in DOCTESTABLE for name in crate_types],
    ),
  ]
}

type Program = {
  name: Str,
  path: Str,
  crate_types: List[Str],
  required_features: List[Str],
  harness: Bool,
  test: Bool,
}

# The targets of the kind `kind`, which is also the name of their tables: those that the manifest lists and those among `found` that it leaves to Cargo.
pure programs(
  manifest: Map[Any], package: Map[Any], root: Path, kind: Str, found: List[Found], edition: Str, what: Str,
) -> Result[List[CrateTarget], Error] {
  let auto = if kind == "bench" { "autobenches" } else { f"auto{kind}s" }
  let tested = kind != "example"
  var chosen: List[Program] = []
  var complete = ! tables.flag(package, auto, true)?
  for value in (manifest.get(kind) ?? []).require(List[Any])? {
    let table = value.require(Map[Any])?
    tables.only(table, TARGET_FIELDS, f"a target in {kind} of {what}")?
    let name = tables.text(table, "name")?
    if kind == "test" and "crate-type" in table {
      return Err(tables.PlanError.Malformed(f"the test {name} of {what} has a crate type"))
    }
    var path = tables.text(table, "path")?
    if path == "" {
      let candidates = [item.path for item in found if item.name == name]
      if candidates.len() != 1 {
        return Err(tables.PlanError.Malformed(f"the {kind} {name} of {what} needs a path"))
      }
      path = candidates[0]
      complete = false
    }
    chosen += [
      Program(
        name:, path:,
        crate_types: if kind == "example" and "crate-type" in table { tables.words(table, "crate-type")? } else { ["bin"] },
        required_features: tables.words(table, "required-features")?,
        harness: tables.flag(table, "harness", true)?,
        test: tables.flag(table, "test", tested)?,
      ),
    ]
  }
  if tables.flag(package, auto, ! (kind in manifest) or edition != "2015")? {
    let names = [item.name for item in chosen]
    let paths = [item.path for item in chosen]
    chosen += [
      Program(name: item.name, path: item.path, crate_types: ["bin"], required_features: [], harness: true, test: tested)
      for item in found
      if item.name not in names and item.path not in paths
    ]
  }
  # Cargo sorts them by name unless the manifest says everything about them.
  let ordered = if complete { chosen } else { chosen |> sort-by .name }
  [
    CrateTarget(
      target: model.Target(
        kind: [kind], crate_types: item.crate_types, name: item.name,
        src_path: (root / Path(item.path).normalize()).display(), edition:,
      ),
      required_features: item.required_features,
      harness: item.harness,
      test: item.test,
      doctest: false,
    )
    for item in ordered
  ]
}

pure all_programs(
  manifest: Map[Any], package: Map[Any], root: Path, files: Layout, edition: Str, what: Str, untested: Bool,
) -> Result[List[CrateTarget], Error] {
  let main = if files.main { [Found(name: tables.text(package, "name")?, path: "src/main.rs")] } else { [] }
  let bins = programs(manifest, package, root, "bin", main.extend(files.programs), edition, what)?
  return bins when untested

  for value in (manifest.get("bench") ?? []).require(List[Any])? {
    if tables.flag(value.require(Map[Any])?, "test", false)? {
      return Err(tables.unsupported(f"'test' in a benchmark of {what}"))
    }
  }
  [
    @bins, @programs(manifest, package, root, "example", files.examples, edition, what)?,
    @programs(manifest, package, root, "test", files.tests, edition, what)?,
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
      harness: false,
      test: false,
      doctest: false,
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
export pure parse(document: Map[Any], root: Path, files: Layout, source: Str, shared: Shared, untested: Bool = false) -> Result[Manifest, Error] {
  let path = root / "Cargo.toml"
  let what = path.display()
  tables.only(document, MANIFEST_FIELDS, what)?
  tables.only(tables.table(document, "hints")?, HINT_FIELDS, f"the hints of {what}")?
  let unstable = tables.words(document, "cargo-features")?
  for name in unstable {
    return Err(tables.unsupported(f"the unstable feature {name} of {what}")) when name != "public-dependency"
  }
  let package = inherited(tables.table(document, "package")?, shared, what)?
  tables.only(package, PACKAGE_FIELDS, f"the package table of {what}")?
  if "workspace" in package and (root / tables.text(package, "workspace")?).normalize() != shared.root {
    return Err(tables.unsupported(f"the workspace that {what} names"))
  }
  let name = tables.text(package, "name")?
  let version = tables.text(package, "version", missing: "0.0.0")?
  let edition = tables.text(package, "edition", missing: "2015")?
  if edition not in EDITIONS {
    return Err(tables.unsupported(f"edition {edition} of {what}"))
  }
  let wanted = requirements(document, root, edition, shared, what)?
  let features = feature_table(document, wanted)?
  let targets = [
    @library(document, package, root, files, edition, what)?,
    @all_programs(document, package, root, files, edition, what, untested)?,
    @build_script(package, root, files, edition)?,
  ]
  if targets.is_empty() or targets[0].target.kind == ["custom-build"] {
    let benches = programs(document, package, root, "bench", files.benches, edition, what)?
    if benches.is_empty() {
      return Err(tables.PlanError.Malformed(f"{what} has no library, binary, or benchmark"))
    }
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
    tells_public: "public-dependency" in unstable,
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
