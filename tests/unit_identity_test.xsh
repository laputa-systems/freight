use builds
use graph
use unit_order

pure swap(index: Int, left: Int, right: Int) -> Int {
  if index == left { right } else if index == right { left } else { index }
}

test dependency_distinct_units_build_with_their_own_externs { |ctx|
  let project = builds.fixture(ctx, "unit-identity")?
  let cargo = builds.cargo(project, [], selection: [], profile: "dev")?
  let freight = builds.workspace(project, ["--profile", "dev"])?
  test.eq([cargo.exit_code, freight.exit_code], [0, 0])?
  builds.same_runs(project, cargo, freight, "dependency-distinct build")?
}

test dependency_distinct_units_match_cargo { |ctx|
  let project = builds.fixture(ctx, "unit-identity")?
  for testing in [false, true] {
    let plan = builds.same(project, [], "dependency-distinct units", testing:)?
    let middle = [unit for unit in plan.units if unit.target.name == "middle" and unit.mode == "build"]
    test.eq(middle.len(), 2)?
    test.ok(middle[0].dependencies != middle[1].dependencies, "middle units use distinct dependencies")?
    let places = [index for index in range(plan.units.len()) if plan.units[index].target.name == "middle" and plan.units[index].mode == "build"]
    let left = places[0]
    let right = places[1]
    let reversed = [
      {...plan.units[swap(index, left, right)], dependencies: [
        {...edge, index: swap(edge.index, left, right)} for edge in plan.units[swap(index, left, right)].dependencies
      ]} for index in range(plan.units.len())
    ]
    let ordered = unit_order.canonical(reversed, [swap(root, left, right) for root in plan.roots], plan.packages)?
    test.eq(ordered.units, plan.units, "remapped tie order")?
    test.eq(ordered.roots, plan.roots, "remapped roots")?
    var changed = plan.units
    changed[left] = {...changed[left], dependencies: changed[right].dependencies}
    test.ok(unit_order.canonical(changed, plan.roots, plan.packages) is Err(_), "duplicate identity is refused")?
    let again = builds.same(project, [], "repeated plan", testing:)?
    test.eq(plan.units, again.units)?
    let settings = graph.Settings(target_dir: (project.base / "out").display(), xsh: p"/xsh", launcher: p"/launcher", wrapper: "", config_env: {})
    let tasks = graph.build_plan(plan, settings)?.tasks
    let middle_tasks = [task for task in tasks if task.name.starts_with("middle-")]
    test.eq(middle_tasks.len(), 2)?
    test.ok(middle_tasks[0].name != middle_tasks[1].name, "distinct artifact identities")?
    let leaf_paths = [[word.require(Str)? for word in task.argv if word is Str and word.require(Str)?.starts_with("leaf=")] for task in middle_tasks]
    test.eq([paths.len() for paths in leaf_paths], [1, 1])?
    test.ok(leaf_paths[0] != leaf_paths[1], "distinct leaf extern paths")?
    let parents = [task for task in tasks if task.name.starts_with("unit-macro-") or task.name.starts_with("unit-identity-")]
    let middle_paths = [word.require(Str)? for task in parents for word in task.argv if word is Str and word.require(Str)?.starts_with("middle=")]
    for task in middle_tasks {
      let outputs = [file.display() for file in task.outputs]
      test.ok(true in [word.replace("middle=", with: "") in outputs for word in middle_paths], f"parent uses {task.name}")?
    }
  }
}
