# Freight

Freight builds the fleet's Rust projects without running Cargo. It is written in XSH.

Projects keep their `Cargo.toml` and `Cargo.lock`. Freight plans the compiler runs, [Buildlib](https://github.com/laputa-systems/buildlib) executes them, and [Forge](https://github.com/laputa-systems/forge) or rustc with LLVM compiles. [Kache](https://github.com/joshuarli/kache) caches the results.

**State:** an experiment. It builds Forge's tool, Kache and XSH correctly from a plan that Cargo makes, and builds XSH as fast as Cargo with Kache does. Making that plan without Cargo is the work in progress. Nothing depends on Freight yet, and Cargo remains the fleet's build tool. The [roadmap](docs/roadmap.md) has the measurements and the next steps.

## License

[Apache-2.0](LICENSE).
