# Freight

Freight builds the fleet's Rust projects without running Cargo. It is written in XSH.

Projects keep their `Cargo.toml` and `Cargo.lock`. Freight plans the compiler runs, [Buildlib](https://github.com/laputa-systems/buildlib) executes them, and [Forge](https://github.com/laputa-systems/forge) or rustc with LLVM compiles. [Kache](https://github.com/joshuarli/kache) caches the results.

**State:** an experiment. Nothing depends on it yet, and Cargo remains the fleet's build tool. The [roadmap](docs/roadmap.md) says what is being proved and what would stop the work.

## License

[Apache-2.0](LICENSE).
