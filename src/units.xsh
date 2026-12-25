##! The compiler and build-script runs of a build, and their order in Cargo's unit graph.
use capture_model as model
use features
use followed_cargo
use manifest
use profiles
use tables
use workspace

## What a build is for. `bins` names the only targets to build when it is not empty. `explicit_target` is false without `--target`, when the host and the target are one platform and units are shared between them.
export type Goal = {
  selected: List[Str],
  bins: List[Str],
  profile: Str,
  profile_table: Map[Any],
  incremental: Bool?,
  target: Str,
  explicit_target: Bool,
  keeps_debuginfo: followed_cargo.KeepsDebuginfo,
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

type Link = {to: Node, purpose: Purpose, extern_name: Str, dependency: Str}

type Known = {space: workspace.Workspace, activated: features.Activated, goal: Goal}

type Visit = {node: Node, purpose: Purpose, leaving: Bool}

type Place = {to: Int, extern_name: Str}

# `linked_debuginfo` is set when the unit or something that is linked into it has debug information.
type Final = {order: Str, node: Node, links: List[Place], linked_debuginfo: Bool}

const TYPE_ORDER = ["bin", "lib", "rlib", "dylib", "cdylib", "staticlib", "proc-macro"]
const LINKABLE = ["lib", "rlib", "dylib", "proc-macro"]

pure is_library(target: model.Target) -> Bool {
  target.kind != ["bin"] and target.kind != ["custom-build"]
}

pure is_linkable(target: model.Target) -> Bool {
  is_library(target) and true in [name in LINKABLE for name in target.crate_types]
}

pure runs_on_host(target: model.Target) -> Bool {
  target.kind in [["proc-macro"], ["custom-build"]]
}

pure type_place(name: Str) -> Str {
  for index, known in TYPE_ORDER {
    return f"{index}" when known == name
  }
  f"9{name}"
}

pure node_key(known: Known, node: Node) -> Result[Str, Error] {
  let target = node.target
  let kind = if is_library(target) {
    "0" + [type_place(name) for name in target.crate_types].join("\t")
  } else if target.kind == ["bin"] {
    "1"
  } else {
    "2"
  }
  [
    known.space.packages.get(node.package)?.order, kind, target.name, target.src_path,
    profiles.sort_key(node.settings.profile)?, if node.on_host { "0" } else { "1" },
    if node.mode == "build" { "0" } else { "1" }, node.features.join("\t"),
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
    known.goal.profile, known.goal.profile_table, package.manifest.name, package.manifest.version, package.member,
    package.local, purpose.on_host, purpose.unwind, known.goal.incremental,
  )
}

pure library_link(
  known: Known, from: Node, purpose: Purpose, to: workspace.Package, target: model.Target, names: List[Str],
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
  Link(to: built, purpose: next, extern_name: given[0], dependency: names[0])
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
      Link(to: built, purpose: for_script, extern_name: from.target.name.replace("-", with: "_"), dependency: ""),
    ])
  }
  let is_script = from.target.kind == ["custom-build"]
  var wanted: Map[Str] = {}
  for edge in package.edges {
    continue when (edge.requirement.kind == manifest.Build) != is_script
    continue when ! (if from.on_host { edge.on_host } else { edge.on_target })

    if edge.requirement.optional {
      let key = features.optional(from.package, purpose.host_features, edge.requirement.name)
      continue when key not in known.activated.dependencies
    }
    wanted[known.space.packages.get(edge.to)?.order] = edge.to
  }
  var links: List[Link] = []
  for id in wanted.values() {
    let to = known.space.packages.get(id)?
    let libraries = [item.target for item in to.manifest.targets if is_library(item.target)]
    continue when libraries.is_empty()

    links += [library_link(known, from, purpose, to, libraries[0], package.names.get(id)?)?]
  }
  return links when is_script

  for script in scripts {
    let ran = node(
      known, package, script, profiles.for_running(from.settings), from.on_host, "run-custom-build",
      purpose.host_features,
    )?
    links += [Link(to: ran, purpose: for_script, extern_name: script.name.replace("-", with: "_"), dependency: "")]
  }
  if from.target.kind == ["bin"] {
    let own = [item.target for item in package.manifest.targets if is_linkable(item.target)]
    if ! own.is_empty() {
      links += [library_link(known, from, purpose, package, own[0], [""])?]
    }
  }
  links
}

# The features that a target's `required-features` can name: the package's own, and NAME/FEATURE for its dependencies.
pure available(known: Known, package: workspace.Package) -> Result[List[Str], Error] {
  var names = known.activated.features.get(features.place(package.id, false)) ?? []
  for edge in package.edges {
    let on_host = edge.requirement.kind == manifest.Build or features.is_macro(known.space.packages.get(edge.to)?)
    let theirs = known.activated.features.get(features.place(edge.to, on_host)) ?? []
    names += [f"{edge.requirement.name}/{name}" for name in theirs]
  }
  names
}

pure asked_for(known: Known) -> Result[List[Node], Error] {
  let bins = known.goal.bins
  var absent = bins
  var found: Map[Node] = {}
  for id in known.goal.selected {
    let package = known.space.packages.get(id)?
    let usable = available(known, package)?
    for item in package.manifest.targets {
      if ! bins.is_empty() {
        continue when item.target.kind != ["bin"] or item.target.name not in bins

        absent = [name for name in absent if name != item.target.name]
      }
      let missing = [name for name in item.required_features if name not in usable]
      if ! missing.is_empty() and ! bins.is_empty() {
        return Err(tables.PlanError.Malformed(f"--bin {item.target.name} needs the features {missing.join(", ")}"))
      }
      continue when item.target.kind == ["custom-build"] or ! missing.is_empty()

      let is_macro = item.target.kind == ["proc-macro"]
      let settings = settings_for(known, package, {on_host: false, host_features: is_macro, unwind: is_macro})?
      let made = node(known, package, item.target, settings, is_macro, "build", is_macro)?
      found[made.key] = made
    }
  }
  if ! absent.is_empty() {
    return Err(tables.PlanError.Malformed(f"--bin {absent[0]}, which no selected package has"))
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
    var pending = [Visit(node: root, purpose: {on_host: is_macro, host_features: is_macro, unwind: is_macro}, leaving: false)]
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
        continue when other.to.package == script.to.package or ! is_linkable(other.to.target)

        let package = known.space.packages.get(other.to.package)?
        continue when package.manifest.links == ""

        for theirs in links.get(other.to.key)? {
          if theirs.to.mode == "run-custom-build" {
            let name = if other.dependency == "" { package.manifest.name } else { other.dependency }
            let link = {...theirs, dependency: name}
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

## Plan a build.
export pure plan(space: workspace.Workspace, activated: features.Activated, goal: Goal) -> Result[Plan, Error] {
  let known = Known(space:, activated:, goal:)
  let roots = asked_for(known)?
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
        Place(to: numbers.get(link.to.key)?, extern_name: link.extern_name) for link in links.get(key)?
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
          index: positions.get(f"{link.to}")?, extern_crate_name: link.extern_name, noprelude: false, nounused: false,
        ) for link in finals[number].links
      ],
    ) for number in order
  ]
  Plan(units:, roots: [positions.get(f"{numbers.get(root.key)?}")? for root in roots])
}
