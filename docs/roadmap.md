# Roadmap

## Status

**Phase 0 is finished: every gate passes** (2026-12-24). Freight builds Forge's tool, Kache and XSH correctly without Cargo, and it builds XSH as fast as Cargo with Kache does, cold and after one edit. The first version was 35% slower; [the result](#phase-0-result) says what closed the gap. [Phase 1](#phase-1-planning), planning without Cargo, started the same day with the owner's approval. What is left to make replay faster is in [Going faster](#going-faster).

Phase 0 took over the build-graph experiment that Forge's [research plan](https://github.com/laputa-systems/forge/blob/main/docs/rust-stack-research.md) describes as lane C. The owner approved a second commitment on 2026-12-30: [`freight test`](#tests-replacing-cargo-test-and-nextest) replaces `cargo test` and nextest. The [later phases](#later-phases) are a direction, not approved work.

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

Measured on 2026-12-23 and 2026-12-24 on a shared 32-thread x86-64 musl host with nightly-2026-11-09, four jobs, and a Kache store of its own for each tool.

| Gate | Result |
| --- | --- |
| Fixtures | Pass. |
| Builds without Cargo | Pass for Forge's tool, Kache and XSH. No `cargo` is among the started programs. |
| Same commands and environment | Pass: 78, 126 and 265 compared runs without a difference outside the [accepted list](differences.md). |
| The projects' own tests | Pass for Kache (123 command-line tests) and XSH (6406 native tests; one other fails with Cargo's build too). Not run for Forge. |
| Rebuilds what Cargo rebuilds; interrupted builds | Pass on the fixtures. |
| Nothing to do, XSH | Pass: 100 ms against 109 ms, the median of 60 builds each, taking turns. |
| One edit at most 5% slower, XSH | Pass: 2.2% faster in a program, level in a library that most crates need. |
| Cold build at most 5% slower, XSH | Pass: 0.5% faster on average over three rounds. |

### Freight and Cargo side by side

The host also runs other work, and the same build took 727 s in the morning and 1201 s in the afternoon. So Cargo and Freight ran at the same time, each with four jobs, 6 GB of memory and an empty Kache store, on XSH commit `ae1a8f160` (268 units). Other work used 14 to 18 cores.

| Build | Cargo s | Freight s | Freight / Cargo |
| --- | ---: | ---: | ---: |
| Cold, round 1 | 1018 | 1019 | 1.001 |
| Cold, round 2 | 1123 | 1108 | 0.987 |
| Cold, round 3 | 1201 | 1198 | 0.998 |
| One line added to `crates/xshi/src/app.rs`, 1 crate | 281 | 278 | 0.989 |
| Again | 289 | 284 | 0.983 |
| Again | 282 | 271 | 0.961 |
| One line added to `crates/xsh-net/src/lib.rs` and all that need it | 1037 | 1028 | 0.991 |
| Again | 1054 | 1057 | 1.003 |

In the cold builds both ran the same instructions, 15.02 T and 15.03 T, and their cycles differed by less than 0.6%.

### What closed the gap

The compilers did the same work from the start. Freight kept too few of them running, and that costs CPU time too: a few compilers with many threads each spend more time in the kernel than four with one thread each.

- **Token handover.** All compilers share one pool of job tokens. When a task ended, its token went back to the pool and a compiler that was already running took it, so a binary that was ready at 276 s started at 454 s. Buildlib now gives the token to the next task that can start.
- **Pipelining.** A library that only needs the metadata of its dependencies starts when that is written. Freight's launcher sees rustc's message about it and tells Buildlib, whose tasks can have such an *early output*. A task that started early is only stamped after its dependency has succeeded, so both run again if the dependency fails.
- **Longest chain first.** Of the tasks that can start, Buildlib takes the one with the most work behind it.

Before the shared token pool, every rustc started up to 32 threads and one compile spent 162 to 183 s in the kernel. The pool brought that to 3 s.

## Phase 1: planning

Approved by the owner on 2026-12-24. Read a workspace's manifests and lockfile and produce the graph that Cargo would, so that a build and a changed manifest need no Cargo.

Kache is the first production consumer after the qualification below. Advance Crabc, Forge and XSH next. Cargo remains the oracle and lockfile resolver.

Accepted for a workspace when:

1. The units, features, profiles, targets, host and target split and dependency edges are the same as in Cargo's `--unit-graph` for the same toolchain, manifests and lockfile, and stay the same after an edit to a feature, a dependency table and a profile. Tests run Cargo as the reference; the build path never starts it.
2. A manifest key, lockfile version, `cfg` or Cargo version that Freight does not know is an error that names it.
3. The locked packages are fetched and their checksums verified without Cargo. The download belongs in Buildlib, as the [charter](charter.md) says.
4. Planning and building with nothing to do takes no longer than Cargo's build with nothing to do. For XSH that leaves 9 ms, so a finished plan is kept and only checked for changed inputs.

| Workspace | State |
| --- | --- |
| Crabc | Points 1 and 2 hold: the planned document is the same as the one read from Cargo, for x86-64 and AArch64 musl, for dev and release, with all features on, and after the three edits. Point 3 holds: from an empty cache, the 43 locked packages are fetched, checked against `Cargo.lock` and unpacked by Buildlib's `crates.xsh`. Point 4 holds: 24 ms against Cargo's 92 ms with nothing to do ([measured](#a-kept-plan)). |
| Forge | Points 1 to 3 hold at `94103cd6` with the toolchain it pins, nightly-2026-11-13. Freight builds the compiler plugin and the `forge` command as Forge's own scripts do, without Cargo: see [Forge as Forge builds it](#forge-as-forge-builds-it). Point 4 is not measured. |
| Kache | Point 1 holds for release and dev, with and without `--workspace`, and after the three edits. Point 2 needed nothing new. Point 4 holds: 47 ms against 104 ms. It is the first real job: see [Kache's CI](#kaches-ci). |
| XSH | Points 1 to 3 hold for XSH's master as it is, at `ba7e3f2ce`. The plan equals Cargo's for release, dev, `--workspace`, AArch64 musl and all features on: 259 units for a release build. From an empty cache, the 288 locked packages were fetched and checked, and a cold release build ran without Cargo. Point 4 was measured [before `fz` came from a registry](#a-kept-plan): 111 ms against 165 ms. The native tests were last run on a build of `36d6927d6`: 18601 passed and 9 failed, which fail with the same messages on Cargo's build. A dev build is refused, as said below. |

`fixtures/crabc` holds Crabc's manifests at `d54ab67ab` and those of its locked packages, with empty sources, so that the test needs no network. `fixtures/xsh` holds XSH's in the same way, at `ba7e3f2ce`. `fixtures/features` covers the rules that Crabc does not use, and `fixtures/sources` every kind of place a package can come from.

A dev plan of XSH equals Cargo's but cannot be built: its own packages compile incrementally there, which Freight refuses.

### A kept plan

`src/freight.xsh` plans and builds in one process, and keeps the finished plan in `TARGET/.freight/plan`. The next build with the same arguments and variables reads it back when none of its inputs has changed; [differences](differences.md#behaviour) lists them. A plan is made whole or read back whole. A file that is damaged, or whose inputs changed while it was made, counts as no plan.

Builds with nothing to do, taking turns, 31 each, on 2026-12-25 on the shared host while it was busy. Freight ran as `xsh src/freight.xsh`, with `XSH_MODULE_PATH` set to the pinned Buildlib:

| Workspace | Cargo ms | Freight, plan kept | Freight, plan made again |
| --- | ---: | ---: | ---: |
| Crabc, 26 units | 92 | 24 | 153 |
| Kache, 114 units | 104 | 47 | 377 |
| XSH at `36d6927d6`, with `fz` as a path dependency, 259 units | 165 | 111 | 748 |

Checking XSH's kept plan and its tasks takes about 5 ms more than the check of a captured plan before.

`bootstrap/buildlib-tasks` checks the XSH runtime and Buildlib by checksum on every start. Since Buildlib's release `ef0be03` that takes 30 ms in all, against 510 ms before (`freight.xsh --help`, median of 15 each, taking turns, 2026-12-25, load 3 on 32 threads). It needs `openssl`; without it, `sha256sum` does the same check more slowly.

### XSH as it is

XSH took `fz` from a git source, which the planner refused then, until the owner chose to publish it in the fleet's registry as `laputa-fz` ([fz #83](https://github.com/laputa-systems/fz/pull/83)).

On 2026-12-25 twelve plans of the unchanged master `ba7e3f2ce` were compared with Cargo's on nightly-2026-11-09, and all were equal: release and dev, with and without `--workspace`, for x86-64 and AArch64 musl, with all features on, and for `xsht` alone. They have 256 to 296 units.

The cold release build took 1017 s with four jobs and 6 GB of memory on the busy shared host. It ran under a tracer, with no `cargo` on `PATH` and none among the started programs. This time can't be compared with Cargo's, because the two did not run side by side.

### Git sources

The planner reads git sources since 2026-12-31 (FRT-14). Publishing each such crate in the fleet's registry would have been the alternative, but at least ten repositories have git dependencies.

These workspaces were planned as they are, `--workspace` for x86-64 musl, once as a build and once as a test build with nightly-2026-11-13. All plans equalled Cargo's:

| Workspace | Units of the build | Units of the test build |
| --- | ---: | ---: |
| Stuff | 124 | 213 |
| Tinyland | 180 | 222 |
| XTTY | 71 | 84 |
| harfrust | 52 | 124 |
| xgit | 57 | 70 |
| Vanadium | 110 | 230 |

Tinyland's plans also stayed equal after an edit to a dev-dependency, to features and to a profile. FRT-17 lists what the planner still refuses in other repositories.

### The standard library

Repositories that link Crabc build the standard library with their program (`-Z build-std`), so the planner does this too since 2026-12-31 (FRT-16). It reads the library's workspace from the toolchain's `rust-src` and resolves it apart from the user's packages.

Plans equalled Cargo's for fz, srv, tm, e, jaq and fd. rage was not compared, because its crates were not on the host. fz and srv were also built through Buildlib's `crabc_cargo.xsh`, once by Cargo and once by Freight:

- The linker got the same 1,737 inputs in the same order for both builds of each program, apart from the hash in one file name.
- Each pair of programs has the same size, 388,976 bytes for fz and 881,456 for srv, and the same linkage receipt except for the program's own digest. That differs because `-C metadata` does.
- srv's 92 tests pass with `freight test -Z build-std=std`. fz's do not run, under nextest neither: its test program `foreground` has its own `main` and does not answer `--list`.

The linker that Cargo gives to the host's libraries when host and target differ was checked by hand for AArch64. No test covers it.

### Kache's CI

Since 2026-12-25 Kache's CI builds its x86_64 musl release binaries with Freight too, beside the Cargo job ([kache #344](https://github.com/joshuarli/kache/pull/344)). At first the job didn't block, and nothing used its binaries. In its first run on a hosted runner:

- the plans of `kache` and `kache-e2e` equalled Cargo's, and no `cargo` was in the container during the build;
- all 50 end-to-end fixtures passed on Freight's binaries, and so did the negative control;
- the build took 322 s from nothing. The Cargo job took 240 s, but it starts from main's cached dependencies.

Kache is the first consumer. Freight is ready to replace the Cargo job when all of this has been seen in that CI:

- Five code changes in a row are green on x86_64 and ARM64, with the end-to-end fixtures and the C/C++ oracle on Freight's binaries.
- Both jobs start from restored dependency caches, and Freight's median build over those five is no slower than Cargo's on each architecture.
- A build that is cancelled halfway leaves no process behind.
- The binaries are static and hardened like Cargo's, and the same commit built twice gives identical files.

A change that touches only documents doesn't count, and a red run that Freight caused starts the count again. Present the paired evidence for the owner's production decision as soon as all four gates pass. Choosing versions and changing the lockfile stay with Cargo.

**Keep Cargo in production.** Across five consecutive Kache trees ending at `4ecdca98`, the Freight builds, end-to-end tests and both compiler oracles passed on both architectures. Two trees used the matching PR run. With dependency caches restored, median build times for Cargo and Freight were 210 s and 241 s on x86_64 and 223 s and 235 s on ARM64. Both miss the speed gate.

For the next comparison, count actual compiler invocations after restoring each dependency cache. A successful restore says nothing about which units the build reused. Freight's completed-unit total includes reused units. Separate tracing from timing and distinguish a local edit with warm application outputs from the hosted dependency-only restore. Cancellation, hardening and reproducibility still need hosted evidence.

All five saved local x86_64 Cargo and Freight binary pairs from the dependency-restore trial showed static PIE, RELRO, immediate binding and a non-executable stack. They used the host linker. Run cancellation and reproducibility alongside the timing comparison on both hosted targets.

The hosted logs for those five trees give a partial answer. All ten Cargo jobs print the same 14 package compilation announcements, all for Kache workspace packages; `kache-core` appears twice. None announces a registry package. An announcement is a package-level message, not a count of rustc invocations. Freight's ten jobs print the number of completed graph units, not which units ran, so the logs do not establish its rebuild count or why the timings differ. Both jobs restored their respective dependency caches. The [last x86_64 Cargo job](https://github.com/joshuarli/kache/actions/runs/51954123713/job/160632967914) and [Freight job](https://github.com/joshuarli/kache/actions/runs/51954123713/job/160632967944) show the distinction.

On the shared x86_64 musl host, a separate replay of Kache `4ecdca98` with four jobs and the pinned nightly restored a dependency-only target for each tool. Both ran the same 24 named rustc invocations, including build-script helpers; neither compiled a registry crate. This local replay used the host linker and was not a hosted CI run. Freight at `f497096` has the same executable files as CI's pinned `145e346`. The trace establishes work counts, not the cause of the hosted time difference.

A separate untraced build from each restored snapshot used 390.5 s of Cargo CPU and 525.4 s of Freight CPU, with 120.5 s and 422.0 s elapsed respectively. The host became much busier during Freight's run, and one pair cannot separate contention from a tool difference. Neither run hit its 4 GiB memory limit. These numbers do not settle a local performance comparison.

**2026-12-27. Control the allocator on both sides.** On Kache `8a27a4bc`, both tools ran the same 26 named rustc invocations after a local dependency restore. Five untraced rounds on shared x86_64 musl did not reproduce a consistent Freight penalty. Preloading jemalloc reduced median paired system CPU by 87% for Cargo and 86% for Freight. All six binaries stayed byte-identical to each tool's own baseline. That makes the allocator worth controlling in comparisons. It does not explain the hosted gap. Check restored contents and actual compiler work on the hosted architectures before changing the adoption decision. Count each verified tree once, even when main reuses its PR result.

The saved logs expose another difference in that hosted comparison. Each of the ten Freight builds installed the host Rust toolchain inside its timed build step; the ten Cargo jobs installed it in an earlier step. From rustup's first sync message to its installation warning, the median was 9.56 s on x86_64 and 5.89 s on ARM64 for Freight. Kache's Makefile evaluates `rustc -vV` on the host even when `TARGET` is supplied; a traced dry run confirms that invocation before Docker. This accounts for some of the reported step-time gap, but does not prove the build times equal or qualify the switch. The locally saved Cargo and Freight dependency snapshots have the same 66 library name groups, but 62 groups differ in bytes; their deliberately different rustc metadata and package paths mean they are not identical compiled inputs. The saved traces show equal compiler invocation counts, not identical dependency bytes or hosted cache contents.

To repeat the local count, build `kache` and `kache-e2e` once with each tool in separate target directories. Copy each target, remove the workspace `release/build/kache*` directories and top-level files in `release` from the copies, and restore each copy to its original absolute target path before its run. Keep the source, locked crates, toolchain and other environment unchanged. Cargo's CI cache action removes workspace outputs; Freight's cache preparation removes those same build directories and top-level files. The following commands run from the copied Kache source, with the pinned toolchain on `PATH` and absolute `CARGO_TARGET_DIR`, `FREIGHT`, `TOOLCHAIN`, `TARGET`, `CRATES` and `TRACE` exported for the selected run. They use four jobs and the existing admission gate:

```sh
export CARGO_BUILD_JOBS=4 CARGO_BUILD_RUSTC_WRAPPER= CARGO_NET_OFFLINE=true
agent-admit --class bench --memory-max 4G -- strace -f --seccomp-bpf -e trace=execve -o "$TRACE" sh -ec 'cargo build --release -p kache; cargo build --release -p kache-e2e'
rg 'execve\("[^"]*/rustc".*--crate-name' "$TRACE" | rg -v '"___"' | wc -l
```

For Freight, replace the command after `sh -ec` with `for package in kache kache-e2e; do sh "$FREIGHT/bootstrap/buildlib-tasks" "$FREIGHT/src/freight.xsh" "$TOOLCHAIN" "$PWD" "$TARGET" --jobs 4 --crates "$CRATES" -- --release -p "$package"; done`. The count includes helper compiles and excludes target probes named `___`. Restore the snapshot again and use `/usr/bin/time -v` in place of `strace` to measure CPU without tracing overhead.

**2026-12-30. Three replays of one Kache tree show no consistent difference.** Kache's paired job builds with both tools on one runner, from restored dependencies, and times each. Three dispatched runs on `61d887ee` with Freight `c4f39a4a` gave these seconds, Cargo then Freight:

| Run | x86_64 | ARM64 |
| --- | --- | --- |
| [52658695840](https://github.com/joshuarli/kache/actions/runs/52658695840) | 248, 254 | 148, 148 |
| [52669304158](https://github.com/joshuarli/kache/actions/runs/52669304158) | 205, 204 | 231, 226 |
| [52669316549](https://github.com/joshuarli/kache/actions/runs/52669316549) | 244, 246 | 253, 261 |
| Median | 244, 246 | 231, 226 |

In every run both tools hit their exact dependency cache and ran the same 26 rustc calls and three build scripts. The binaries were static and hardened, a second Freight build gave identical files, and a build cancelled halfway left no process behind. The end-to-end fixtures and both compiler oracles passed on Freight's binaries. The spread between runners (148 to 253 s on ARM64) is far larger than the gap between the tools, so only the paired times are comparable.

These are replays of one tree, so they don't count toward the five code changes. Those must still come from Kache's ordinary work, and Cargo stays in production until then.

**2026-12-30. Five code changes pass on both architectures, and Freight's median is 3 s and 5 s slower.** These are Kache's own changes, in the order they landed, each built with Freight `c4f39a4a` beside Cargo on the same runner. Seconds are Cargo, then Freight:

| Change | Run | x86_64 | ARM64 |
| --- | --- | --- | --- |
| [#369](https://github.com/joshuarli/kache/pull/369) | [52599273315](https://github.com/joshuarli/kache/actions/runs/52599273315) | 238, 242 | 225, 231 |
| [#370](https://github.com/joshuarli/kache/pull/370) | [52609026187](https://github.com/joshuarli/kache/actions/runs/52609026187) | 257, 256 | 215, 219 |
| [#372](https://github.com/joshuarli/kache/pull/372) | [52617776630](https://github.com/joshuarli/kache/actions/runs/52617776630) | 144, 146 | 218, 223 |
| [#374](https://github.com/joshuarli/kache/pull/374) | [52625055914](https://github.com/joshuarli/kache/actions/runs/52625055914) | 232, 235 | 215, 216 |
| [#375](https://github.com/joshuarli/kache/pull/375) | [52643969241](https://github.com/joshuarli/kache/actions/runs/52643969241) | 221, 222 | 237, 232 |
| Median | | 232, 235 | 218, 223 |

The end-to-end fixtures and both compiler oracles passed on Freight's binaries in all five. The first four runs are those of the pull requests, and the last is main's. The ARM64 job of #375's pull request failed once in the measurement step, after Freight had built. Cancellation, hardening and reproducibility were shown by the replays above.

So every gate passes except speed, which misses by 1.3% on x86_64 and 2.3% on ARM64. Freight was slower in eight of the ten pairs, by 6 s at most. The job always times Cargo first, so an effect of the order would not show. The owner accepted the miss, and since 2027-01-01 Kache tests and releases the Linux binaries that Freight builds ([6a4752c5](https://github.com/joshuarli/kache/commit/6a4752c56929195286cd38f7eef551253ab03399)). The paired comparison with Cargo runs only when someone starts it.

### Forge as Forge builds it

Forge builds twice in one target directory: `rustc_codegen_forge`, a shared library that the compiler loads, and then the static `forge` command. `RUSTFLAGS` turns `crt-static` off for both, `cargo rustc --bin forge -- -C target-feature=+crt-static` turns it on for the command alone, and features are unified over the whole workspace so that both use the same dependencies. The planner takes all of this now, and it follows the rules of the Cargo in Forge's toolchain, which differ from the older one's when a profile strips debug information by itself.

On 2026-12-25, both plans equalled Cargo's, 59 and 78 units, and so did those of the whole workspace for dev, release and AArch64. From an empty crate cache and without `cargo` on `PATH`, the plugin took 218 s and the command 75 s, with four jobs and 2.5 GB of memory on the busy shared host. The command is static and the plugin is a shared library. `forge setup` and `forge doctor` accepted them, and `forge build --release --no-llvm-fallback` compiled a program that ran correctly, which is the check in Forge's `scripts/ci/musl-host.sh`. Cargo's time was not measured beside it.

Phase 1 ends when Kache's real production build job runs on Freight without Cargo and gives the same result, after the qualification above.

Not part of it: choosing versions, changing a lockfile, publishing, and keys no fleet workspace uses.

## Going faster

**2027-01-02: Freight and Cargo are level on Kache, and the order of tasks is not the next gain.**
Freight `4a1d183a` and Cargo built Kache's release binaries cold, one after the
other on the same machine, in [Kache's CI](https://github.com/joshuarli/kache/actions/runs/53283661025)
and in four alternating pairs on the shared 32-thread x86-64 host with eight jobs:

| Machine | Cargo s | Freight s |
| --- | ---: | ---: |
| Hosted, x86-64 | 255 | 254 |
| Hosted, ARM64 | 180 | 181 |
| Shared host, median of 4 | 124.1 | 124.1 |

Each hosted row is one pair, so a few seconds either way mean nothing. Weighing
each unit by the time it took in an earlier build was tried for step 2 below. In
the best case it saved 3 s of about 125 on the shared host, which is within the
spread, so it was dropped with the history file it needs. Cargo's own timings
put the longest chain of units at 94 s, so a build of Kache can only become much
faster when that chain becomes shorter.

**2027-01-02: the new launcher cuts a no-op build from 3.5 to 2.2 times Cargo.**
Most of the no-op gap was the shell launcher, not Freight. The launcher of
Buildlib `e04eea20` keeps a receipt for a verified runtime, so a warm start no
longer hashes it again. Both launchers ran the same Freight tree with separate
target directories and nothing to rebuild, 30 rounds in alternating order, on
the shared 32-thread x86-64 musl host at load average 56. Milliseconds, median
(range):

| Build | Time |
| --- | ---: |
| Cargo | 41.5 (30.5–57.5) |
| Freight, old launcher | 144.5 (104.7–207.8) |
| Freight, new launcher | 89.8 (66.9–171.5) |

The median paired ratio of new to old is 0.632. The host was busy, so compare
only within this table. Freight's own XSH program took about as long as Cargo
when started without the launcher, so the remaining gap is the launcher and the
four `dd` processes of its jobserver.

**2027-01-01: a smaller workspace exposes startup cost, not the Kache CI gap.**
On the shared 32-thread x86-64 musl host, load average ranged from 11.57 to
14.08 during the comparison. Freight `980eb742` and Cargo of
nightly-2026-11-09 built the fleet's fz `803eaf067d83371170c10b3bef96fe6fb492609b`
offline with Kache 2.0.0-rc.3, four jobs and a 4 GiB admission limit. Each
used its own target and initially empty Kache store. Stores were reset for
each cold pair; after the last cold pair each tool kept its own store and
outputs. The stores did not contain identical compiled bytes. A comment was
appended to `src/main.rs` before each edit pair. The order alternated within
pairs. Elapsed seconds, median (range):

| Build | Pairs | Cargo | Freight | Median paired difference |
| --- | ---: | ---: | ---: | ---: |
| Cold | 3 | 5.675 (5.639–5.780) | 5.758 (5.722–7.469) | +0.119 |
| One edit | 7 | 3.046 (3.017–3.178) | 3.143 (3.097–4.068) | +0.084 |
| Nothing to do | 20 | 0.0211 (0.0182–0.0242) | 0.0629 (0.0535–0.0693) | +0.0427 |

For the timed commands, `W` was a scratch directory in this worktree, `P`
was the extracted fz tree, `T` was the absolute nightly toolchain directory,
`FREIGHT` was this checkout, `CARGO_HOME` was an offline copy of the crate
registry, and `TMPDIR`, `HOME`, `XDG_CACHE_HOME` and `XDG_STATE_HOME` were
inside `W`. `PATH` began with
`$T/bin`; `CARGO_NET_OFFLINE=true`, `CARGO_BUILD_JOBS=4`,
`KACHE_HOST_CONFIG=''`, `KACHE_CONFIG=$W/no-kache-config` and
`RUSTC_WRAPPER=/home/josh/.cargo/bin/kache`. Each tool used its own
`KACHE_CACHE_DIR`, `KACHE_RUNTIME_DIR` and `KACHE_SOCKET_PATH` under `W`.
The commands below were run from `P` inside `agent-admit --class bench
--memory-max 4G`:

```sh
"$T/bin/cargo" build --release --locked --offline --target-dir "$W/tc"
sh "$FREIGHT/bootstrap/buildlib-tasks" "$FREIGHT/src/freight.xsh" \
  "$T" "$P" "$W/tf" --jobs 4 --wrapper /home/josh/.cargo/bin/kache \
  --crates "$W/crates" -- --release --locked --offline
```

A separate 30-pair no-op diagnostic alternated the bootstrap command above
with the same pinned XSH binary run directly, with `XSH_MODULE_PATH` pointing
to the verified Buildlib cache. Their medians were 64.8 ms (range 56.9–69.8)
and 20.4 ms (17.8–26.8). A separate process trace showed bootstrap running
OpenSSL on the runtime and `sha256sum` on the modules before starting XSH;
the direct run still started four `dd` processes for the jobserver. The
bootstrap also performs ownership and other checks, so the 44.4 ms difference
is the whole bootstrap path, not a measurement of hashing alone.

Direct startup was a **failed idea as a fix**: it bypasses runtime and module
integrity checks and is not equivalent to the supported command. No checks
were removed. The largest observed no-op overhead lies in
`bootstrap/buildlib-tasks`, outside this experiment's allowed write paths.
The sample does not attribute the cold or one-edit gaps to a particular
cause, establish compiler argument or environment parity for fz, or explain
Kache's hosted results. No speed improvement has been proved. Freight's
`make test` passed separately (114 tests, none skipped).

In this order:

1. **Stop the compilers with the build.** Done; [differences](differences.md#behaviour) says what can stay.
2. **Order of tasks and memory.** Weighing units by earlier times was tried and dropped, as above. Limit what runs together by memory only if traces show pressure.
3. **Repeated configuration probes and build-script reuse**, last. Reuse needs confined scripts and its own decision.

One lane owns Buildlib's `run_tasks` at a time, and the C builds that use it keep their results and speed. Use the fixtures and made-up task graphs while changing the scheduler, Kache to check a change, and XSH to decide. No second executor, no other cache, no distributed builds, and no dependency resolution yet. Waiting for XSH's native compilation is not a plan here, because planning time is not the obstacle.

| Build, compared with Cargo | Limit | Aim |
| --- | ---: | ---: |
| Cold | 1.05 | 0.90 |
| One edit | 1.05 | 0.80 |
| Nothing to do | 1.00 | 0.50 |

The aims are goals and not forecasts. A change that breaks a limit does not land. Compare the two tools side by side, as above, unless the host is quiet.

## After phase 0: confined build scripts

Stuff's roadmap approved a [test of confined build actions](https://github.com/laputa-systems/stuff/blob/main/docs/roadmap.md#confined-build-actions-test), with Freight's build scripts as the first user. **It passes** (2026-12-24). The option is in Buildlib's `feat/confined-tasks` branch, and Freight's declarations are in [`test/confined-scripts`](https://github.com/laputa-systems/freight/tree/test/confined-scripts).

- All 24 build scripts of XSH run confined in a whole cold build, and their output files are the same bytes as without confinement.
- A script needs its package, its dependencies' results, the toolchain, `/usr`, `/bin` and `/lib`, three files in `/etc`, `/dev/urandom`, and write access to its unit directory, the token pool, the directory for environment records, the temporary directory and `/dev/null`.
- It adds about 10 ms to a script, which is not measurable in a whole build.
- The declarations are wide: every script gets the same system directories. It was tested without Kache as the compiler wrapper; with it, a script that starts rustc would also need Kache's store.

## Tests: replacing `cargo test` and nextest

The owner made this a commitment on 2026-12-30: `freight test` becomes the preferred Rust test runner of the fleet, locally and in CI. It never delays [Kache's adoption](#kaches-ci). When the two compete for a lane, a host or a Buildlib change, Kache's build goes first.

The gain comes from Freight knowing both the compiler graph and the test graph. A test binary can start while others still compile, and one budget can cover both.

| Part | Owner |
| --- | --- |
| Test units, discovery, filters, order, retry policy, results and reports | Freight, in XSH |
| Process isolation, time limits, output capture, process-tree cleanup, CPU and memory admission | Buildlib or XSH's runtime |

Buildlib's part must not know about Rust, so that XSH tests, C oracles and fixtures can later run in the same graph.

### What it must do

- Run each test in its own process, in parallel over the whole workspace.
- Select and list tests by package, binary, name and ignored state, and split a run into shards.
- Retry a failed test, and report one that then passes as flaky rather than as passed.
- Stop a test at its time limit together with everything it started.
- Limit what runs together by CPU and memory, with groups for tests that must not overlap.
- Write JUnit and structured JSON, and rerun only what failed last time.
- Record how long each test took.

It reads `.config/nextest.toml` directly. A setting or filter it does not know is an error that names it. On 2026-12-30 Kache, bbtree and Turso together used:

| Kind | Used |
| --- | --- |
| Settings | `default-filter`, `slow-timeout` with `period` and `terminate-after`, `fail-fast`, `failure-output`, `test-threads`, `final-status-level`, `retries`, `junit.path` |
| Filters | `package()`, `binary()` and `test()`, with `=` and `/regex/` matches, `not`, `&` and `\|` |
| Arguments | `-E`, `--partition slice:`, `--run-ignored`, `--no-fail-fast`, `--failure-output` |

cargo-mutants and Vanadium run nextest as well; T5 lists every caller before it replaces one.

### Commands

```text
freight test                 build and run the workspace's tests
freight test -p PKG          one package
freight test --failed        what failed last time
freight test --affected      packages that a change can reach
freight test --list          the tests, without running them
freight test --no-run        build only
freight test --profile ci    settings of a nextest profile
freight test --stress 100    run the selection 100 times
freight test --format json   one bounded record for each result
```

A passing run prints a summary only. A failure gives the test, the panic location, the exit status or signal, the time taken, a bounded part of its output, the path of the full log, and a command that runs just that test again.

### Phases

Each phase works end to end on a real workspace before the next one depends on it.

| Phase | Ticket | Result | Accepted when |
| --- | --- | --- | --- |
| T0 | FRT-8 | Builds test binaries without Cargo | The test units equal those of `cargo test --no-run --unit-graph`, and each artifact is found with its package, target and environment |
| T1 | FRT-9 | Isolated runs and reports | The same tests and outcomes as pinned nextest, and no process left behind |
| T2 | FRT-10 | Remembered discovery and timings, and order from them | A warm run lists no unchanged binary again, and changing a binary or its discovery environment lists it again |
| T3 | FRT-11 | One schedule for compilers and tests | Tests start while other crates compile, within one CPU and memory budget |
| T4 | FRT-12 | Doctests, `--affected`, faster execution | Doctest outcomes equal Cargo's, and `--affected` never skips a package that a change can reach |
| T5 | FRT-13 | The fleet's test jobs on Freight | Each repository's Cargo test and nextest path is removed once its replacement passes |

**T0 on 2026-12-30:** `freight.xsh --tests` builds and lists the test programs. On nightly-2026-11-09 the planned units equal those of `cargo test --no-run --unit-graph`:

| Workspace | Compared |
| --- | --- |
| Crabc | `--workspace` (728 units), also as a release build for x86-64 musl |
| Forge | `--workspace` (281 units) and `-p forge --test targets` |
| Kache | `--workspace` (265 units) |
| XSH | `--workspace` |
| Tinyland | `--workspace` (222 units), also after an edit to a dev-dependency, features and a profile |

`fixtures/testing` keeps this in the test suite, also after an edit to a dev-dependency, a feature and a profile, and compares each compiler run and each program's working directory and environment with Cargo's. Kache's 104 test programs were built under a tracer in 110 s with six jobs and no `cargo` among the started programs.

**T1 through 2027-01-01**

These comparisons use cargo-nextest 0.9.146 on x86-64 Linux.

| Workspace | Result |
| --- | --- |
| `fixtures/outcomes` | The same outcomes. Nextest left two processes, Freight none |
| Kache | The same 5,707 tests and outcomes |
| Forge | The same 4,861 tests and outcomes. Three fail under both on that host |
| Crabc | The same 2,833 selected tests and outcomes in its pinned container. Both passed 2,634 and failed 199 |
| XSH | The same 6,404 tests and outcomes without the Graviola crates. 56 fail under both on that host |
| Tinyland | The same 774 tests and outcomes in its test container. Three fail under both there |

For Crabc `b6b31dc9`, both tools built the workspace offline in separate
`scripts/lanes/rust-check.sh` containers with the project's mold linker.
Both targeted `x86_64-unknown-linux-musl` with two build jobs and one test
thread. Five ignored tests were excluded. Compare the selected lists by
binary ID and test name, then compare the outcome of every selected case.
The image lacked runtime fixtures, including the loader and the AArch64
sysroot. Matching failures establish runner parity only.

On `fixtures/testing`, the warm filter for `text_is_the_answer` ran one test
under each runner. Freight finished 82–90 ms sooner in all eight pairs,
alternating which tool ran first. The host was busy. The paired differences
meet the added-latency target for that sample. Absolute times on an idle
machine remain unmeasured.

Kache's warm suite took a median of 214 s with Freight and 231 s with nextest over five interleaved pairs. The host was busy, so only the order of the two says something. Freight used more CPU time in each pair. A warm run of one of Kache's tests took a median of 156 ms, and 149 ms with nextest.

T2 keeps the tests of each program and the last time of each test in `TARGET/.freight/test-run/history.db`, a SQLite file. A program with rustc's test harness is asked again when its file, its command, its directory or its environment changed. A program with its own `main` is asked in every run, because it can read its tests from other files. The file counts as changed when its inode, size or times did: reading every program to compare digests would take longer than asking it. A run starts with the tests that failed last time, the quickest first, then those of changed programs, then the longest. Without a history, or with a damaged one, only the tests that failed last time come first. The rest is in nextest's order. Shards stay nextest's slices: balancing them by local times could give two machines shards that miss a test.

**T2 on 2026-12-31:** XSH's 6,404 tests ran three times with and three times without a history, in turns, with eight test threads. The programs were already built, and 58 or 59 tests fail on that host either way:

| Pair | Without | With |
| --- | --- | --- |
| 1 | 534 s | 440 s |
| 2 | 541 s | 461 s |
| 3 | 542 s | 448 s |

Most of that comes from starting the longest tests early. A simulation from recorded times gives Kache's suite only 1 to 3% with up to 16 threads. In runs that stop at the first failure, it came after 0.3 to 0.4 s with a history and after 0.5 to 9.3 s without, five times each. Running the longest of the failed tests first had made that 31 s, because it waits for a timeout.

**T3 on 2026-12-31:** `freight test` runs the build in a process of its own and starts the tests of each program when its tasks are done. Each test holds a token of the pool that the build's tasks and compiler threads share, so all of them together stay within `--build-jobs`. These measurements predate memory reservations.

Kache's workspace was built from nothing and tested three times with each tool, in turns, with eight jobs and eight test threads. Both ran the same 5,707 tests, and all passed:

| Pair | Cargo and nextest | Freight |
| --- | --- | --- |
| 1 | 221 s | 173 s |
| 2 | 201 s | 179 s |
| 3 | 213 s | 173 s |

The host was busy, so read the difference within each pair: 11 to 22% less time with Freight. Freight used 1 to 11% more CPU time in user mode. In its runs the first test started after 22 to 23 s, the last compiler ended after 150 to 159 s, and tests ran beside compilers for about 100 s.

**T3 memory admission (FRT-11).** `--memory-mib` and `--job-memory-mib` together cap the shared build and test pool and also limit discovery and execution after compilation ends. The caller chooses one reservation size for both compilers and tests. Run the entire command under a hard memory limit to contain a job that exceeds its reservation.

**Kache on 2027-01-01.** Freight `964e67db` and Cargo with nextest each built Kache `09b8597a` offline from a fresh target directory and a populated source cache on Linux x86-64. Both used the same musl nightly (2026-11-09), Git 2.56.0, four build jobs, four test threads and a container limited to four CPUs and 8 GiB. Freight reserved 2,048 MiB per slot from 8,192 MiB. Both passed the same 5,708 tests. Their inventories agreed on all 55 ignored tests.

| Cold workspace build and test | Wall | CPU | Peak memory in the container |
| --- | ---: | ---: | ---: |
| Freight | 341 s | 986 s | 3,713,531,904 bytes |
| Cargo with nextest | 386 s | 1,104 s | 3,699,118,080 bytes |

Freight ran first in this single pair on a busy host. The 45 s difference describes this trial only. An earlier pair without Git failed the same six tests on both sides.

A separate trace under the same limits passed all 419 tests in `kache-proofs` and `kache-e2e`. Relative to the start of the `rustix` compiler process, a `kache-proofs` test began at 2.754 s and exited at 2.756 s. The compiler exited at 3.527 s. The container peaked at 987,865,088 bytes.

**T4 on 2026-12-31:** `freight test --doc` runs the examples in documentation and `freight test --affected` the tests that a change can reach. Compared with `cargo test --doc --workspace` on x86-64 Linux:

| Workspace | Examples that ran |
| --- | --- |
| Crabc | 1, with the same outcome |
| Kache | 6, with the same outcomes |
| XSH | 5, with the same outcomes. One in the vendored Graviola fails under both |
| Tinyland | 2, with the same outcomes |
| Forge, Stuff | None under either |

`fixtures/examples` has the other kinds of example. `fixtures/reach` checks `--affected` after edits to source, a manifest, the lockfile, a build script and a file outside any package. Planned for real changes, it takes 75 of Kache's 104 test programs for the last twelve merges there, and 31 to 34 of XSH's 73 for changes in `xshi`. A change to `Cargo.lock` takes all of them.

Running several qualified tests in one process stays an opt-in experiment: a benchmark has to show a gain, and no phase depends on it.

### Targets

These are goals and not measurements.

| Measure | Compared with pinned Cargo and nextest | Kind |
| --- | --- | --- |
| Tests found, and how each ends | Identical | Required |
| Processes left after a run, a time limit or a cancellation | None | Required |
| Warm full suite, execution only | No slower | Required |
| Warm filtered run on a small reference workspace | Under 50 ms added | Required |
| Build and test together | 10 to 25% faster | Aim |
| Time to the first failure, when one exists | Twice as fast | Aim |

Give both sides the same compiler, linker, allocator, cache state, and CPU and memory budget, and run them in pairs. Report execution alone and build plus execution separately. Qualify on Crabc, Kache, Forge, Tinyland and XSH, and on fixtures for panics, aborts, signals, time limits, orphaned children, ignored tests, custom harnesses and flaky tests.

## Later phases

1. **Adoption.** Qualify `build` and `clippy` independently per repository; [T5](#phases) covers `test`. After Kache qualifies, advance Crabc, Forge and XSH in parallel and retire each superseded Cargo build path when its replacement passes.
2. **Resolution.** Keep Cargo as the lockfile resolver and independent oracle until the corresponding capabilities qualify.
3. **Self-hosting.** XSH built by Freight on a released XSH.
