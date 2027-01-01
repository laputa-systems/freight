use builds

test stress_runs_the_selected_executable_each_round { |ctx|
  let project = builds.fixture(ctx, "outcomes")?
  builds.apply(project, builds.Edit(
    name: "count each run", file: "cases/tests/failing.rs", old: "fn passes() {}",
    new: r"""fn passes() {
    use std::io::Write;
    let mut file = std::fs::OpenOptions::new().create(true).append(true).open(std::env::var("STRESS_MARK").unwrap()).unwrap();
    writeln!(file, "run").unwrap();
}""",
  ))
  let mark = project.base / "rounds"
  env ({STRESS_MARK: mark.display()}) {
    let args = ["--test", "failing", "-E", "test(=passes)", "--test-threads", "1"]
    let command = builds.test_command(project, [@args, "--stress", "4"])?[1..]
    let human = run.capture --text sh @command
    assert human.status.shell_code()? == 0, human.stderr
    assert "4 tests: 4 passed" in human.stderr, human.stderr
    test.eq(mark.read_lines()?, ["run", "run", "run", "run"], "four actual executions")
    let machine_command = builds.test_command(project, [@args, "--stress", "3", "--format", "json"])?[1..]
    let machine = run.capture --text sh @machine_command
    assert machine.status.shell_code()? == 0, machine.stderr
    let records = [json.decode(line)?.require(builds.RecordLine)? for line in machine.stdout.lines()]
    test.eq([record.test ?? "" for record in records if record.kind == .Case], ["passes", "passes", "passes"], "three JSON results")
    for record in records {
      if record.kind == .Case { assert record.outcome == .Passed, "each stress execution passed" }
    }
    assert mark.read_lines()?.len() == 7, "seven actual executions"
  }
}

test human_failure_command_replays_when_output_is_suppressed { |ctx|
  let fixture = builds.fixture(ctx, "outcomes")?
  let quoted = fixture.base / "suite ' quoted"
  quoted.symlink(to: fixture.root)
  let project = {...fixture, root: quoted}
  let executable_path = fs.gitroot()?.display()
  let inherited_path = e"PATH"?
  env ({PATH: f"{executable_path}:{inherited_path}"}) {
    for suppress in [false, true] {
      let mode = if suppress { ["--failure-output", "never"] } else { [] }
      let command = builds.test_command(project, ["--test", "failing", "-E", "test(=panics)", @mode])?[1..]
      let failed = run.capture --text sh @command
      assert failed.status.shell_code()? == 100, failed.stderr
      let lines = [line for line in failed.stderr.lines() if line.starts_with("again:  ")]
      assert lines.len() == 1, failed.stderr
      assert "'\\''" in lines[0], "the quoted project path is shell escaped"
      if suppress {
        assert "printed before the panic" not in failed.stdout and "printed before the panic" not in failed.stderr, failed.stderr
        assert "the reason" not in failed.stdout and "the reason" not in failed.stderr, failed.stderr
      } else {
        assert "printed before the panic" in failed.stderr and "the reason" in failed.stderr, failed.stderr
      }
      let replay = lines[0][8..]
      let repeated = run.capture --text sh -c $replay
      assert repeated.status.shell_code()? == 100, repeated.stderr
      assert "panics" in repeated.stderr and "1 failed" in repeated.stderr, repeated.stderr
      assert "the reason" in repeated.stderr, repeated.stderr
    }
  }
}
