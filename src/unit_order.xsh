##! Canonical ordering for units with equal Cargo sort keys.
use capture_model as model
use graph

## A graph with remapped unit and root indices.
export type Ordered = {units: List[model.BuildUnit], roots: List[Int]}

type EdgeIdentity = {extern_crate_name: Str, private: Bool, noprelude: Bool, nounused: Bool, identity: Str}

error OrderError = Ambiguous

## Order tied units by their dependency graph and remap all indices.
export pure canonical(units: List[model.BuildUnit], roots: List[Int], packages: Map[model.Package]) -> Result[Ordered, Error] {
  let bases: List[model.BuildUnit] = [{...unit, dependencies: []} for unit in units]
  var groups: List[Int] = []
  var group = 0
  var tied = false
  for index in range(units.len()) {
    if index > 0 {
      if bases[index] == bases[index - 1] {
        tied = true
      } else {
        group += 1
      }
    }
    groups += [group]
  }
  return Ordered(units:, roots:) when ! tied

  var identities: Map[Str] = {}
  for index in graph.build_order(units)? {
    let unit = units[index]
    let root = packages.get(unit.package)?.root
    let target = {...unit.target, src_path: unit.target.src_path.replace(root, with: "")}
    let own: model.BuildUnit = {...unit, target: target, dependencies: []}
    let dependencies: List[EdgeIdentity] = [
      EdgeIdentity(extern_crate_name: dependency.extern_crate_name, private: dependency.private, noprelude: dependency.noprelude,
        nounused: dependency.nounused, identity: identities.get(f"{dependency.index}")?) for dependency in unit.dependencies
    ]
    identities[f"{index}"] = bytes.from_text(json.encode({own, dependencies})?).sha256().hex()
  }
  let indices = range(units.len()).collect() |> sort-by { |index| identities.get(f"{index}")? } |> sort-by { |index| groups[index] }
  var positions: Map[Int] = {}
  for position, index in indices {
    if position > 0 {
      let previous = indices[position - 1]
      if groups[index] == groups[previous] and identities.get(f"{index}")? == identities.get(f"{previous}")? {
        return Err(OrderError.Ambiguous(f"duplicate unit identity for {units[index].package}"))
      }
    }
    positions[f"{index}"] = position
  }
  Ordered(
    units: [{...units[index], dependencies: [{...dep, index: positions.get(f"{dep.index}")?} for dep in units[index].dependencies]} for index in indices],
    roots: [positions.get(f"{index}")? for index in roots],
  )
}
