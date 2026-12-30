# Freight Charter

**Make Cargo and nextest unnecessary in our fleet. Don't rebuild Cargo.**

Freight owns two things: turning a Rust workspace's manifests and lockfile into the exact compiler runs that build it, and deciding which of its tests run, in what order, and what their results mean. `freight test` becomes the fleet's test runner for Rust, on developer machines and in CI. The rest of the stack already has owners.

| Concern | Owner |
| --- | --- |
| Which units to compile, with which features, for host or target | Freight |
| Which tests exist, which to run, in what order, how often to retry, and the report | Freight |
| Running the graph: order, parallelism, declared inputs and outputs, downloads, toolchains | Buildlib |
| Running a process in isolation: time limits, output capture, stopping its whole process tree | Buildlib, or XSH's runtime |
| Compiling a unit | rustc with Forge or LLVM |
| Reusing a compiled unit | Kache |
| How much work a host runs at once | `agent-admit` |

- **Follow Cargo's meaning.** The same manifest and lockfile give the same units, features and build-script results. Cargo is the reference in tests. It never runs as a silent fallback: Freight either builds a project itself or refuses and says why. The same holds for tests: Cargo and nextest are the references for which tests exist and how each ends, and neither is needed to run them.
- **Add no second engine.** No executor, compiler cache, downloader, daemon or build language here, and no separate test-runner program. Freight supplies priorities, limits and policy; Buildlib runs compilers and tests under one budget. A general gap is fixed in Buildlib, Kache or XSH.
- **Never reuse a test's result.** Freight may remember which tests a binary has and how long each took. A test that was asked for always runs.
- **Serve named projects.** Support what the fleet's workspaces use, including their nextest settings. Cargo's or nextest's full command line, publishing and other people's projects are not goals.
- **Earn each step.** The work continues only while real fleet builds show that it removes Cargo or nextest from a job without making it slower or less correct.

This serves the [Fleet Creed](https://github.com/laputa-systems/stuff/blob/main/docs/charter.md) and the [north star](https://github.com/laputa-systems/stuff/blob/main/docs/north-star.md).
