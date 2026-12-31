##! Plans and builds a workspace without Cargo.
use replay
use tests as test_programs
use workspace_build

# A signal without a hook leaves the exit status of a failure, and HUP also leaves every running task.
on HUP [process] {
  exit 129
}

on INT [process] {
  exit 130
}

on TERM [process] {
  exit 143
}

## Do what `cargo build CARGO_ARGS` does in `project`, the root of a workspace, with the toolchain at `toolchain`, and put the results into `target_dir`. At most `jobs` tasks and compiler threads run at once. The plan is kept and made again only when something that it depends on has changed. Locked crates are unpacked into `crates`, by default in the user's cache directory. `--plan` stops before running anything. With `--tests` it does what `cargo test --no-run CARGO_ARGS` does, and `target_dir/.freight/tests.json` then says how to run each test program.
cli main(
  toolchain: Path, project: Path, target_dir: Path, jobs: Int = 4, wrapper = "", crates = "", plan = false,
  report_units = false, tests = false, ...cargo_args: List[Str],
) {
  fail "--report-units requires an executed build" when report_units and plan
  let _lock = fs.lock(replay.lock_file(target_dir)?)?
  let programs = workspace_build.carry_out(
    workspace_build.Build(toolchain:, project:, target_dir:, jobs:, wrapper:, crates:, tests:, arguments: cargo_args),
    workspace_build.Mode(plan:, report_units:, quiet: false),
  )?
  if tests and ! plan {
    test_programs.list(test_programs.executables(programs)?, workspace_build.list_file(target_dir))?
  }
}
