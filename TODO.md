Prefix: FRT
Next: 8

### FRT-4 · P3 · Print compiler messages without colour codes to a file

- **Area:** output
- **Where:** `show_messages` in `src/launch.xsh`
- **Problem:** rustc renders its messages with colour codes, as Cargo asks it to. Cargo removes them when its output is not a terminal; Freight does not.
- **Recommendation:** Remove them when standard error is not a terminal.
- **Fix with:** none
- **Effort:** S

### FRT-6 · P2 · Plan by the rules of the toolchain's own Cargo

- **Area:** planning
- **Where:** `src/planner.xsh`, the automatic `strip` in `src/units.xsh`
- **Problem:** The planner follows the Cargo of nightly-2026-11-09 and takes any toolchain. The Cargo of nightly-2026-11-13, which Forge pins, decides differently when a profile strips debug information by itself: it looks through all dependencies and leaves out those for the host. A plan for that toolchain has another `strip` than Cargo's and nothing reports it.
- **Recommendation:** Read Cargo's commit from the toolchain, support the commits that the tests compare with, and make any other an error that names it.
- **Fix with:** none
- **Effort:** M
