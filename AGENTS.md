# AGENTS.md

Read the [charter](docs/charter.md) and the [roadmap](docs/roadmap.md) before changing anything.

- Freight is written in XSH. Run `sh bootstrap/xsht guide` and read it before writing any.
- Cargo and nextest may run only in tests and capture tools, as the reference. Freight's own paths must never start them.
- An unsupported manifest feature, nextest setting, unit kind or build-script instruction is an error that names it. Never guess and never skip.
- Build scripts and procedural macros run arbitrary code from dependencies. Only build projects the fleet already builds.
- Run heavy builds through `agent-admit`.
- Open work goes in `work/tickets/` as `FRT-N` tickets; plans go in the roadmap.
