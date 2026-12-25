Prefix: FRT
Next: 8

### FRT-4 · P3 · Print compiler messages without colour codes to a file

- **Area:** output
- **Where:** `show_messages` in `src/launch.xsh`
- **Problem:** rustc renders its messages with colour codes, as Cargo asks it to. Cargo removes them when its output is not a terminal; Freight does not.
- **Recommendation:** Remove them when standard error is not a terminal.
- **Fix with:** none
- **Effort:** S
