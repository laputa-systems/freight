# Roadmap

## Status

**Phase 0 is approved and in progress** (owner, 2026-12-23). It takes over the build-graph experiment that Forge's [research plan](https://github.com/laputa-systems/forge/blob/main/docs/rust-stack-research.md) describes as lane C. The later phases are a direction, not approved work.

## Facts it starts from

Measured on 2026-12-23 with `cargo build --release --workspace --locked --offline --unit-graph` on nightly-2026-11-09, x86-64 musl:

| Workspace | Units | Packages | Build scripts run | Packages compiled more than once |
| --- | ---: | ---: | ---: | ---: |
| Crabc | 26 | 22 | 2 | 0 |
| Forge | 82 | 54 | 14 | 1 |
| Kache | 126 | 85 | 17 | 4 |
| Tinyland | 128 | 93 | 16 | 3 |
| XSH | 265 | 211 | 24 | 6 |

- Buildlib's `c_build.xsh` already has a task with declared inputs and outputs, a compiler dependency file and a command stamp, and it runs a graph of them. rustc writes the same kind of dependency file.
- Forge and Kache already remove most repeated compilation, so Freight is not expected to make cold builds much faster.
- Forge once rejected scheduling from Cargo's unit graph, because staying compatible would mean reimplementing Cargo. Freight accepts that cost only for the projects the fleet has.
- Freight runs on the XSH interpreter. Its planning time counts, above all for a build with nothing to do.

## Phase 0: replay

Take Cargo's unit graph as input and run it without Cargo.

Accepted when:

1. Fixtures pass for a plain binary, a workspace, a build script that sets cfg, environment and link flags and generates source, a procedural macro, one package built twice with different features, and a host and target split.
2. Crabc or Forge, then Kache, then XSH's release binary build with no `cargo` executable reachable, shown by a trace of started programs.
3. For each unit the rustc arguments and the environment that the crate can read match Cargo's, apart from a short written list of accepted differences. The built programs pass their project's own tests.
4. Editing a source file, a build-script input, a feature, a compiler flag or the toolchain rebuilds what Cargo rebuilds, and an interrupted build leaves nothing that is later taken as complete.
5. Cold, one-edit and nothing-to-do builds are measured against Cargo with Kache, on the same commit and store state.

**Stop or go.** Go on to phase 1 when XSH builds correctly, a cold build is no more than 5% slower than Cargo with Kache, and a nothing-to-do build takes no longer than Cargo's or has a measured way to get there. Otherwise record why and stop, or wait for XSH's native compilation if planning time is the only obstacle.

## After phase 0: confined build scripts

Once phase 0 has reported, Stuff's roadmap has an approved [test of confined build actions](https://github.com/laputa-systems/stuff/blob/main/docs/roadmap.md#confined-build-actions-test). Freight's build scripts are its first user. The option belongs to Buildlib; Freight only declares what each script reads and writes.

## Later phases

1. **Planning.** Read manifests and the lockfile and produce the same unit graph as Cargo, features included, for every fleet workspace.
2. **Resolution.** Write and update the lockfile.
3. **Adoption.** `build`, `test` and `clippy` for one repository at a time, with its Cargo path removed.
4. **Self-hosting.** XSH built by Freight on a released XSH.
