use builds
use recording
use tests as test_programs

const RELEASE = ["--release", "--workspace"]

# Writes what a program is started with into a file, then becomes the program.
const RECORD_START = """#!/bin/sh
  { pwd; env | sort; } > "$1/$(basename "$2" | sed 's/-[0-9a-f]*$//')"
  shift
  exec "$@"
  """

test plans_equal_cargo_for_what_cargo_test_builds { |ctx|
  let project = builds.fixture(ctx, "testing")?
  let cases = [
    ["--workspace"], RELEASE, [], ["--workspace", "--features", "app/extra"], ["-p", "app", "--all-features"],
    ["-p", "helper"], ["-p", "app", "--test", "runs_app"], ["--workspace", "--lib", "--bins"], ["-p", "app", "--tests"],
    ["-p", "app", "--bin", "untested-tool"], [@RELEASE, "--target", project.host],
    ["--workspace", "--target", "aarch64-unknown-linux-musl"], ["--workspace", "--profile", "fast"],
    ["--workspace", "--profile", "checked", "--target", project.host],
  ]
  for arguments in cases {
    let _ = builds.same(project, arguments, arguments.join(" "), testing: true)?
  }
}

type Refusal = {edit: builds.Edit, arguments: List[Str], message: Str}

test what_tests_can_ask_for_and_freight_cannot_do_is_an_error { |ctx|
  let config = ".cargo/config.toml"
  let none = {name: "nothing", file: config, old: "[env]", new: "[env]"}
  let refusals: List[Refusal] = [
    {edit: {name: "two runners", file: config, old: "[env]", new: "[target.'cfg(unix)']\nrunner = \"/bin/env\"\n\n[target.'cfg(not(windows))']\nrunner = \"/bin/env\"\n\n[env]"}, arguments: [], message: "2 conditions in Cargo's configuration that give"},
    {edit: {name: "flags that decide about flags", file: config, old: "[env]", new: "[target.'cfg(not(crt))']\nrustflags = [\"--cfg\", \"crt\"]\n\n[env]"}, arguments: [], message: "that change which of them apply"},
    {edit: {name: "relative runner", file: config, old: "[env]", new: "[target.HOST]\nrunner = \"tools/run\"\n\n[env]"}, arguments: [], message: "the runner tools/run"},
    {edit: {name: "crate type of a test", file: "app/Cargo.toml", old: "harness = false", new: "harness = false\ncrate-type = [\"lib\"]"}, arguments: [], message: "the test own-loop of"},
    {edit: {name: "benchmark as a test", file: "app/Cargo.toml", old: "[dependencies]", new: "[[bench]]\nname = \"speed\"\ntest = true\n\n[dependencies]"}, arguments: [], message: "'test' in a benchmark"},
    {edit: none, arguments: ["--", "--nocapture"], message: "arguments after '--'"},
    {edit: none, arguments: ["--profile", "absent"], message: "the profile absent does not exist"},
    {edit: none, arguments: ["--profile", "debug"], message: "--profile debug"},
    {edit: none, arguments: ["--release", "--profile", "fast"], message: "two profiles: release and fast"},
    {edit: {name: "circle", file: "Cargo.toml", old: "[profile.fast]\ninherits = \"release\"", new: "[profile.fast]\ninherits = \"checked\""}, arguments: ["--profile", "fast"], message: "inherits from itself"},
    {edit: none, arguments: ["--test", "absent"], message: "which no selected package has"},
    {edit: {name: "no library", file: "own-main/Cargo.toml", old: "\n[lib]\nharness = false", new: "autolib = false\n\n[[bin]]\nname = \"own-main\"\npath = \"src/lib.rs\""}, arguments: ["-p", "own-main", "--lib"], message: "--lib, which no selected package has"},
  ]
  for refusal in refusals {
    let project = builds.fixture(ctx, "testing")?
    builds.apply(project, {...refusal.edit, new: refusal.edit.new.replace("HOST", with: project.host)})?
    let command = builds.workspace_command(project, ["--tests"], refusal.arguments)?[1..]
    let planned = run.capture --text sh @command
    let label = [refusal.edit.name, @refusal.arguments].join(" ")
    test.ok(! planned.status.ok, f"{label}: it fails")?
    test.ok(refusal.message in planned.stderr, f"{label}: {planned.stderr}")?
  }
}

test plans_for_tests_follow_edits { |ctx|
  let project = builds.fixture(ctx, "testing")?
  let edits: List[builds.Edit] = [
    {name: "dev-dependency", file: "app/Cargo.toml", old: "[dev-dependencies]\n", new: "[dev-dependencies]\nown-main = { path = \"../own-main\" }\n"},
    {name: "feature", file: "app/Cargo.toml", old: "extra = []", new: "default = [\"extra\"]\nextra = []"},
    {name: "profile", file: "Cargo.toml", old: "[profile.test]\nopt-level = 1", new: "[profile.test.package.helper]\nopt-level = \"s\"\n\n[profile.test]\nopt-level = 2"},
  ]
  var before = json.encode(builds.same(project, ["--workspace"], "before", testing: true)?.units)?
  for edit in edits {
    builds.apply(project, edit)?
    if edit.name == "dev-dependency" {
      builds.apply(project, {name: "lockfile", file: "Cargo.lock", old: " \"helper\",\n", new: " \"helper\",\n \"own-main\",\n"})?
    }
    let after = json.encode(builds.same(project, ["--workspace"], edit.name, testing: true)?.units)?
    test.ok(after != before, f"{edit.name}: another plan")?
    before = after
  }
}

# Those of the target come first, then those of the conditions that hold, by the text of their keys.
const FLAGS = """
  [build]
  rustflags = ["--cfg", "not_used"]

  [target.'cfg(unix)']
  rustflags = ["--cfg", "second"]

  [target.'cfg(not(windows))']
  rustflags = "--cfg first"

  [target.'cfg(windows)']
  rustflags = ["--cfg", "not_used"]

  [target.HOST]
  rustflags = ["--cfg", "of_the_target"]
  """

test tests_are_built_as_cargo_builds_them { |ctx|
  # Each build starts empty: a recording names a unit only when the build ran it.
  for {profile, targeted} in [{profile: "release", targeted: false}, {profile: "release", targeted: true}, {profile: "checked", targeted: false}] {
    let project = builds.fixture(ctx, "testing")?
    builds.apply(project, {
      name: "flags by condition", file: ".cargo/config.toml", old: "[env]",
      new: FLAGS.replace("HOST", with: project.host) + "\n[env]",
    })? when profile == "checked"
    let arguments = if targeted { ["--features", "app/extra", "--target", project.host] } else { [] }
    let label = f"tests {profile} {arguments.join(" ")}"
    let theirs = builds.cargo(project, arguments, testing: true, profile:)?
    let ours = builds.workspace(project, ["--profile", profile, "--workspace", @arguments], options: ["--tests"])?
    test.eq([theirs.exit_code, ours.exit_code], [0, 0], label)?
    test.eq([program for program in ours.programs.keys() if Path(program).name() == "cargo"], [], "cargo runs")?
    builds.same_runs(project, theirs, ours, label)?
  }
}

proc starts(dir: Path) -> Result[Map[List[Str]], Error] {
  {[entry.name]: entry.path.read_text()?.lines() for entry in fs.children(dir)?}
}

type Way = {edit: Str, given: Map[Str]}

test tests_run_with_what_cargo_gives_them { |ctx|
  let project = builds.fixture(ctx, "testing")?
  let record = project.base / "record.sh"
  record.write(RECORD_START)
  record.chmod(0o755)?
  let theirs = project.base / "cargo-starts"
  let ours = project.base / "freight-starts"
  theirs.mkdir()?
  ours.mkdir()?
  let config = project.root / ".cargo/config.toml"
  let settings = config.read_text()?
  let runner = f"\n[target.'cfg(all(unix, not(windows)))']\nrunner = [\"{record}\", \"{theirs}\"]\n"
  config.write(settings + runner)
  let cargo = project.toolchain / "bin/cargo"
  env ({CARGO_TARGET_DIR: builds.target(project, "cargo").display(), RUSTC: (project.toolchain / "bin/rustc").display()}) {
    cd (project.root) {
      let done = run.capture --text $cargo test --locked --offline --workspace --lib --bins --tests
      test.ok(done.status.ok, done.stderr)?
    }?
  }?

  config.write(settings + runner.replace(theirs.display(), with: ours.display()))
  let command = builds.workspace_command(project, ["--tests"], ["--workspace", "--lib", "--bins", "--tests"])?[1..]
  let built = run.capture --text sh @command
  test.ok(built.status.ok, built.stderr)?
  let list = builds.target(project, "freight") / ".freight/tests.json"
  let programs = json.read(list)?.require(List[test_programs.Executable])?
  for program in programs {
    let env = {[entry.key]: bytes.from_text(entry.value) for entry in program.env}
    let started = process.run(process.command_argv(program.command[0], program.command, cwd: Path(program.cwd), env:))?
    test.eq(started.shell_code()?, 0, f"{program.package} {program.target}")?
  }

  let expected = starts(theirs)?
  let found = starts(ours)?
  test.eq(found.keys(), expected.keys())?
  # The library app and the program app write one file.
  test.eq(programs.len(), found.len() + 1)?
  let hash = regex.compile("[0-9a-f]{16}")?
  let own = ["CARGO", "CARGO_TARGET_DIR", "RUSTC", "SHLVL", "PWD", "SSL_CERT_DIR", "SSL_CERT_FILE", "XSH_MODULE_PATH"]
  for {key, value} in expected {
    let cargo_lines = [
      hash.replace(line.replace("cargo-target", with: "freight-target"), with: "HASH") for line in value
      if line.split("=")[0] not in own
    ]
    let freight_lines = [hash.replace(line, with: "HASH") for line in found.get(key)? if line.split("=")[0] not in own]
    test.eq(freight_lines, cargo_lines, key)?
  }

  let variable = f"CARGO_TARGET_{project.host.upper().replace("-", with: "_")}_RUNNER"
  let ways: List[Way] = [
    {edit: f"\n[target.{project.host}]\nrunner = [\"{record}\", \"{ours}\"]\n", given: {}},
    {edit: "", given: {[variable]: f"{record} {ours}"}},
  ]
  for {edit, given} in ways {
    config.write(settings + edit)
    let again = env (given) { run.capture --text sh @command }
    test.ok(again.status.ok, again.stderr)?
    for program in json.read(list)?.require(List[test_programs.Executable])? {
      test.eq(program.command[0..2], [record.display(), ours.display()], f"{program.target}: {program.command.join(" ")}")?
    }
  }
}
