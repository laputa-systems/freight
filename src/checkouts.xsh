##! Finds the packages of a git repository.
use git_checkout
use manifest
use tables

## A commit's files, with the directories of the packages of each name.
export type Checkout = {root: Path, packages: Map[List[Path]]}

# Cargo looks for packages neither in hidden directories nor in the `target` directory of a package.
pure is_searched(file: Str, all: List[Str]) -> Bool {
  let parts = file.split("/")[0..-1]
  for index in range(parts.len()) {
    return false when parts[index].starts_with(".")
    return false when parts[index] == "target" and [@parts[0..index], "Cargo.toml"].join("/") in all
  }
  true
}

## Look at the checkout in `root`. A manifest that is none is left out, as fixtures can have some.
export proc read(root: Path) -> Result[Checkout, Error] {
  let files = git_checkout.tracked(root, "Cargo.toml")?
  var packages: Map[List[Path]] = {}
  for file in files {
    continue when ! is_searched(file, files)

    if let Ok(document) = toml.read(root / file) {
      let package = tables.table(document.require(Map[Any])?, "package") ?? {}
      if let Ok(name) = tables.text(package, "name") {
        packages = packages.push(name, (root / file).parent())
      }
    }
  }
  Checkout(root:, packages:)
}

## The directory of the package `name`.
export pure directory(checkout: Checkout, name: Str, source: Str) -> Result[Path, Error] {
  let found = checkout.packages.get(name) ?? []
  if found.len() != 1 {
    return Err(tables.unsupported(f"{source}, which has {found.len()} packages {name}"))
  }
  found[0]
}

## An exclusion covers what is below it, except below a member that is listed without a pattern.
export pure is_excluded(root: Path, dir: Path, workspace: Map[Any]) -> Result[Bool, Error] {
  let excluded = [dir.starts_with(root / item) for item in tables.words(workspace, "exclude")?]
  let listed = [dir.starts_with(root / item) for item in tables.words(workspace, "members")?]
  true in excluded and true not in listed
}

## What the package in `dir`, whose manifest is `own`, can inherit: the workspace that its manifest names, or else the innermost one above it that does not exclude it.
export proc shared(checkout: Checkout, dir: Path, own: Map[Any], registries: Map[Str]) -> Result[manifest.Shared, Error] {
  let named = tables.text(tables.table(own, "package")?, "workspace", missing: "")?
  if named != "" {
    let root = (dir / named).normalize()
    let above = toml.read(root / "Cargo.toml")?.require(Map[Any])?
    return Ok(manifest.Shared(root:, workspace: tables.table(above, "workspace")?, registries:))
  }
  var root = dir
  var document = own
  while true {
    if "workspace" in document {
      let workspace = tables.table(document, "workspace")?
      return Ok(manifest.Shared(root:, workspace:, registries:)) when root == dir or ! is_excluded(root, dir, workspace)?
    }
    break when root == checkout.root

    root = root.parent()
    let above = root / "Cargo.toml"
    document = if above.exists()? { toml.read(above)?.require(Map[Any])? } else { {} }
  }
  manifest.Shared(root: dir, workspace: {}, registries:)
}
