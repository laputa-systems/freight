use builds

type Listed = {id: Str?, kind: Str}

type Change = {file: Str, reached: List[Str]}

const ALL = ["alone", "base", "reader", "starter", "tool::bin/tool", "tool::runs", "user"]

proc git(project: builds.Project, arguments: List[Str]) {
  run git -C (project.root) -c user.name=test -c "user.email=test@localhost" -c commit.gpgsign=false @arguments
}

proc reached(project: builds.Project, base: Str) -> Result[List[Str], Error] {
  let command = builds.test_command(project, ["--format", "json", "--list", "--base", base])?[1..]
  let done = run.capture --text sh @command
  test.eq(done.status.shell_code()?, 0, done.stderr)?
  [json.decode(line)?.require(Listed)?.id ?? "" for line in done.stdout.lines()] |> sort
}

test a_change_selects_every_package_that_it_can_reach { |ctx|
  let project = builds.fixture(ctx, "reach")?
  git(project, ["init", "-q"])
  git(project, ["add", "-A"])
  git(project, ["commit", "-qm", "base"])
  test.eq(reached(project, "HEAD")?, [], "nothing changed")?

  let changes: List[Change] = [
    {file: "base/src/lib.rs", reached: ["base", "user"]},
    {file: "base/build.rs", reached: ["base", "user"]},
    {file: "user/src/lib.rs", reached: ["user"]},
    {file: "alone/table.txt", reached: ["alone", "reader"]},
    {file: "tool/src/main.rs", reached: ["starter", "tool::bin/tool", "tool::runs"]},
    {file: "base/new.txt", reached: ["base", "user"]},
    {file: "base/Cargo.toml", reached: ALL},
    {file: "Cargo.lock", reached: ALL},
    {file: "notes.txt", reached: ALL},
    {file: ".cargo/config.toml", reached: ALL},
    {file: ".config/nextest.toml", reached: ALL},
    {file: "base/rust-toolchain.toml", reached: ALL},
  ]
  for {file, reached: expected} in changes {
    let path = project.root / file
    path.parent().mkdir(parents: true)?
    path.write((path.read_text() ?? "") + "\n")?
    let found = reached(project, "HEAD")?
    test.eq(found, expected, f"{file}: {found.join(", ")}")?
    git(project, ["add", "-A"])
    git(project, ["commit", "-qm", file])
    test.eq(reached(project, "HEAD~1")?, expected, f"{file}, committed")?
  }

  let reader = project.root / "reader/src/lib.rs"
  reader.write("#[test]\nfn reads() {\n    std::fs::read(\"tests/data/../../../alone/table.txt\").unwrap();\n}\n")?
  git(project, ["commit", "-qam", "a path that first goes down"])
  (project.root / "alone/table.txt").write("1\n")?
  let down = reached(project, "HEAD")?
  test.eq(down, ["alone", "reader"], f"a path that first goes down: {down.join(", ")}")?

  git(project, ["mv", "alone/table.txt", "tool/table.txt"])
  reader.write("#[test]\nfn reads_nothing() {}\n")?
  test.eq(reached(project, "HEAD")?, ["alone", "reader", "starter", "tool::bin/tool", "tool::runs"], "a file that moves to another package")?

  let unknown = builds.test_command(project, ["--affected"])?[1..]
  let refused = run.capture --text sh @unknown
  test.eq(refused.status.shell_code()?, 2, refused.stderr)?
  test.ok("origin/HEAD" in refused.stderr, refused.stderr)?

  git(project, ["checkout", "-q", "--orphan", "apart"])
  git(project, ["commit", "-qm", "another history"])
  git(project, ["branch", "other"])
  git(project, ["checkout", "-q", "--orphan", "again"])
  git(project, ["commit", "-qm", "a third history"])
  let unrelated = builds.test_command(project, ["--base", "other"])?[1..]
  let without = run.capture --text sh @unrelated
  test.ok(without.status.shell_code()? == 2 and "no commit in common" in without.stderr, without.stderr)?
}

test a_run_builds_only_what_a_change_can_reach { |ctx|
  let project = builds.fixture(ctx, "reach")?
  git(project, ["init", "-q"])
  git(project, ["add", "-A"])
  git(project, ["commit", "-qm", "base"])
  (project.root / "user/new.txt").write("")?
  let command = builds.test_command(project, ["--affected", "--base", "HEAD"])?[1..]
  let done = run.capture --text sh @command
  test.eq(done.status.shell_code()?, 0, done.stderr)?
  test.ok("1 of 7 test programs" in done.stderr and "1 passed" in done.stderr, done.stderr)?
  let built = [entry.name for entry in fs.children(builds.target(project, "freight") / "debug/build", ordered: true)?]
  test.eq(built, ["base", "user"], "packages with something built")?
}
