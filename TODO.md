Prefix: FRT
Next: 6

### FRT-1 · P1 · Start dependents when a crate's metadata is ready

- **Area:** scheduling, Buildlib `c_build.xsh`
- **Where:** `run_tasks` in Buildlib; `src/launch.xsh` and `src/graph.xsh`
- **Problem:** Cargo starts a crate as soon as the metadata of its dependencies exists. Freight waits until the whole dependency is compiled. On XSH this costs Cargo itself 10% when it is turned off.
- **Recommendation:** If the owner decides to continue Freight, implement the [early output](docs/roadmap.md#what-pipelining-needs) in Buildlib.
- **Fix with:** none
- **Effort:** L

### FRT-5 · P1 · Give a finished task's token to the next ready one

- **Area:** scheduling, Buildlib `c_build.xsh`
- **Where:** `run_tasks` in Buildlib; `run_with_token` in `src/jobserver.xsh`
- **Problem:** The launcher returns its token to the shared pool when its command ends, and a compiler that already runs takes it. In a cold XSH build a binary that was ready at 276 s started at 454 s.
- **Recommendation:** If the owner decides to continue Freight, start from the [`prototype/token-handover`](https://github.com/laputa-systems/freight/tree/prototype/token-handover) branch. Its Buildlib patch lets `run_tasks` hold the tokens and starts the longest chain of dependents first. It made the build 11% instead of 23% slower than Cargo without pipelining. Add tests for one slot, a failing task and the token count at the end.
- **Fix with:** none
- **Effort:** M

### FRT-2 · P2 · Pin a Buildlib release with safe stamps

- **Area:** bootstrap
- **Where:** `bootstrap/`; Buildlib #163 (merged)
- **Problem:** The pinned Buildlib removes the stamps of dependents too early. After an interrupted Forge build, the next one repeated every finished unit (70 of 70 and 36 of 36); with #163 it repeated 2 of 15.
- **Recommendation:** Pin the first release that has the change and rerun the tests.
- **Fix with:** none
- **Effort:** S

### FRT-3 · P2 · Stop the running compilers when a build is terminated

- **Area:** interruption
- **Where:** `src/build.xsh`, `src/launch.xsh`
- **Problem:** TERM sent to `build.xsh` alone ends it, but the rustc processes it started run on. Ctrl-C is not affected, because it reaches the whole process group.
- **Recommendation:** Decide whether a build should end its children on TERM, and test it with a compiler that outlives the signal.
- **Fix with:** none
- **Effort:** S

### FRT-4 · P3 · Print compiler messages without colour codes to a file

- **Area:** output
- **Where:** `show_messages` in `src/launch.xsh`
- **Problem:** rustc renders its messages with colour codes, as Cargo asks it to. Cargo removes them when its output is not a terminal; Freight does not.
- **Recommendation:** Remove them when standard error is not a terminal.
- **Fix with:** none
- **Effort:** S
