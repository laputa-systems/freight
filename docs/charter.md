# Freight Charter

**Make Cargo unnecessary in our fleet. Don't rebuild Cargo.**

Freight owns one thing: turning a Rust workspace's manifests and lockfile into the exact compiler runs that build it. The rest of the stack already has owners.

| Concern | Owner |
| --- | --- |
| Which units to compile, with which features, for host or target | Freight |
| Running the graph: order, parallelism, declared inputs and outputs, downloads, toolchains | Buildlib |
| Compiling a unit | rustc with Forge or LLVM |
| Reusing a compiled unit | Kache |
| How much work a host runs at once | `agent-admit` |

- **Follow Cargo's meaning.** The same manifest and lockfile give the same units, features and build-script results. Cargo is the reference in tests. It never runs as a silent fallback: Freight either builds a project itself or refuses and says why.
- **Add no second engine.** No scheduler, cache, downloader, daemon or build language here. A general gap is fixed in Buildlib, Kache or XSH.
- **Serve named projects.** Support what the fleet's workspaces use. Cargo's full command line, publishing and other people's projects are not goals.
- **Earn each step.** The work continues only while real fleet builds show that it removes Cargo from a job without making it slower or less correct.

This serves the [Fleet Creed](https://github.com/laputa-systems/stuff/blob/main/docs/charter.md) and the [north star](https://github.com/laputa-systems/stuff/blob/main/docs/north-star.md).
