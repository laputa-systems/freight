use builds
use recording

const TARGET = "x86_64-unknown-linux-musl"

test plans_equal_cargo_with_the_standard_library { |ctx|
  let project = builds.fixture(ctx, "script")?
  builds.with_standard_crates(project)?
  let cases = [
    ["build-std"], ["build-std=std,panic_abort"], ["build-std=core,alloc"], ["build-std=core"], ["build-std=panic_abort"],
    ["build-std=std", "build-std-features="], ["build-std", "build-std-features=compiler-builtins-mem,optimize_for_size"],
  ]
  for case in cases {
    let options = [word for option in case for word in ["-Z", option]]
    let _ = builds.same(project, ["--workspace", "--target", TARGET, @options], options.join(" "))?
  }
  let _ = builds.same(project, ["--release", "--target", "aarch64-unknown-linux-musl", "-Zbuild-std"], "another architecture")?
}

test plans_equal_cargo_for_tests_with_the_standard_library { |ctx|
  let project = builds.fixture(ctx, "testing")?
  builds.with_standard_crates(project)?
  let arguments = ["--target", TARGET, "-Z", "build-std"]
  let _ = builds.same(project, ["--workspace", @arguments], "tests", testing: true)?
  let _ = builds.same(project, ["-p", "own-main", @arguments], "tests without a harness", testing: true)?
}

test the_standard_library_is_built_as_cargo_builds_it { |ctx|
  let project = builds.fixture(ctx, "macros")?
  builds.with_standard_crates(project)?
  let linker = project.base / "linker"
  let host_linker = project.base / "host-linker"
  for script in [linker, host_linker] {
    script.write("#!/bin/sh\nexec cc \"$@\"\n", mode: 0o755)
  }
  # Linking needs a C library for the target, and only the host's is sure to be there.
  let native = project.host
  let name = f"CARGO_TARGET_{native.upper().replace("-", with: "_")}"
  let settings: Map[Str] = {
    CARGO_BUILD_TARGET: native, [f"{name}_LINKER"]: linker.display(), [f"{name}_RUSTFLAGS"]: "--cfg set_outside -Ctarget-feature=+crt-static",
    CARGO_UNSTABLE_TARGET_APPLIES_TO_HOST: "true", CARGO_TARGET_APPLIES_TO_HOST: "false", CARGO_UNSTABLE_HOST_CONFIG: "true",
    CARGO_HOST_LINKER: host_linker.display(),
  }
  let {theirs, ours} = env (settings) {
    {
      theirs: builds.cargo(project, ["-Z", "build-std=std"])?,
      ours: builds.workspace(project, ["--release", "--workspace", "-Z", "build-std=std"])?,
    }
  }?
  test.eq([theirs.exit_code, ours.exit_code], [0, 0], "both succeed")?
  test.ok("compile std 0.0.0" in recording.units_run(ours).join("\n"), "the library was compiled")?
  builds.same_runs(project, theirs, ours, "the standard library")?
  let program = builds.target(project, "freight") / native / "release/app"
  run $program
}

test what_cannot_be_built_with_the_standard_library_is_an_error { |ctx|
  let project = builds.fixture(ctx, "script")?
  let refusals = [
    {arguments: ["-Z", "build-std"], message: "-Z build-std needs --target"},
    {arguments: ["--target", TARGET, "-Z", "build-std=nothing"], message: "build-std=nothing, which the standard library does not have"},
    {arguments: ["-Zpanic-abort-tests"], message: "the argument -Z panic-abort-tests"},
  ]
  let examples = builds.test_command(project, ["--doc", "--target", TARGET, "-Z", "build-std"])?[1..]
  let refused = run.capture --text sh @examples
  test.ok(! refused.status.ok and "--doc with -Z build-std" in refused.stderr, refused.stderr)?
  for {arguments, message} in refusals {
    let command = builds.plan_command(project, arguments)?[1..]
    let planned = run.capture --text sh @command
    test.ok(! planned.status.ok and message in planned.stderr, f"{arguments.join(" ")}: {planned.stderr}")?
  }
}
