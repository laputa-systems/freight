use builds
use nextest

type ResultRecord = {kind: Str, id: Str?, test: Str?, outcome: Str?, attempts: Int?}
type TestRun = {code: Int, records: List[ResultRecord], stderr: Str}

const SETTINGS = """
[profile.default]
default-filter = "binary(=failing) & (test(=passes) | test(=panics))"
slow-timeout = { period = "1s", terminate-after = 2 }
fail-fast = false
failure-output = "never"
test-threads = 1
final-status-level = "pass"
retries = 0
junit.path = "results.xml"

[profile.ci]
default-filter = "binary(=passing) & test(=flaky)"
slow-timeout = "3s"
failure-output = "immediate"
test-threads = 2
retries = 1
"""

proc invoke(project: builds.Project, arguments: List[Str]) -> Result[TestRun, Error] {
  let command = builds.test_command(project, ["--format", "json", @arguments])?[1..]
  let done = run.capture --text sh @command
  let records = [json.decode(line)?.require(ResultRecord)? for line in done.stdout.lines()]
  TestRun(code: done.status.shell_code()?, records: [record for record in records if record.kind != "summary"], stderr: done.stderr)
}

pure names(done: TestRun) -> List[Str] {
  [record.test ?? "" for record in done.records] |> sort
}

test profile_settings_select_and_run_tests { |ctx|
  let project = builds.fixture(ctx, "outcomes")?
  (project.root / ".config/nextest.toml").write(SETTINGS)
  let default = nextest.profile(project.root, "default")?
  let ci = nextest.profile(project.root, "ci")?
  test.eq(default.filter, "binary(=failing) & (test(=passes) | test(=panics))")?
  test.eq([default.slow_after, default.stop_after ?? 0s], [1s, 2s])?
  test.eq([default.fail_fast, ci.fail_fast], [false, false], "ci inherits fail-fast")?
  test.eq([default.threads ?? 0, ci.threads ?? 0, default.retries, ci.retries], [1, 2, 0, 1])?
  test.eq([default.junit ?? "", ci.junit ?? ""], ["results.xml", "results.xml"], "ci inherits junit")?
  test.eq(ci.filter, "binary(=passing) & test(=flaky)")?
  test.eq([ci.slow_after, ci.stop_after ?? 0s], [3s, 0s], "ci replaces the timeout")?
  let never: nextest.FailureOutput = .Never
  let immediate: nextest.FailureOutput = .Immediate
  let pass: nextest.Level = .Pass
  test.eq(default.failure_output, never)?
  test.eq(ci.failure_output, immediate)?
  test.eq(ci.final_level, pass)?

  let listed = invoke(project, ["--list"])?
  test.eq(listed.code, 0, listed.stderr)?
  test.eq(names(listed), ["panics", "passes"], "default filter")?
  let selected = invoke(project, ["-E", "test(=passes)"])?
  test.eq(selected.code, 0, selected.stderr)?
  test.eq(names(selected), ["passes"], "argument narrows the configured filter")?
  test.eq([record.outcome ?? "" for record in selected.records], ["passed"])?
  let default_run = invoke(project, [])?
  test.eq(default_run.code, 100, default_run.stderr)?
  test.eq(names(default_run), ["panics", "passes"], "fail-fast is disabled")?
  test.eq([record.outcome ?? "" for record in default_run.records] |> sort, ["failed", "passed"])?
  let text_command = builds.test_command(project, [])?[1..]
  let text = run.capture --text sh @text_command
  test.eq(text.status.shell_code()?, 100, text.stderr)?
  test.ok("printed before the panic" not in text.stderr, "failure-output never suppresses test output")?
  test.ok("PASS [" in text.stderr and "cases::failing passes" in text.stderr, "final-status-level includes passing tests")?
  let ci_list = invoke(project, ["--profile", "ci", "--list"])?
  test.eq(ci_list.code, 0, ci_list.stderr)?
  test.eq(names(ci_list), ["flaky"], "profile overrides the default filter")?
  let mark = project.base / "flaky"
  mark.mkdir()?
  env ({FLAKY: mark.display()}) {
    let done = invoke(project, ["--profile", "ci"])?
    test.eq(done.code, 0, done.stderr)?
    test.eq(names(done), ["flaky"])?
    test.eq([record.outcome ?? "" for record in done.records], ["flaky"])?
    test.eq([record.attempts ?? 0 for record in done.records], [2], "configured retry ran")?
  }?
  let no_retry_mark = project.base / "no-retry"
  no_retry_mark.mkdir()?
  env ({FLAKY: no_retry_mark.display()}) {
    let done = invoke(project, ["--profile", "ci", "--retries", "0"])?
    test.eq(done.code, 100, done.stderr)?
    test.eq([record.outcome ?? "" for record in done.records], ["failed"])?
    test.eq([record.attempts ?? 0 for record in done.records], [1], "CLI overrides the retry setting")?
  }?

  let timeout_settings = SETTINGS.replace(
    "binary(=failing) & (test(=passes) | test(=panics))", with: "binary(=failing) & test(=outlasts_the_limit)",
  )
  (project.root / ".config/nextest.toml").write(timeout_settings)
  let stopped = invoke(project, [])?
  test.eq(stopped.code, 100, stopped.stderr)?
  test.eq(names(stopped), ["outlasts_the_limit"])?
  test.eq([record.outcome ?? "" for record in stopped.records], ["timed-out"], "configured terminate-after stops the test")?
  test.eq(builds.left_behind(project)?, [], "the timed-out test left no processes")?
}

test unsupported_profile_keys_are_refused_by_name_at_the_cli { |ctx|
  let project = builds.fixture(ctx, "outcomes")?
  for {setting, name} in [
    {setting: "leak-timeout = \"1s\"", name: "leak-timeout"},
    {setting: "slow-timeout = { period = \"1s\", grace-period = \"1s\" }", name: "grace-period"},
    {setting: "junit = { path = \"junit.xml\", store-success-output = true }", name: "store-success-output"},
  ] {
    (project.root / ".config/nextest.toml").write(f"[profile.default]\n{setting}\n")
    let refused = invoke(project, ["--list"])?
    test.eq(refused.code, 2, refused.stderr)?
    test.ok(name in refused.stderr, refused.stderr)?
    test.eq(refused.records, [], "no tests listed after refusal")?
  }
}
