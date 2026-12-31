##! The compiler and build-script runs of a build, and their order in Cargo's unit graph.
use capture_model as model
use features
use followed_cargo
use manifest
use profiles
use standard
use tables
use workspace

## The targets to build in the selected packages. When all are empty or false, it is what Cargo builds by default. `examples_in_docs` takes only what the documentation of the libraries needs, for `cargo test --doc`.
export type Filter = {lib: Bool, all_bins: Bool, bins: List[Str], all_tests: Bool, tests: List[Str], examples_in_docs: Bool}

## A filter that leaves the choice to Cargo's rules.
export const DEFAULT = Filter(lib: false, all_bins: false, bins: [], all_tests: false, tests: [], examples_in_docs: false)

## What a build is for. `testing` is for what `cargo test` builds. `explicit_target` is false without `--target`, when the host and the target are one platform and units are shared between them. `library` is null for the standard library that comes with the toolchain.
export type Goal = {
  selected: List[Str],
  only: Filter,
  testing: Bool,
  profile: profiles.Chosen,
  incremental: Bool?,
  target: Str,
  explicit_target: Bool,
  keeps_debuginfo: followed_cargo.KeepsDebuginfo,
  library: standard.Library?,
}

## The units of a build and the indexes of those it was asked for.
export type Plan = {units: List[model.BuildUnit], roots: List[Int]}

# `key` tells units apart and sorts as Cargo orders them.
type Node = {
  key: Str,
  package: Str,
  target: model.Target,
  settings: profiles.Settings,
  on_host: Bool,
  mode: Str,
  features: List[Str],
}

# What a unit is built for: Cargo hands this from a unit to its dependencies.
type Purpose = {on_host: Bool, host_features: Bool, unwind: Bool}

# `dev` is for a dependency that only tests and examples have, and `implied` for the standard library's crates, which no manifest names.
type Link = {
  to: Node, purpose: Purpose, extern_name: Str, dependency: Str, dev: Bool, private: Bool = false, implied: Bool = false,
}

# `library` holds the packages of the standard library that everything for the target depends on.
type Known = {space: workspace.Workspace, activated: features.Activated, goal: Goal, library: List[Str]}

type Visit = {node: Node, purpose: Purpose, leaving: Bool}

type Place = {to: Int, extern_name: Str, private: Bool, implied: Bool}

# `linked_debuginfo` is set when the unit or something that is linked into it has debug information.
type Final = {order: Str, node: Node, links: List[Place], linked_debuginfo: Bool}

const TYPE_ORDER = ["bin", "lib", "rlib", "dylib", "cdylib", "staticlib", "proc-macro"]
const KIND_ORDER = ["bin", "test", "example", "custom-build"]
const MODE_ORDER = ["test", "build", "doctest", "run-custom-build"]
const LINKABLE = ["lib", "rlib", "dylib", "proc-macro"]

pure is_library(target: model.Target) -> Bool {
  target.kind[0] not in KIND_ORDER
}

pure is_linkable(target: model.Target) -> Bool {
  is_library(target) and true in [name in LINKABLE for name in target.crate_types]
}

pure runs_on_host(target: model.Target) -> Bool {
  target.kind in [["proc-macro"], ["custom-build"]]
}

pure place(name: Str, order: List[Str]) -> Str {
  for index, known in order {
    return f"{index}" when known == name
  }
  f"9{name}"
}

pure node_key(known: Known, node: Node) -> Result[Str, Error] {
  let target = node.target
  let kind = if is_library(target) {
    "0" + [place(name, TYPE_ORDER) for name in target.crate_types].join("\t")
  } else {
    # Cargo puts the examples that are libraries before those that are programs.
    let types = if target.crate_types == ["bin"] { "9" } else { [place(name, TYPE_ORDER) for name in target.crate_types].join("\t") }
    "1" + place(target.kind[0], KIND_ORDER) + types
  }
  let package = known.space.packages.get(node.package)?
  # The standard library's copy of a crate is somewhere else than Cargo's.
  let source = target.src_path.replace(package.manifest.root.display(), with: "")
  [
    package.order, kind, target.name, source,
    profiles.sort_key(node.settings.profile)?, if node.on_host { "0" } else { "1" },
    place(node.mode, MODE_ORDER), node.features.join("\t"), if model.is_standard(node.package) { "1" } else { "0" },
  ].join("\n")
}

pure node(
  known: Known, package: workspace.Package, target: model.Target, settings: profiles.Settings, on_host: Bool, mode: Str,
  host_features: Bool,
) -> Result[Node, Error] {
  let enabled = known.activated.features.get(features.place(package.id, host_features))?
  let unnamed = Node(key: "", package: package.id, target:, settings:, on_host:, mode:, features: enabled)
  {...unnamed, key: node_key(known, unnamed)?}
}

pure settings_for(known: Known, package: workspace.Package, purpose: Purpose) -> Result[profiles.Settings, Error] {
  profiles.settings(
    known.goal.profile, package.manifest.name, package.manifest.version, package.member, package.local, purpose.on_host,
    purpose.unwind, known.goal.incremental,
  )
}

pure library_link(
  known: Known, from: Node, purpose: Purpose, to: workspace.Package, target: model.Target, names: List[Str], dev: Bool, private: Bool = false,
) -> Result[Link, Error] {
  let for_host = runs_on_host(target)
  let next = Purpose(
    on_host: purpose.on_host or for_host,
    host_features: purpose.host_features or from.target.kind == ["custom-build"] or target.kind == ["proc-macro"],
    unwind: purpose.unwind or for_host,
  )
  let crate_name = target.name.replace("-", with: "_")
  let given = set.from([if name == "" { crate_name } else { name } for name in names]).to_list()
  if given.len() > 1 {
    return Err(tables.PlanError.Malformed(f"{from.package} gives {to.id} the names {given.join(" and ")}"))
  }
  let built = node(known, to, target, settings_for(known, to, next)?, from.on_host or for_host, "build", next.host_features)?
  Link(to: built, purpose: next, extern_name: given[0], dependency: names[0], dev:, private:)
}

# The crates of the standard library that a unit can use without a manifest that names them.
pure implied_links(known: Known, from: Node) -> Result[List[Link], Error] {
  return Ok([]) when known.library.is_empty() or from.on_host or model.is_standard(from.package)

  let purpose = Purpose(on_host: false, host_features: false, unwind: false)
  collect {
    for id in known.library {
      let to = known.space.packages.get(id)?
      let library = [item.target for item in to.manifest.targets if is_library(item.target)][0]
      let link = library_link(known, from, purpose, to, library, [""], false)?
      # Only what these crates need follows the rule that a test unwinds.
      yield {...link, purpose: {...link.purpose, unwind: known.goal.testing}, implied: true}
    }
  }
}

# The programs of a package that its integration tests can start.
pure program_links(known: Known, from: Node, package: workspace.Package) -> Result[List[Link], Error] {
  let purpose = Purpose(on_host: false, host_features: false, unwind: false)
  let usable = available(known, package, false)?
  [
    Link(
      to: node(known, package, item.target, settings_for(known, package, purpose)?, from.on_host, "build", false)?,
      purpose:, extern_name: item.target.name.replace("-", with: "_"), dependency: "", dev: false,
    )
    for item in package.manifest.targets
    if item.target.kind == ["bin"] and missing(item, usable).is_empty()
  ]
}

pure links_of(known: Known, from: Node, purpose: Purpose) -> Result[List[Link], Error] {
  let package = known.space.packages.get(from.package)?
  let scripts = [item.target for item in package.manifest.targets if item.target.kind == ["custom-build"]]
  let for_script = {...purpose, on_host: true, unwind: true}
  if from.mode == "run-custom-build" {
    let built = node(
      known, package, from.target, settings_for(known, package, for_script)?, true, "build", purpose.host_features,
    )?
    return Ok([
      Link(to: built, purpose: for_script, extern_name: from.target.name.replace("-", with: "_"), dependency: "", dev: false),
    ])
  }
  let is_script = from.target.kind == ["custom-build"]
  let testing = from.mode in ["test", "doctest"] or from.target.kind == ["example"]
  let tells = package.manifest.tells_public and is_library(from.target)
  var wanted: Map[Str] = {}
  var only_dev: Map[Bool] = {}
  var public: Map[Bool] = {}
  for edge in package.edges {
    let dev = edge.requirement.kind == manifest.Dev
    continue when (edge.requirement.kind == manifest.Build) != is_script or (dev and ! testing)
    continue when ! (if from.on_host { edge.on_host } else { edge.on_target })

    if edge.requirement.optional {
      let key = features.optional(from.package, purpose.host_features, edge.requirement.name)
      continue when key not in known.activated.dependencies
    }
    wanted[known.space.packages.get(edge.to)?.order] = edge.to
    only_dev[edge.to] = dev and (only_dev.get(edge.to) ?? true)
    public[edge.to] = edge.requirement.public or (public.get(edge.to) ?? false)
  }
  var links = implied_links(known, from)?
  for id in wanted.values() {
    let to = known.space.packages.get(id)?
    let libraries = [item.target for item in to.manifest.targets if is_library(item.target)]
    continue when libraries.is_empty()

    links += [library_link(known, from, purpose, to, libraries[0], package.names.get(id)?, only_dev.get(id)?, private: tells and ! public.get(id)?)?]
  }
  return links when is_script

  for script in scripts {
    let ran = node(
      known, package, script, profiles.for_running(from.settings), from.on_host, "run-custom-build",
      purpose.host_features,
    )?
    links += [
      Link(
        to: ran, purpose: for_script, extern_name: script.name.replace("-", with: "_"), dependency: "", dev: false,
        private: tells,
      ),
    ]
  }
  if ! is_library(from.target) or from.mode == "doctest" {
    let own = [item.target for item in package.manifest.targets if is_linkable(item.target)]
    if ! own.is_empty() {
      links += [library_link(known, from, purpose, package, own[0], [""], false)?]
    }
  }
  if from.target.kind == ["test"] { links.extend(program_links(known, from, package)?) } else { links }
}

# The features that a target's `required-features` can name: the package's own, and NAME/FEATURE for its dependencies.
pure available(known: Known, package: workspace.Package, dev: Bool) -> Result[List[Str], Error] {
  var names = known.activated.features.get(features.place(package.id, false)) ?? []
  for edge in package.edges {
    continue when edge.requirement.kind == manifest.Dev and ! dev

    let on_host = edge.requirement.kind == manifest.Build or features.is_macro(known.space.packages.get(edge.to)?)
    let theirs = known.activated.features.get(features.place(edge.to, on_host)) ?? []
    names += [f"{edge.requirement.name}/{name}" for name in theirs]
  }
  names
}

pure missing(item: manifest.CrateTarget, usable: List[Str]) -> List[Str] {
  [name for name in item.required_features if name not in usable]
}

pure is_named(item: manifest.CrateTarget, only: Filter) -> Bool {
  (item.target.kind == ["bin"] and item.target.name in only.bins)
    or (item.target.kind == ["test"] and item.target.name in only.tests)
}

# The modes in which the build was asked for a target.
pure modes(item: manifest.CrateTarget, goal: Goal) -> List[Str] {
  let {only, testing, ..} = goal
  let {kind, ..} = item.target
  let mode = if testing { "test" } else { "build" }
  if only.examples_in_docs {
    # Cargo does not look at `doctest` in the manifest when it is asked for these.
    let can_have = is_library(item.target) and true in [name in manifest.DOCTESTABLE for name in item.target.crate_types]
    return if can_have { ["doctest"] } else { [] }
  }
  if only != DEFAULT {
    let wanted = is_named(item, only)
      or (only.lib and is_library(item.target))
      or (only.all_bins and kind == ["bin"])
      or (only.all_tests and item.test)
    return if wanted { [mode] } else { [] }
  }
  if ! testing {
    return if is_library(item.target) or kind == ["bin"] { ["build"] } else { [] }
  }
  # Cargo builds the examples as well, to see that they compile.
  let tested = if item.test { ["test"] } else if kind == ["example"] { ["build"] } else { [] }
  if item.doctest { tested.push("doctest") } else { tested }
}

pure asked_for(known: Known) -> Result[List[Node], Error] {
  let {only, testing, ..} = known.goal
  var absent = [f"--bin {name}" for name in only.bins].extend([f"--test {name}" for name in only.tests])
  if only.lib {
    absent += ["--lib"]
  }
  var found: Map[Node] = {}
  for id in known.goal.selected {
    let package = known.space.packages.get(id)?
    let usable = available(known, package, testing)?
    for item in package.manifest.targets {
      let {kind, name, ..} = item.target
      let argument = if is_library(item.target) { "--lib" } else { f"--{kind[0]} {name}" }
      absent = [other for other in absent if other != argument]
      let needs = missing(item, usable)
      if ! needs.is_empty() and is_named(item, only) {
        return Err(tables.PlanError.Malformed(f"{argument} needs the features {needs.join(", ")}"))
      }
      continue when ! needs.is_empty()

      let is_macro = kind == ["proc-macro"]
      let purpose = Purpose(on_host: false, host_features: is_macro, unwind: is_macro or testing)
      let settings = settings_for(known, package, purpose)?
      for mode in modes(item, known.goal) {
        let made = node(known, package, item.target, settings, is_macro, mode, is_macro)?
        found[made.key] = made
      }
    }
  }
  if ! absent.is_empty() {
    return Err(tables.PlanError.Malformed(f"{absent[0]}, which no selected package has"))
  }
  found.values()
}

# Every unit's links before units are shared between the host and the target.
pure graph(known: Known, roots: List[Node]) -> Result[Map[List[Link]], Error] {
  var nodes: Map[Node] = {}
  for root in roots {
    nodes[root.key] = root
  }
  var links: Map[List[Link]] = {}
  for root in roots {
    let is_macro = root.target.kind == ["proc-macro"]
    let purpose = Purpose(on_host: is_macro, host_features: is_macro, unwind: is_macro or known.goal.testing)
    var pending = [Visit(node: root, purpose:, leaving: false)]
    while ! pending.is_empty() {
      let now = pending[pending.len() - 1]
      pending = pending[..pending.len() - 1]
      continue when now.node.key in links

      var found: List[Link] = []
      for link in links_of(known, now.node, now.purpose)? {
        if link.to.key not in nodes {
          nodes[link.to.key] = link.to
        }
        found += [{...link, to: nodes.get(link.to.key)?}]
      }
      links[now.node.key] = found
      for index in range(found.len()) {
        let link = found[found.len() - 1 - index]
        pending += [Visit(node: link.to, purpose: link.purpose, leaving: false)]
      }
    }
  }
  with_metadata(known, links)
}

# A build script also waits for the build scripts of its package's dependencies that have `links`.
pure with_metadata(known: Known, links: Map[List[Link]]) -> Result[Map[List[Link]], Error] {
  var added: Map[List[Link]] = {}
  for siblings in links.values() {
    for script in siblings {
      continue when script.to.mode != "run-custom-build"

      for other in siblings {
        continue when other.dev or other.to.package == script.to.package or ! is_linkable(other.to.target)

        let package = known.space.packages.get(other.to.package)?
        continue when package.manifest.links == ""

        for theirs in links.get(other.to.key)? {
          if theirs.to.mode == "run-custom-build" {
            let name = if other.dependency == "" { package.manifest.name } else { other.dependency }
            let link = {...theirs, dependency: name, private: false}
            if link not in (added.get(script.to.key) ?? []) {
              added = added.push(script.to.key, link)
            }
          }
        }
      }
    }
  }
  var full: Map[List[Link]] = {}
  for {key, value} in links {
    let all = value.extend(added.get(key) ?? [])
    full[key] = all |> sort-by .extern_name |> sort-by .to.key
  }
  full
}

pure has_debuginfo(node: Node) -> Bool {
  node.settings.profile.debuginfo != "none"
}

pure stripped(profile: model.Profile) -> model.Profile {
  if profile.debuginfo == "none" { {...profile, strip: "debuginfo"} } else { profile }
}

pure links_debuginfo(below: List[Final]) -> Bool {
  true in [item.linked_debuginfo and ! runs_on_host(item.node.target) for item in below]
}

pure below_keep_debuginfo(known: Known, below: List[Final]) -> Bool {
  match known.goal.keeps_debuginfo {
    followed_cargo.Direct => true in [has_debuginfo(item.node) for item in below]
    followed_cargo.Linked => links_debuginfo(below)
  }
}

# Settles the deferred settings, and makes one unit of a host and a target unit that then are the same.
pure settled(known: Known, links: Map[List[Link]], node: Node, on_host: Bool, below: List[Final]) -> Result[Node, Error] {
  var profile = node.settings.profile
  let strips = node.settings.strip_deferred and ! below_keep_debuginfo(known, below)
  let strips_first = known.goal.keeps_debuginfo == followed_cargo.Direct
  if strips and strips_first {
    profile = stripped(profile)
  }
  let shared = ! known.goal.explicit_target
  if on_host and shared and node.settings.debuginfo_deferred {
    let twin = {...node, on_host: false, settings: {...node.settings, profile: profile}}
    if node_key(known, twin)? not in links {
      profile = {...profile, debuginfo: "none"}
    }
  }
  if strips and ! strips_first {
    profile = stripped(profile)
  }
  let made = {...node, on_host: node.on_host or shared, settings: {...node.settings, profile: profile}}
  {...made, key: node_key(known, made)?}
}

pure has_harness(known: Known, node: Node) -> Result[Bool, Error] {
  let targets = known.space.packages.get(node.package)?.manifest.targets
  node.mode == "test" and true in [item.harness for item in targets if item.target == node.target]
}

# The build with the packages of the standard library added to the user's.
pure with_library(own: Known, library: standard.Library, roots: List[Node]) -> Result[Known, Error] {
  let {space, activated, ..} = own
  let tested = library.harness != "" and true in [has_harness(own, root)? for root in roots]
  {
    ...own,
    space: {...space, packages: {...space.packages, ...library.packages}},
    activated: features.Activated(
      features: {...activated.features, ...library.activated.features},
      dependencies: {...activated.dependencies, ...library.activated.dependencies},
    ),
    library: if tested { set.from([@library.roots, library.harness]).to_list() } else { library.roots },
  }
}

## Plan a build.
export pure plan(space: workspace.Workspace, activated: features.Activated, goal: Goal) -> Result[Plan, Error] {
  let own = Known(space:, activated:, goal:, library: [])
  let roots = asked_for(own)?
  let known = if let library = goal.library { with_library(own, library, roots)? } else { own }
  let links = graph(known, roots)?
  var finals: List[Final] = []
  var numbers: Map[Int] = {}
  var identities: Map[Int] = {}
  var seen: Map[Bool] = {}
  for root in roots {
    var pending = [Visit(node: root, purpose: {on_host: false, host_features: false, unwind: false}, leaving: false)]
    while ! pending.is_empty() {
      let now = pending[pending.len() - 1]
      pending = pending[..pending.len() - 1]
      let key = now.node.key
      if ! now.leaving {
        continue when key in seen

        seen[key] = true
        pending += [{...now, leaving: true}]
        let below = links.get(key)?
        for index in range(below.len()) {
          let link = below[below.len() - 1 - index]
          pending += [Visit(node: link.to, purpose: link.purpose, leaving: false)]
        }
        continue
      }
      let below = [
        Place(to: numbers.get(link.to.key)?, extern_name: link.extern_name, private: link.private, implied: link.implied) for link in links.get(key)?
      ]
      let theirs = [finals[link.to] for link in below]
      let made = settled(known, links, now.node, now.purpose.on_host, theirs)?
      let identity = f"{made.key}\n{[f"{link.to}" for link in below].join(",")}"
      if identity not in identities {
        identities[identity] = finals.len()
        let linked_debuginfo = has_debuginfo(made) or links_debuginfo(theirs)
        finals += [Final(order: made.key, node: made, links: below, linked_debuginfo:)]
      }
      numbers[key] = identities.get(identity)?
    }
  }

  let order = range(finals.len()).collect() |> sort-by { |index| finals[index].order }
  var positions: Map[Int] = {}
  for index in range(order.len()) {
    if index > 0 and finals[order[index]].order == finals[order[index - 1]].order {
      return Err(tables.unsupported(f"two units of {finals[order[index]].node.package} that differ only in their dependencies"))
    }
    positions[f"{order[index]}"] = index
  }
  let units = [
    model.BuildUnit(
      package: finals[number].node.package,
      target: finals[number].node.target,
      profile: finals[number].node.settings.profile,
      platform: if finals[number].node.on_host { "" } else { goal.target },
      mode: finals[number].node.mode,
      features: finals[number].node.features,
      dependencies: [
        model.Dependency(
          index: positions.get(f"{link.to}")?, extern_crate_name: link.extern_name, private: link.private, noprelude: link.implied, nounused: link.implied,
        ) for link in finals[number].links
      ],
    ) for number in order
  ]
  Plan(units:, roots: [positions.get(f"{numbers.get(root.key)?}")? for root in roots])
}
