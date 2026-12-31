##! Which features and optional dependencies a build turns on, as Cargo's resolvers decide: with 2 and 3, a package that both the host and the target need has two answers.
use manifest
use tables
use workspace

## What the command line asks of the selected packages.
export type Request = {names: List[Str], all: Bool, default: Bool}

## Features and optional dependencies by package and platform; `features` has every package that the build reaches.
export type Activated = {features: Map[List[Str]], dependencies: Map[Bool]}

# What a step turns on: a package as it is, one of its features, an optional dependency, or a feature of a dependency.
enum Subject { Arrival, Feature, Dependency, DependencyFeature }

type Step = {package: Str, on_host: Bool, kind: Subject, dependency: Str, feature: Str, weak: Bool}

## The key of a package in `Activated.features`. `on_host` is for build scripts, procedural macros and what they use.
export pure place(package: Str, on_host: Bool) -> Str {
  if on_host { f"host\t{package}" } else { f"target\t{package}" }
}

## The key of an optional dependency in `Activated.dependencies`.
export pure optional(package: Str, on_host: Bool, name: Str) -> Str {
  f"{place(package, on_host)}\t{name}"
}

## Whether the package's library is a procedural macro.
export pure is_macro(package: workspace.Package) -> Bool {
  true in [item.target.kind == ["proc-macro"] for item in package.manifest.targets]
}

pure step(package: Str, on_host: Bool, value: Str) -> Step {
  if "/" in value {
    let cut = value.split("/", maxsplit: 1)
    let weak = cut[0].ends_with("?")
    let dependency = if weak { cut[0].byte_slice(0, cut[0].byte_len() - 1) } else { cut[0] }
    return Step(package:, on_host:, kind: DependencyFeature, dependency:, feature: cut[1], weak:)
  }
  if value.starts_with("dep:") {
    return Step(package:, on_host:, kind: Dependency, dependency: value.byte_slice(4), feature: "", weak: false)
  }
  Step(package:, on_host:, kind: Feature, dependency: "", feature: value, weak: false)
}

pure asked(edge: workspace.Edge, on_host: Bool, to: workspace.Package) -> List[Step] {
  let named = [step(edge.to, on_host, name) for name in edge.requirement.features]
  if edge.requirement.default_features and "default" in to.manifest.features {
    named.push(step(edge.to, on_host, "default"))
  } else {
    named
  }
}

pure arrival(package: Str, on_host: Bool) -> Step {
  Step(package:, on_host:, kind: Arrival, dependency: "", feature: "", weak: false)
}

# What only the tests of a package need counts when the package itself is asked for, not when it is a dependency.
pure edges_of(space: workspace.Workspace, package: workspace.Package, on_host: Bool, asked_for: Bool) -> List[workspace.Edge] {
  [
    edge for edge in package.edges
    if asked_for or edge.requirement.kind != manifest.Dev
    if space.one_answer or (if on_host or edge.requirement.kind == manifest.Build { edge.on_host } else { edge.on_target })
  ]
}

pure requested(space: workspace.Workspace, selected: List[Str], request: Request) -> Result[List[Step], Error] {
  var steps: List[Step] = []
  var unknown = request.names
  for id in selected {
    let package = space.packages.get(id)?
    let known = package.manifest.features
    var values = if request.all { known.keys() } else { [] }
    if request.default and "default" in known {
      values += ["default"]
    }
    for name in request.names {
      let owner = name.split("/")[0]
      if "/" in name and owner == package.manifest.name {
        values += [name.split("/", maxsplit: 1)[1]]
      } else if name in known or ("/" in name and owner in [edge.requirement.name for edge in package.edges]) {
        values += [name]
      } else {
        continue
      }
      unknown = [other for other in unknown if other != name]
    }
    for on_host in if is_macro(package) and ! space.one_answer { [false, true] } else { [false] } {
      steps += [step(id, on_host, value) for value in values]
      steps += [arrival(id, on_host)]
    }
  }
  if ! unknown.is_empty() {
    return Err(tables.PlanError.Malformed(f"no selected package has the feature {unknown[0]}"))
  }
  steps
}

## Work out the features of a build of the `selected` packages.
export pure resolve(space: workspace.Workspace, selected: List[Str], request: Request) -> Result[Activated, Error] {
  var steps = requested(space, selected, request)?
  var features: Map[List[Str]] = {}
  var dependencies: Map[Bool] = {}
  var enabled: Map[Bool] = {}
  var visited: Map[Bool] = {}
  var postponed: Map[List[Str]] = {}
  var next = 0
  while next < steps.len() {
    let now = steps[next]
    next += 1
    let here = place(now.package, now.on_host)
    let package = space.packages.get(now.package)?
    if here not in features {
      features[here] = []
    }
    if now.kind == Feature {
      let key = f"{here}\t{now.feature}"
      continue when key in enabled

      if now.feature not in package.manifest.features {
        return Err(tables.PlanError.Malformed(f"{package.manifest.name} {package.manifest.version} has no feature '{now.feature}'"))
      }
      enabled[key] = true
      features[here] = features.get(here)?.push(now.feature)
      steps += [step(now.package, now.on_host, value) for value in package.manifest.features.get(now.feature)?]
      continue
    }
    if now.kind == Arrival {
      continue when here in visited

      visited[here] = true
    }
    let key = f"{here}\t{now.dependency}"
    if now.kind == Dependency {
      continue when key in dependencies

      if now.dependency in package.unlocked {
        let what = f"{package.manifest.name} {package.manifest.version} needs {now.dependency}"
        return Err(tables.PlanError.Stale(f"Cargo.lock is out of date: {what}"))
      }
      dependencies[key] = true
    }
    for edge in edges_of(space, package, now.on_host, now.package in selected) {
      let to = space.packages.get(edge.to)?
      let on_host = ! space.one_answer and (now.on_host or edge.requirement.kind == manifest.Build or is_macro(to))
      if now.kind == Arrival {
        if ! edge.requirement.optional {
          steps += asked(edge, on_host, to).push(arrival(edge.to, on_host))
        }
        continue
      }
      continue when edge.requirement.name != now.dependency

      if now.kind == Dependency {
        steps += [step(edge.to, on_host, name) for name in postponed.get(key) ?? []]
        steps += asked(edge, on_host, to).push(arrival(edge.to, on_host))
        continue
      }
      if edge.requirement.optional {
        if now.weak and key not in dependencies {
          postponed = postponed.push(key, now.feature)
          continue
        }
        steps += [step(now.package, now.on_host, f"dep:{now.dependency}")]
        if ! now.weak and now.dependency in package.manifest.features {
          steps += [step(now.package, now.on_host, now.dependency)]
        }
      }
      steps += [step(edge.to, on_host, now.feature)]
    }
  }
  var sorted: Map[List[Str]] = {}
  for {key, value} in features {
    sorted[key] = value |> sort()
  }
  if space.one_answer {
    for {key, value} in sorted {
      sorted[key.replace("target\t", with: "host\t")] = value
    }
    for key in dependencies.keys() {
      dependencies[key.replace("target\t", with: "host\t")] = true
    }
  }
  Activated(features: sorted, dependencies:)
}
