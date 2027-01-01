# Accepted differences from Cargo

`src/compare.xsh` compares every rustc and build-script run of a Cargo build with Freight's: arguments, environment and working directory. It reports any difference that is not listed here. The reference is the Cargo of the captured toolchain.

## Environment

| Variable | Cargo | Freight | Why it is accepted |
| --- | --- | --- | --- |
| `CARGO` | path of the Cargo in use | unset | It names an executable that a Freight build must not reach. A build script or crate that reads it fails visibly. A `CARGO` that the caller sets is passed on, which tests that start Cargo themselves need. |
| `CARGO_MAKEFLAGS` | jobserver of the build, as two descriptors | jobserver of the build, as a FIFO | Each build has its own. Tasks and compiler threads share the tokens in both. |
| `SSL_CERT_DIR`, `SSL_CERT_FILE` | set by Cargo's bundled OpenSSL | inherited | Cargo sets them in its own process as a side effect. |
| `SHLVL` | inherited | one higher | Freight starts through a shell bootstrap. |
| `CARGO_MANIFEST_DIR`, `CARGO_MANIFEST_PATH` of a locked package | `~/.cargo/registry/src/INDEX/NAME-VERSION` | `CACHE/SHA256/NAME-VERSION` | Only when Freight plans; see [package directories](#package-directories). |

The comparison also skips variables that exist only because the two recordings are started differently: `PWD`, `XSH_MODULE_PATH`, `CARGO_TARGET_DIR`, `CARGO_BUILD_RUSTC_WRAPPER`, `CARGO_BUILD_JOBS`, and `RUSTC` where a compile inherits it.

## Arguments

| Argument | Difference | Why it is accepted |
| --- | --- | --- |
| `-C metadata`, `-C extra-filename` and unit directories | other hash values | They only have to be unique and stable. Freight uses one hash of its own for both. The comparison replaces each hash with the name of its unit, so a reference to the wrong unit is still reported. |
| `-L dependency=` | other order between neighbouring entries | rustc finds a crate in them by its hash, not by position. |

## Package directories

Freight's planner unpacks a locked package to `CACHE/SHA256/NAME-VERSION`, where Cargo uses `~/.cargo/registry/src/INDEX/NAME-VERSION`. The directory is in the source path that rustc gets, in the working directory and in the variables above. rustc writes it into `.rmeta`, `.rlib` and dep-info files, and a panic message or debug information can carry it into a linked file.

With `-Z build-std`, the crates that the standard library uses are read from the `vendor` directory of the toolchain's `rust-src`. Cargo takes its own copies from `~/.cargo/registry`.

Nothing else differs. Shown with Crabc for x86-64 musl, release, 26 units:

- With the one directory replaced by the other, the planned document equals the one read from Cargo, and all 26 runs equal Cargo's.
- Two Freight builds, one from each document, wrote 689 files each. With `--remap-path-prefix` for both directories, the only files that differ are the lists of source paths: rustc's `.d` files and Freight's `depfile` and `stamp`. All libraries and shared objects have the same bytes. Without the option 75 files differ.

## Behaviour

- A build that fails, or that TERM, INT or HUP ends, first stops every program it started; one that ignores the signal is killed after a moment. Two things stay: what an earlier task that succeeded had left running, and a program in a session of its own. Kache's engine is one, and it also outlives a build that succeeds. Under `agent-admit` such an engine keeps the build's memory reserved, so start it before the build. After KILL, which Freight cannot see, the running compilers finish and helpers that wait on a FIFO stay; the next build is still correct.
- A build with nothing to do prints no warnings from earlier compiles. Cargo repeats them.
- `src/freight.xsh` plans and builds. It keeps the plan and makes it again when one of these has changed: a manifest of a local package, `Cargo.lock`, a configuration file in any place where Cargo looks for one, a file that makes a target or a readme by its name, a directory that a member pattern can match, the arguments, the toolchain and its channel manifest, Freight itself, or `CARGO_HOME`, `CARGO_INCREMENTAL`, `RUSTFLAGS`, `CARGO_ENCODED_RUSTFLAGS`, the [variables for targets](#variables-for-targets), the two variables for feature unification, `CI`, `TF_BUILD`, `LD_LIBRARY_PATH`, `RUSTC_BOOTSTRAP`, `RUST_TARGET_PATH` or a variable that the configuration sets under `[env]`. Files are compared by size, inode and time of last change, which no program can set back. Of an unpacked locked package only the presence is checked, as Cargo does.
- `src/build.xsh` builds from a capture of Cargo's unit graph. It stops when a captured manifest, lockfile, configuration file or toolchain has changed, and does not notice a new target that Cargo would discover by its file name.
- `src/plan.xsh` writes the same document as `src/capture.xsh` without Cargo. The planner takes only `--release`, `--profile`, `--workspace`, `-p` with the name of a member, `--lib`, `--bins`, `--bin`, `--offline`, `--locked`, `--target`, `-Z build-std`, `-Z build-std-features` and the feature arguments, for tests also `--tests`, `--test` and `--doc`, and starts from a workspace's root. Compiler flags after `--` go to the one selected target and to nothing it depends on, as with `cargo rustc`; with more than one target they are an error. A `Cargo.lock` that does not fit the manifests is always an error, as with Cargo's `--locked`, and so is a locked package that nothing needs. It fetches every locked package, also those of other platforms, which Cargo leaves out: which ones a target and its features need is known only after their manifests have been read. TERM, INT or HUP during this leaves no half-unpacked package; KILL can. Cargo's settings are read from its configuration files; a variable such as `CARGO_PROFILE_RELEASE_LTO` is an error. The exceptions are the [variables for targets](#variables-for-targets), `RUSTFLAGS`, `CARGO_ENCODED_RUSTFLAGS`, and `CARGO_RESOLVER_FEATURE_UNIFICATION` with the `CARGO_UNSTABLE_FEATURE_UNIFICATION` that Cargo needs beside it; unification in a configuration file is an error. `src/build.xsh` refuses the two variables for flags, because a capture already has its flags.
- Manganese at `d44c345` enables Cargo's unstable `profile-rustflags` and sets `-Zon-broken-pipe=inherit` for `asm-headless-fetch` in both dev and release. Freight refuses the workspace's `cargo-features` field before planning; without that field it refuses `rustflags` in the package profile override. Capturing Cargo's graph refuses the `rustflags` field in the affected unit's profile too. In a matching fixture, pinned Cargo passes the flag to that package's compiles and not to its dependencies in both profiles. Freight records flags per host or target, so supporting this requires per-unit profile flags and Cargo's inheritance, override and precedence rules, including their effects on compiler runs, build scripts and artifact identities. The refusal avoids dropping the flag.
- `freight test` leaves out doctests, as nextest does, and `freight test --doc` runs only these. Flags for rustdoc, in the environment or in the configuration, are an error with `--doc`. Freight reads rustdoc's results as JSON, so an example's name lacks Cargo's note of how it is tested, such as `- compile fail`. Cargo warns about a library that rustdoc cannot test, such as a `staticlib`, and Freight does not. Benchmarks are not planned.
- The configuration's `target` tables apply by triple and by `cfg(...)`. Compiler flags that change which conditions hold are an error, and so is a `runner` given by a relative path.
- `-Z build-std` needs `--target`, as in Cargo, and the toolchain's `rust-src`. With it `--doc` is an error.
- `cargo:rustc-link-arg-tests` and `-examples` are accepted from a package that has no such target. Cargo makes that an error.
- Cargo's own rules change between nightlies. The planner reads Cargo's commit from the toolchain's `lib/rustlib/multirust-channel-manifest.toml`, which rustup writes, and follows `c07ac2c4d` (nightly-2026-11-09) and `ede6cefea` (nightly-2026-11-13). Another commit, or a toolchain without that file, is an error.
- A package can come from crates.io, a registry with a sparse index, a git repository, a directory, or an entry of `[patch.crates-io]` that names one of the last three. A patch of anything else, a registry without a sparse index, and a branch or tag whose name needs escaping in a URL are errors that name it. Buildlib fetches only from crates.io, the fleet's registry, and the https, ssh or file URL of a git repository.
- Git packages are checked out in Freight's cache at the commits that `Cargo.lock` names, with their submodules. Freight checks the commit ID when it checks a commit out and not again. Cargo keeps its own checkouts, so the paths in panic messages and debug information differ, as they do for packages from a registry.
- A crate type that the target cannot have, such as `cdylib` for musl with `crt-static`, is left out, as in Cargo, but without Cargo's warning. A library with no other crate type is an error.
- Freight does not compile incrementally. A plan with such units, as Cargo's dev profile asks for unless it says `incremental = false`, can be read and compared, but building it is an error that names the package.
- Freight's compiles do not reuse Kache entries that Cargo's compiles stored, or the reverse, because the `-C metadata` values differ.

## Variables for targets

Freight reads these of Cargo's variables, with the effect that they have there:

- `CARGO_BUILD_TARGET`
- `CARGO_TARGET_<TRIPLE>_LINKER`, `_RUNNER` and `_RUSTFLAGS`. An empty linker or runner is an error.
- `CARGO_HOST_LINKER`, only together with the three that make Cargo use it: `CARGO_UNSTABLE_TARGET_APPLIES_TO_HOST=true`, `CARGO_TARGET_APPLIES_TO_HOST=false` and `CARGO_UNSTABLE_HOST_CONFIG=true`. Buildlib's `crabc_cargo.xsh` sets all four. They need a build with `--target`.

## Tests

`freight test` finds the tests that cargo-nextest 0.9.146 finds, under the same names, and starts each the same way. These things differ:

- A passing test prints no line. The summary has another layout.
- It starts tests while other programs are still being compiled, so a failure can end the run before everything is built. When a compile fails, tests of finished programs may have run already, and the exit status is 3.
- A unit test does not wait for the binaries of its package. One that looks for them in the target directory without a dependency can miss them in a first build.
- It starts tests in an order that depends on earlier runs, not in the order of their names. `--list` and the shards keep nextest's order.
- It kills what a test leaves behind. Nextest reports such a test as leaky only when it holds the output open, and lets the processes run.
- `--partition` takes `slice:` only, and `-E` takes `package()`, `binary()`, `test()`, `all()` and `none()` with `=`, `~` and `/regex/`. Another filter, a glob, or an unknown setting in the profile in use or in `default` is an error that names it. A filter whose `package()` or `binary()` matches nothing is an error too. Freight looks only at the programs that the arguments build, so `-p a -E 'package(b)'` is one; for the profile's `default-filter` it looks only with `--workspace`.
- `NEXTEST` and `NEXTEST_EXECUTION_MODE` are set. The other `NEXTEST_` variables, such as the run's ID and the profile, are not. Freight does not read those that change nextest's settings, such as `NEXTEST_RETRIES`. `FREIGHT_TESTING` names the target directory.
