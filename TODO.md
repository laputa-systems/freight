Prefix: FRT
Next: 6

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
