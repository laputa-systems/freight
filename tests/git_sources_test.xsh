use builds

test packages_from_git_are_planned_and_built_as_cargo_does { |ctx|
  let project = builds.fixture(ctx, "git")?
  env (builds.repositories(project)?) {
    for arguments in [[], ["--release"], ["--release", "--target", project.host]] {
      let _ = builds.same(project, arguments, arguments.join(" "))?
      let _ = builds.same(project, arguments, f"tests {arguments.join(" ")}", testing: true)?
    }
    let theirs = builds.cargo(project, [], testing: true, profile: "release")?
    let ours = builds.workspace(project, ["--release", "--workspace"], options: ["--tests"])?
    test.eq([theirs.exit_code, ours.exit_code], [0, 0], "both builds")?
    builds.same_runs(project, theirs, ours, "tests")?
    let command = builds.test_command(project, [])?[1..]
    let tested = run.capture --text sh @command
    test.ok("1 passed" in tested.stderr, tested.stderr)?
  }
}

type Refusal = {edit: builds.Edit, message: Str}

test git_sources_that_are_not_understood_are_errors { |ctx|
  let refusals: List[Refusal] = [
    {edit: {name: "two references", file: "app/Cargo.toml", old: "tag = \"v2\"", new: "tag = \"v2\", rev = \"v2\""}, message: "tagged of "},
    {edit: {name: "path as well", file: "app/Cargo.toml", old: "tag = \"v2\"", new: "path = \"../repositories/tagged.git\""}, message: "has more than one source"},
    {edit: {name: "registry as well", file: "app/Cargo.toml", old: "tag = \"v2\"", new: "tag = \"v2\", registry = \"other\""}, message: "has more than one source"},
    {edit: {name: "reference without a repository", file: "app/Cargo.toml", old: "swapped = \"1\"", new: "swapped = { version = \"1\", rev = \"v2\" }"}, message: "has 'rev' and no 'git'"},
    {edit: {name: "escaped branch", file: "Cargo.toml", old: "branch = \"main\"", new: "branch = \"a/b\""}, message: "the branch 'a/b' of"},
    {edit: {name: "another reference", file: "Cargo.toml", old: "branch = \"main\"", new: "tag = \"v2\""}, message: "Cargo.lock is out of date"},
    {edit: {name: "a commit without the package", file: "Cargo.lock", old: "lone?branch=main#170b776ab0aa4add0f7aa755d8f35e249f12b93a", new: "lone?branch=main#c8713b2aebc3377c77f434b04a0a34660bd3b2bd"}, message: "which has 0 packages lone"},
    {edit: {name: "a commit that is not fetched", file: "Cargo.lock", old: "#170b776a", new: "#00000000"}, message: "not in the cache: https://example.com/lone 00000000"},
    {edit: {name: "a short commit", file: "Cargo.lock", old: "lone?branch=main#170b776ab0aa4add0f7aa755d8f35e249f12b93a", new: "lone?branch=main#170b776"}, message: "not a full commit id"},
  ]
  for {edit, message} in refusals {
    let project = builds.fixture(ctx, "git")?
    env (builds.repositories(project)?) {
      builds.apply(project, edit)?
      let command = builds.plan_command(project, [])?[1..]
      let planned = run.capture --text sh @command
      test.ok(! planned.status.ok, f"{edit.name}: the plan fails")?
      test.ok(message in planned.stderr, f"{edit.name}: {planned.stderr}")?
    }
  }
}
