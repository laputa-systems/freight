##! Writes the build that Cargo would do as a capture document, without starting Cargo.
use capture_document
use planner

on HUP [process] {
  exit 129
}

on INT [process] {
  exit 130
}

on TERM [process] {
  exit 143
}

## Plan the build that `cargo build CARGO_ARGS` does in `project`, the root of a workspace, with the toolchain at `toolchain`, and write it to `out`. The locked crates that `cache` does not have yet are downloaded into it, unless CARGO_ARGS has `--offline`. With `--tests` it is what `cargo test --no-run CARGO_ARGS` does.
cli main(toolchain: Path, project: Path, cache: Path, out: Path, tests = false, ...cargo_args: List[Str]) {
  let {options, offline} = planner.arguments(cargo_args, tests)?
  let made = planner.plan(planner.request(toolchain, project, cache, options)?, offline)?
  capture_document.save(made.capture, out)?
}
