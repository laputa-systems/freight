# Accepted differences from Cargo

`src/compare.xsh` compares every rustc and build-script run of a Cargo build with Freight's: arguments, environment and working directory. It reports any difference that is not listed here. The reference is the Cargo of the captured toolchain.

## Environment

| Variable | Cargo | Freight | Why it is accepted |
| --- | --- | --- | --- |
| `CARGO` | path of the Cargo in use | unset | It names an executable that a Freight build must not reach. A build script or crate that reads it fails visibly. |
| `CARGO_MAKEFLAGS` | jobserver of the build, as two descriptors | jobserver of the build, as a FIFO | Each build has its own. Tasks and compiler threads share the tokens in both. |
| `SSL_CERT_DIR`, `SSL_CERT_FILE` | set by Cargo's bundled OpenSSL | inherited | Cargo sets them in its own process as a side effect. |
| `SHLVL` | inherited | one higher | Freight starts through a shell bootstrap. |

| `CARGO_MANIFEST_DIR`, `CARGO_MANIFEST_PATH` of a locked package | `~/.cargo/registry/src/INDEX/NAME-VERSION` | `CACHE/SHA256/NAME-VERSION` | Only with `src/plan.xsh`; see [package directories](#package-directories). |

The comparison also skips variables that exist only because the two recordings are started differently: `PWD`, `XSH_MODULE_PATH`, `CARGO_TARGET_DIR`, `CARGO_BUILD_RUSTC_WRAPPER`, `CARGO_BUILD_JOBS`, and `RUSTC` where a compile inherits it.

## Arguments

| Argument | Difference | Why it is accepted |
| --- | --- | --- |
| `-C metadata`, `-C extra-filename` and unit directories | other hash values | They only have to be unique and stable. Freight uses one hash of its own for both. The comparison replaces each hash with the name of its unit, so a reference to the wrong unit is still reported. |
| `-L dependency=` | other order between neighbouring entries | rustc finds a crate in them by its hash, not by position. |

## Package directories

`src/plan.xsh` unpacks a locked package to `CACHE/SHA256/NAME-VERSION`, where Cargo uses `~/.cargo/registry/src/INDEX/NAME-VERSION`. The directory is in the source path that rustc gets, in the working directory and in the variables above. rustc writes it into `.rmeta`, `.rlib` and dep-info files, and a panic message or debug information can carry it into a linked file.

Nothing else differs. Shown with Crabc for x86-64 musl, release, 26 units:

- With the one directory replaced by the other, the planned document equals the one read from Cargo, and all 26 runs equal Cargo's.
- Two Freight builds, one from each document, wrote 689 files each. With `--remap-path-prefix` for both directories, the only files that differ are the lists of source paths: rustc's `.d` files and Freight's `depfile` and `stamp`. All libraries and shared objects have the same bytes. Without the option 75 files differ.

## Behaviour

- A build that fails, or that TERM, INT or HUP ends, first stops every program it started; one that ignores the signal is killed after a moment. Two things stay: what an earlier task that succeeded had left running, and a program in a session of its own. Kache's engine is one, and it also outlives a build that succeeds. Under `agent-admit` such an engine keeps the build's memory reserved, so start it before the build. After KILL, which Freight cannot see, the running compilers finish and helpers that wait on a FIFO stay; the next build is still correct.
- A build with nothing to do prints no warnings from earlier compiles. Cargo repeats them.
- A manifest, configuration or toolchain change needs a new capture. Freight stops when a captured manifest, lockfile, configuration file or toolchain has changed. It does not notice a new target that Cargo would discover by its file name.
- `src/plan.xsh` writes the same document as `src/capture.xsh` without Cargo. It takes only `--release`, `--workspace`, `--offline`, `--target` and the feature arguments, and starts from a workspace's root. A `Cargo.lock` that does not fit the manifests is an error, as with Cargo's `--locked`, and so is a locked package that nothing needs. It fetches every locked package, also those of other platforms, which Cargo leaves out. Cargo's settings are read from its configuration files; a variable such as `CARGO_PROFILE_RELEASE_LTO` is an error.
- Freight's compiles do not reuse Kache entries that Cargo's compiles stored, or the reverse, because the `-C metadata` values differ.
