use builds

test relative_configuration_follows_value_source { |ctx|
  let project = builds.fixture(ctx, "plain")?
  let home = project.base / "cargo-home"
  home.mkdir()
  (home / "config.toml").write("""[env]
FRT_HOME = { value = "home-state", relative = true }
""")
  let upper = project.base / ".cargo"
  upper.mkdir()
  (upper / "config.toml").write("""[env]
FRT_OUTER = { value = "from-outer", relative = true }
FRT_MERGED = { value = "old", relative = true, force = true }
""")
  let config = project.root / ".cargo/config.toml"
  config.write(config.read_text()? + """
[env]
FRT_LOCAL = { value = ".work/tmp/state", relative = true }
FRT_MERGED = { value = "new" }
FRT_ABSOLUTE = { value = "/usr/bin", relative = true }
""")
  env ({CARGO_HOME: home.display()}) {
    for args in [["--release"], ["--workspace"]] {
      let captured = builds.same(project, args, "relative env")?
      assert captured.config_env.get("FRT_OUTER")?.value == (project.base / "from-outer").display()
      assert captured.config_env.get("FRT_LOCAL")?.value == (project.root / ".work/tmp/state").display()
      assert captured.config_env.get("FRT_MERGED")?.value == (project.root / "new").display()
      assert captured.config_env.get("FRT_MERGED")?.force
      assert captured.config_env.get("FRT_ABSOLUTE")?.value == "/usr/bin"
      assert captured.config_env.get("FRT_HOME")?.value == (project.base / "home-state").display()
    }
    config.write(config.read_text()?.replace("relative = true", with: "relative = \"yes\""))
    let capture = builds.capture_command(project, ["--release"])?
    let plan = builds.plan_command(project, ["--release"])?
    let cargo_refused = run.capture --text env @capture
    let native_refused = run.capture --text env @plan
    assert ! cargo_refused.status.ok
    assert ! native_refused.status.ok
  }
}

test relative_environment_reaches_both_build_paths { |ctx|
  let project = builds.fixture(ctx, "plain")?
  let home = project.base / "cargo-home"
  home.mkdir()
  (home / "config.toml").write("""[env]
FRT_HOME = { value = "home-state", relative = true }
""")
  let parent = project.base / ".cargo"
  parent.mkdir()
  (parent / "config.toml").write("""[env]
FRT_PARENT = { value = "parent/../state", relative = true }
FRT_MERGED = { value = "old", relative = true, force = true }
""")
  let config = project.root / ".cargo/config.toml"
  config.write(config.read_text()? + """
[env]
FRT_MERGED = { value = "new" }
FREIGHT_FIXTURE_AMBIENT = { value = "local", relative = true }
FRT_FORCE = { value = "forced", relative = true, force = true }
""")
  (project.root / "src/main.rs").write("""fn main() {
    println!("{}|{}|{}|{}|{}", env!("FRT_PARENT"), env!("FRT_MERGED"), env!("FREIGHT_FIXTURE_AMBIENT"), env!("FRT_FORCE"), env!("FRT_HOME"));
  }
""")
  env ({CARGO_HOME: home.display(), FREIGHT_FIXTURE_AMBIENT: "ambient-keep"}) {
    for forced in [false, true] {
      if forced {
        config.write(config.read_text()?.replace("value = \"local\", relative = true", with: "value = \"local\", relative = true, force = true"))
        builds.target(project, "cargo").remove()
        builds.target(project, "freight").remove()
      }
      let cargo = builds.cargo(project, [])?
      assert cargo.exit_code == 0
      let cargo_bin = builds.target(project, "cargo") / "release/plain"
      let expected = run.text $cargo_bin
      let kept = if forced { f"{project.root}/local" } else { "ambient-keep" }
      assert expected.trim() == f"{project.base}/parent/../state|{project.root}/new|{kept}|{project.root}/forced|{project.base}/home-state"
      builds.capture(project, [])
      let replay = builds.freight(project)?
      assert replay.exit_code == 0
      let freight_bin = builds.target(project, "freight") / "release/plain"
      let replay_output = run.text $freight_bin
      assert replay_output == expected
      builds.target(project, "freight").remove()
      let native = builds.workspace(project, ["--release"])?
      assert native.exit_code == 0
      let native_output = run.text $freight_bin
      assert native_output == expected
    }
  }?
}
