# Freight

Freight builds the fleet's Rust projects without running Cargo. It is written in XSH.

Projects keep their `Cargo.toml` and `Cargo.lock`. Freight plans the compiler runs, [Buildlib](https://github.com/laputa-systems/buildlib) executes them, and [Forge](https://github.com/laputa-systems/forge) or rustc with LLVM compiles. [Kache](https://github.com/joshuarli/kache) caches the results.

**State:** an experiment. It builds Forge's tool, Kache and XSH correctly from a plan that Cargo makes, and builds XSH as fast as Cargo with Kache does. Making that plan without Cargo is the work in progress. Nothing depends on Freight yet, and Cargo remains the fleet's build tool. `freight test`, which will replace `cargo test` and nextest, is [in progress](docs/roadmap.md#tests-replacing-cargo-test-and-nextest): Freight builds the test programs but does not run them yet. The [roadmap](docs/roadmap.md) has the measurements and the next steps.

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

## Build the tests

Pass `--tests` to `src/freight.xsh` to do what `cargo test --no-run` does. It
prints the path of each test program and writes `TARGET/.freight/tests.json`:
a list with the `package`, `kind`, `target`, `command`, `cwd` and `env` of each.
To run one as Cargo would, start `command` in `cwd` with `env` added to the
current environment. Doctests are planned but not built.

Freight leaves `CARGO` unset. If a test reads it with `env!("CARGO")`, as
Kache's do, set `CARGO` yourself to the Cargo that the test should start. Then also set
`RUSTUP_HOME`, `CARGO_HOME` and `RUSTUP_TOOLCHAIN` when you run the test, as
rustup's `cargo` does. Without them, a test that changes `HOME` finds no
toolchain, and that Cargo may pick the rustc of another one.

## License

[Apache-2.0](LICENSE).
