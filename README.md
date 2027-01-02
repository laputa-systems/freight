# Freight

Freight builds the fleet's Rust projects without running Cargo. It is written in XSH.

Projects keep their `Cargo.toml` and `Cargo.lock`. Freight plans the compiler runs, [Buildlib](https://github.com/laputa-systems/buildlib) executes them, and [Forge](https://github.com/laputa-systems/forge) or rustc with LLVM compiles. [Kache](https://github.com/joshuarli/kache) caches the results.

**State:** an experiment. It plans and builds Forge's tool, Kache and XSH correctly without Cargo, and builds XSH as fast as Cargo with Kache does. Kache's CI builds its Linux release binaries with Freight. Cargo remains the build tool for the rest of the fleet. `freight test` builds a workspace's tests and runs them as nextest does, and the [roadmap](docs/roadmap.md#tests-replacing-cargo-test-and-nextest) says what is left before it replaces `cargo test` and nextest. The [roadmap](docs/roadmap.md) also has the measurements and the next steps.

## Observe a build

Pass `--report-units` before the Cargo arguments to `src/freight.xsh`. After
a successful build the driver prints one JSON object with `version = 1` and
three lists of Freight task IDs in plan order. `compiled` names compiler
commands launched, including compilation of build scripts. `scripts` names
build scripts executed. `reused` names the remaining units accepted by
Buildlib without launching a task this time. A wrapper can itself serve a
cache hit, so these counts cannot establish backend execution or cache hits.

Use a separate diagnostic run from the same restored inputs for each timed
run. Count both invocations when building two packages in sequence. A missing
report, a failing command or a plan alone supplies no measurement.

## Run the tests

From a workspace's root, `path/to/freight/freight test` builds the tests and runs each in a process of its own. It prints a summary and the failures. Settings come from the workspace's `.config/nextest.toml`. This command runs on Linux only for now, because the XSH that Freight pins for macOS lacks `fs.open_file` with `create`.

| Argument | Effect |
| --- | --- |
| `-p PKG`, `--workspace`, `--lib`, `--bins`, `--tests`, `--test NAME`, `--bin NAME` | builds and runs these only |
| `NAME` | runs tests whose name contains it |
| `-E FILTER` | runs what a [nextest filter](https://nexte.st/docs/filtersets/) of `package()`, `binary()` and `test()` takes; with several `-E`, what any of them takes |
| `--failed` | runs what has failed and not passed since, also in a cancelled run. It leaves out tests that a run did not get to. |
| `--affected`, `--base REV` | builds and runs the test programs that the changes since the work tree left `REV` can reach, by default `origin/HEAD`. Without a selection of packages it looks at the whole workspace. |
| `--doc` | tests the examples in the documentation of the libraries instead, as `cargo test --doc` does |
| `--run-ignored only`, `--run-ignored all` | runs ignored tests |
| `--partition slice:2/3` | runs the second of three shards |
| `--release`, `--cargo-profile NAME` | builds with a profile of `Cargo.toml` other than `test` |
| `-Z build-std=CRATES`, `-Z build-std-features=FEATURES` | builds the standard library too, as Cargo does. It needs `--target`. |
| `--profile NAME`, `--retries N`, `--test-threads N`, `--no-fail-fast`, `--failure-output WHEN` | as in nextest |
| `--memory-mib TOTAL --job-memory-mib RESERVATION` | reserve this many MiB per job across compilation and testing |
| `--stress N` | runs the selection N times |
| `--list`, `--no-run` | lists the tests, or only builds them and prints the programs |
| `--format json` | prints one JSON object for each test and one for the summary |
| `--project DIR`, `--toolchain DIR`, `--target-dir DIR`, `--wrapper PROGRAM`, `--build-jobs N` | instead of the current directory, `rustc`'s toolchain, `target`, no compiler wrapper and one job for each processor |

The features, `--target` and `--offline` are the build's. The exit status is 0 when every test passed, 100 when one failed, 4 when there was none to run, 2 when an argument, a filter or a setting is refused, and 3 when the build or the run itself failed.

Tests start while other programs are still being compiled. A unit test waits for its own program, and an integration test also for every binary of the build. Tests and compilers share `--build-jobs` slots until the build ends. The `--test-threads` limit applies to test processes during and after the build. The summary's time then includes the build. A test failure that ends the run also stops the build. With `--list`, `--partition` or `--stress` the whole build comes first.

For a shared memory budget, pass both memory options as positive integers. For example, `--memory-mib 8192 --job-memory-mib 2048` allows at most four jobs at once, even with eight build jobs and eight test threads. Freight rounds the slot count down and rejects a budget smaller than one reservation. Choose a reservation large enough for a linker or test process and leave room for Freight itself. Reservations limit concurrency. Use a process group limit such as `agent-admit` for a hard memory ceiling.

`--affected` counts uncommitted files and files that git does not know. A change to a package reaches every program that is compiled from it. It also reaches programs of packages whose sources contain a path to the changed file, look for their files above their own directory, or name a binary that the change reaches. A change to a manifest, `Cargo.lock`, a toolchain file, Cargo's or nextest's configuration, or a file outside every package reaches everything. A test that puts together the name of another package's file or binary from parts can be missed, so run everything before a release.

`--doc` builds the libraries and has the toolchain's rustdoc test one after another. Each example is a test in the same report. A run stops after the first library with a failure, unless `--no-fail-fast` is given. `NAME`, `--list`, `--affected`, `--run-ignored` and `--test-threads` work as above. A `NAME` cannot contain a space. The arguments that select test programs, `-E`, `--failed`, `--partition`, `--stress`, `--retries` and `--no-run` are refused, and nextest's filter, time limits and JUnit file do not apply. The exit status is 0 when there are no examples.

A run starts with the tests that failed last time, the quickest first, then those of programs that changed since, then those that took longest. To run in nextest's order, delete `TARGET/.freight/test-run`.

A failure names the exit status or signal, quotes the end of the output, and gives a command that runs just that test again. For an example in documentation, the command runs all examples of the same item. The full output stays in `TARGET/.freight/test-run/output` until the next run.

When a test ends or reaches its time limit, Freight kills the test's process group. When the run ends or is cancelled, it kills everything else that the tests started, on Linux also a process in a session of its own. A cancelled run then dies by the signal that it got. Until then a build of the same target directory waits, so that it cannot replace a program that is about to run. A test that starts Freight on that directory gets an error. The [differences from nextest](docs/differences.md#tests) are listed.

## Build the tests

Pass `--tests` to `src/freight.xsh` to do what `cargo test --no-run` does. It
prints the path of each test program and writes `TARGET/.freight/tests.json`:
a list with the `package`, `kind`, `target`, `command`, `cwd` and `env` of each.
To run one as Cargo would, start `command` in `cwd` with `env` added to the
current environment. The list leaves out doctests, which `freight test --doc` runs.

Freight leaves `CARGO` unset. If a test reads it with `env!("CARGO")`, as
Kache's do, set `CARGO` yourself to the Cargo that the test should start. Then also set
`RUSTUP_HOME`, `CARGO_HOME` and `RUSTUP_TOOLCHAIN` when you run the test, as
rustup's `cargo` does. Without them, a test that changes `HOME` finds no
toolchain, and that Cargo may pick the rustc of another one.

## License

[Apache-2.0](LICENSE).
