use builds
use lockfile

proc project_with_unused(ctx: TestContext) -> Result[builds.Project, Error] {
  let project = builds.fixture(ctx, "plain")?
  let patch = project.root / "spare"
  (patch / "src").mkdir(parents: true)?
  (patch / "Cargo.toml").write("""[package]
name = "spare"
version = "1.0.0"
edition = "2021"
""")?
  (patch / "src/lib.rs").write("pub fn spare() {}\n")?
  let manifest = project.root / "Cargo.toml"
  manifest.write(manifest.read_text()? + "\n[patch.crates-io]\nspare = { path = \"spare\" }\n")?
  let cargo = project.toolchain / "bin/cargo"
  cd (project.root) { run $cargo generate-lockfile --offline }?
  project
}

proc plan_refuses(project: builds.Project) {
  let command = builds.plan_command(project, ["--workspace"])?
  let status = process.run(process.command_argv(command[0], command))?
  test.ok(! status.ok, "Freight refuses a stale or unsupported unused patch")?
}

test unused_patch_is_not_in_cargo_or_freight_graph { |ctx|
  let project = project_with_unused(ctx)?
  let unused = lockfile.unused(project.root / "Cargo.lock")?
  test.eq(unused.len(), 1)?
  test.eq(unused[0].name, "spare")?
  let locked = lockfile.read(project.root / "Cargo.lock")?
  test.ok("spare" not in [package.name for package in locked.values()], "unused patch is not a package")?
  for testing in [false, true] {
    let graph = builds.same(project, ["--workspace"], "unused patch", testing:)?
    test.ok("spare" not in [unit.target.name for unit in graph.units], "unused patch has no unit")?
  }
}

test unused_patch_changes_fail_closed { |ctx|
  let project = project_with_unused(ctx)?
  let lock = project.root / "Cargo.lock"
  let original = lock.read_text()?
  lock.write(original + "unknown = true\n")?
  test.ok(lockfile.read(lock) is Err(_), "unknown unused field is refused")?
  lock.write(original)?
  let patch_manifest = project.root / "spare/Cargo.toml"
  let contents = patch_manifest.read_text()?
  patch_manifest.write(contents.replace("1.0.0", with: "1.0.1"))?
  plan_refuses(project)?
  patch_manifest.write(contents)?
  let manifest = project.root / "Cargo.toml"
  manifest.write(manifest.read_text()? + "\n[dependencies]\nspare = \"1\"\n")?
  plan_refuses(project)?
  let cargo = project.toolchain / "bin/cargo"
  let status = cd (project.root) { run.status $cargo metadata --locked --offline --format-version 1 }?
  test.ok(! status.ok, "Cargo also refuses the stale lockfile")?
}

test unused_git_patch_is_bound_to_its_source { |ctx|
  let project = project_with_unused(ctx)?
  let manifest = project.root / "Cargo.toml"
  let text = manifest.read_text()?
  manifest.write(text.replace("{ path = \"spare\" }", with: "{ git = \"https://example.invalid/spare\", rev = \"1234567890123456789012345678901234567890\" }"))?
  let lock = project.root / "Cargo.lock"
  lock.write(lock.read_text()? + "source = \"git+https://example.invalid/spare?rev=1234567890123456789012345678901234567890#1234567890123456789012345678901234567890\"\n")?
  let command = builds.plan_command(project, ["--workspace"])?
  let status = process.run(process.command_argv(command[0], command))?
  test.ok(status.ok, "unused git patch is not loaded")?
  manifest.write(manifest.read_text()?.replace("rev = \"1234567890123456789012345678901234567890\"", with: "rev = \"7654321\""))?
  plan_refuses(project)?
}
