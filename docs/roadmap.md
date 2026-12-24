# Roadmap

## Status

**Freight continues, as performance work on the replay engine** (owner, 2026-12-24). Freight builds Forge's tool, Kache and XSH correctly without Cargo, but a cold XSH build is 35% slower than Cargo's, and the limit is 5%. The owner reads that [result](#phase-0-result) as a first version that is not fast enough, not as a reason to stop. The gates stay as they are, and phase 1 starts only when they pass. The order of work is in [Closing the gap](#closing-the-gap). No part of it has started.

Phase 0 took over the build-graph experiment that Forge's [research plan](https://github.com/laputa-systems/forge/blob/main/docs/rust-stack-research.md) describes as lane C. The later phases are a direction, not approved work.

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

**Going on to phase 1** needs a correct XSH build, a cold and a one-edit build no more than 5% slower than Cargo with Kache, and a nothing-to-do build that takes no longer than Cargo's.

## Phase 0 result

Measured on 2026-12-23 on a shared 32-thread x86-64 musl host with nightly-2026-11-09, four jobs, and an empty Kache store of its own for each build. The host's load was between 10 and 40, so compare instruction counts first, then CPU time, then wall time. The cold and one-edit builds used a Buildlib that starts the longest chain of dependents first. That order is not in Buildlib: a C build does not measurably gain from it ([#165](https://github.com/laputa-systems/buildlib/pull/165), closed).

| Gate | Result |
| --- | --- |
| Fixtures | Pass. |
| Builds without Cargo | Pass for Forge's tool, Kache and XSH. No `cargo` is among the started programs. |
| Same commands and environment | Pass: 78, 126 and 265 compared runs without a difference outside the [accepted list](differences.md). |
| The projects' own tests | Pass for Kache (123 command-line tests) and XSH (6406 native tests; one other fails with Cargo's build too). Not run for Forge. |
| Rebuilds what Cargo rebuilds; interrupted builds | Pass on the fixtures. |
| Nothing to do, XSH | Pass: 0.07 to 0.08 s against Cargo's 0.09 s, both about 0.8 G instructions. |
| One edit, Kache | Measured, no limit set: 6% and 16% slower than Cargo. |
| Cold build at most 5% slower, XSH | **Fail: 35% slower**, 1112 s against 821 s. |

Kache's cold builds do not decide the last gate. In the two pairs with the final code Freight took 134 and 143 s and Cargo 138 and 226 s, and the same build varied by more than the limit from one run to the next.

### Where the time goes

Planning is not the obstacle, and the compilers do the same work: 14.75 T instructions against 14.73 T. Freight and Cargo finish the `xsh` library at about the same time. The gap arises in the four large binaries after it.

| Cold XSH build | Wall s | User s | System s |
| --- | ---: | ---: | ---: |
| Cargo | 821 | 2749 | 194 |
| Cargo without pipelining | 905 | 2990 | 231 |
| Freight | 1112 | 3386 | 367 |
| *Later pair:* Cargo without pipelining | 945 | 2972 | 227 |
| *Later pair:* Freight with token handover (prototype) | 1047 | 3312 | 267 |

- **Pipelining: 84 s of the 291 s.** Cargo starts a crate when the metadata of its dependencies exists. Turning that off makes Cargo 10% slower.
- **Tokens and scheduling: part of the other 207 s.** All compilers share one pool of job tokens. When a task ends, Freight returns its token to the pool, and a compiler that is already running takes it. A binary that was ready at 276 s started at 454 s. Cargo gives the token to the next ready crate first. A [prototype](https://github.com/laputa-systems/freight/tree/prototype/token-handover) that does the same starts that binary at once and is 102 s (11%) slower than Cargo without pipelining, instead of 207 s (23%).
- **Unexplained: the 102 s that remain.** They are CPU time: 12% more seconds for the same instructions, with as many cores busy as in Cargo's build. Host load was higher during Freight's builds in both rounds, which fits, but no quiet run has confirmed it.

Each figure is one run. Freight with the token handover was not measured against Cargo with pipelining. Combining the two rounds gives an estimate of about 22% slower.

Before the shared token pool, every rustc started up to 32 threads and one compile spent 162 to 183 s in the kernel. The pool brought that to 3 s.

One line added to a source file of Kache, one run each:

| Edited file | Compiles | Cargo s | Cargo without pipelining s | Freight s | Instructions, Cargo and Freight |
| --- | ---: | ---: | ---: | ---: | ---: |
| `src/cli.rs` | 2 crates | 91 | 93 | 96 | 1.084 T, 1.084 T |
| `crates/kache-core/src/time.rs` | all that depend on it | 119 | 118 | 138 | 1.615 T, 1.615 T |

Both tools compiled the same crates. Host load was 15 at the end of the second Cargo build and 23 at the end of Freight's.

### What pipelining needs

Buildlib's `run_tasks` treats a task as one step: its dependents start when its command has ended. Pipelining needs a task with an *early output*, the `.rmeta` file, that releases some dependents while the command still runs.

- **Two kinds of dependency.** A library that only needs metadata depends on the early output. A program, a procedural macro or anything else that links depends on the whole task. Freight already knows which one applies, because it passes either the `.rmeta` or the `.rlib`.
- **A second event.** The scheduler must wait for "a task has ended" and "an early output is ready" together. `process.wait_ready` accepts only processes. A small helper process per early output would work with today's XSH; waiting on a descriptor beside the processes would need an XSH change.
- **Reading messages early.** rustc announces the metadata in its message stream. Freight's launcher reads that stream when the compiler has ended, and would have to read it while it runs.
- **Slots and tokens.** The producer keeps its slot and its token until it ends.
- **Stamps.** An early output is never stamped by itself. The stamp of a dependent is held back until its producer has succeeded, because a dependent of a failed producer must run again.
- **A failure after the early output.** The build fails as today: running peers are cancelled. The producer and every dependent that started early stay without a stamp and run again next time.
- **Size.** An estimate: 80 to 120 lines in `c_build.xsh` with tests for each rule above, and about 50 lines in Freight.

Pipelining alone does not reach the 5% limit on these figures. It also needs the token handover, and the unexplained CPU time must turn out to be host load. The prototype branch holds the handover as a patch for Buildlib.

## Closing the gap

The baseline is `main`, which holds the whole replay engine. In this order, except that the benchmark and the scheduler work can run side by side:

1. **Measure again under control.** Run Cargo, Cargo without pipelining, Freight, and Freight with the token handover on a quiet host. Use the same commit, toolchain, job count and memory limit, and an empty Kache store for each build. Take turns between the four and do at least three rounds; one round takes about 65 minutes at the times above. Record when each unit was ready, started and ended, how many tokens were in use, CPU cycles, instructions, and memory and I/O stalls. This settles the 102 s that are unexplained: the instructions match, so either the cycles do too and the clock or the host made the difference, or something in Freight's process setup costs cycles.
2. **Token handover** (FRT-5), in Buildlib, starting from the prototype branch. Token counts stay exact when a task fails or the build is interrupted, and rustc and C compilers still share the pool.
3. **Pipelining** (FRT-1). Buildlib owns the early output as a general kind of dependency. Freight owns what it means for rustc.
4. **Safe stamps and stopping the compilers** (FRT-2, FRT-3).
5. **Order of tasks and memory**, once there are traces from step 1. Weigh each unit by the time it took in an earlier build instead of by the number of units that wait for it, and compare that with Cargo's order. Limit what runs together by memory only if the traces show pressure.
6. **Repeated configuration probes and build-script reuse**, last. Reuse needs confined scripts and its own decision.

One lane owns Buildlib's `run_tasks` at a time, and the C builds that use it keep their results and speed. Use the fixtures and made-up task graphs while changing the scheduler, Kache to check a change, and XSH to decide. No second executor, no other cache, no distributed builds, and no dependency resolution yet. Waiting for XSH's native compilation is not a plan here, because planning time is not the obstacle.

| Build, compared with Cargo | Needed for phase 1 | Aim after that |
| --- | ---: | ---: |
| Cold | at most 1.05 | 0.90 |
| One edit | at most 1.05 | 0.80 |
| Nothing to do | at most 1.00 | 0.50 |

The aims are goals and not forecasts. The limit for one edit is new: phase 0 only measured it, at 1.06 and 1.16.

## After phase 0: confined build scripts

Stuff's roadmap approved a [test of confined build actions](https://github.com/laputa-systems/stuff/blob/main/docs/roadmap.md#confined-build-actions-test), with Freight's build scripts as the first user. **It passes** (2026-12-24). The option is in Buildlib's `feat/confined-tasks` branch, and Freight's declarations are in [`test/confined-scripts`](https://github.com/laputa-systems/freight/tree/test/confined-scripts).

- All 24 build scripts of XSH run confined in a whole cold build, and their output files are the same bytes as without confinement.
- A script needs its package, its dependencies' results, the toolchain, `/usr`, `/bin` and `/lib`, three files in `/etc`, `/dev/urandom`, and write access to its unit directory, the token pool, the directory for environment records, the temporary directory and `/dev/null`.
- It adds about 10 ms to a script, which is not measurable in a whole build.
- The declarations are wide: every script gets the same system directories. It was tested without Kache as the compiler wrapper; with it, a script that starts rustc would also need Kache's store.

## Later phases

1. **Planning.** Read manifests and the lockfile and produce the same unit graph as Cargo, features included, for every fleet workspace.
2. **Resolution.** Write and update the lockfile.
3. **Adoption.** `build`, `test` and `clippy` for one repository at a time, with its Cargo path removed.
4. **Self-hosting.** XSH built by Freight on a released XSH.
