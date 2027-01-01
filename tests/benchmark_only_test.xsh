use builds

proc project_with_bench(ctx: TestContext) -> Result[builds.Project, Error] {
  let project = builds.fixture(ctx, "plain")?
  let package = project.root / "benchmark"
  (package / "benches").mkdir(parents: true)?
  (package / "Cargo.toml").write("""[package]
name = "benchmark-only"
version = "0.1.0"
edition = "2021"

[[bench]]
name = "measure"
harness = false
""")?
  (package / "benches/measure.rs").write("fn main() {}\n")?
  let manifest = project.root / "Cargo.toml"
  manifest.write(manifest.read_text()?.replace("[workspace]", with: "[workspace]\nmembers = [\"benchmark\"]"))?
  let cargo = project.toolchain / "bin/cargo"
  cd (project.root) { run $cargo generate-lockfile --offline }?
  project
}

test bench_only_member_matches_cargo_without_selecting_benches { |ctx|
  let project = project_with_bench(ctx)?
  for testing in [false, true] {
    let graph = builds.same(project, ["--workspace"], "bench-only member", testing:)?
    test.ok("measure" not in [unit.target.name for unit in graph.units], "default graph does not build the bench")?
  }
}

test missing_bench_does_not_make_a_valid_package { |ctx|
  let project = project_with_bench(ctx)?
  let manifest = project.root / "benchmark/Cargo.toml"
  manifest.write("""[package]
name = "benchmark-only"
version = "0.1.0"
edition = "2021"
autobenches = false
""")?
  let command = builds.plan_command(project, ["--workspace"])?
  let status = process.run(process.command_argv(command[0], command))?
  test.ok(! status.ok, "a disabled inferred benchmark does not make a target")?
  manifest.write(manifest.read_text()?.replace("autobenches = false\n", with: ""))?
  (project.root / "benchmark/benches/measure.rs").remove()?
  let missing = process.run(process.command_argv(command[0], command))?
  test.ok(! missing.ok, "a package without any targets is refused")?
}

test explicit_benchmark_selection_is_refused { |ctx|
  let project = project_with_bench(ctx)?
  let command = builds.plan_command(project, ["--bench", "measure"])?
  let status = process.run(process.command_argv(command[0], command))?
  test.ok(! status.ok, "benchmark selection is unsupported")?
}
