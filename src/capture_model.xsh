##! The checked form of a captured build: Cargo's unit graph with what the graph leaves out.
use capture_source

## The version of the capture document that this Freight reads and writes.
export const CAPTURE_VERSION = 7

## One crate target of a package.
export type Target = {
  kind: List[Str],
  crate_types: List[Str],
  name: Str,
  src_path: Str,
  edition: Str,
}

## The compiler settings of a unit. `debuginfo` and `strip` are `none` or the value rustc takes.
export type Profile = {
  name: Str,
  opt_level: Str,
  lto: Str,
  codegen_backend: Str,
  codegen_units: Int,
  debuginfo: Str,
  split_debuginfo: Str,
  debug_assertions: Bool,
  overflow_checks: Bool,
  rpath: Bool,
  incremental: Bool,
  panic: Str,
  strip: Str,
}

## An edge to the unit at `index`.
export type Dependency = {index: Int, extern_crate_name: Str, noprelude: Bool, nounused: Bool}

## One compiler run or build-script run. An empty `platform` means the host.
export type BuildUnit = {
  package: Str,
  target: Target,
  profile: Profile,
  platform: Str,
  mode: Str,
  features: List[Str],
  dependencies: List[Dependency],
}

## What a unit needs to know about its package. `env` holds the `CARGO_PKG_*` values. `own_main` lists the targets, such as `lib` or `test NAME`, whose tests have a `main` of their own, and is empty for a package that is not local.
export type Package = {
  name: Str,
  root: Str,
  manifest_path: Str,
  local: Bool,
  links: Str,
  features: List[Str],
  lints: List[Str],
  env: Map[Str],
  has_lib: Bool,
  has_build_script: Bool,
  bins: List[Str],
  own_main: List[Str],
}

## A `[env]` entry of Cargo's configuration.
export type ConfigEnv = {value: Str, force: Bool}

## A captured build. `release` says that the profile starts at Cargo's release profile. `root_flags` is what `cargo rustc` gives only the unit it was asked for. `impossible` lists the crate types of its units that a target cannot produce and the compiler leaves out. `runners` holds the commands that Cargo's configuration puts before a program that it runs, by target.
export type Capture = {
  version: Int,
  sources: List[capture_source.Source],
  toolchain: Str,
  rustc_version: Str,
  host: Str,
  requested_target: Str,
  workspace_root: Str,
  linkers: Map[Str],
  runners: Map[List[Str]],
  host_rustflags: List[Str],
  target_rustflags: List[Str],
  impossible: Map[List[Str]],
  release: Bool,
  root_flags: List[Str],
  split_debuginfo: Map[List[Str]],
  cfgs: Map[List[Str]],
  libdirs: Map[Str],
  config_env: Map[ConfigEnv],
  packages: Map[Package],
  units: List[BuildUnit],
  roots: List[Int],
}
