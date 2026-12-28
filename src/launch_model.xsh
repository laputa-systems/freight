##! What a task tells the launcher, and what a build-script run leaves for the units that use it.

## Raised with any change to what the launcher does with an unchanged task.
export const LAUNCH_EPOCH = 2

## The commands a completed Freight task can represent.
export enum TaskKind: Str { Compile = "compile", Script = "script" }

## The fields every task has.
export type TaskHead = {kind: TaskKind, unit: Str, env_file: Str}

## A build-script result that a compile uses. `own` is set for the compile's own package.
export type ScriptUse = {result: Str, own: Bool}

## A finished file and the name it also gets in the profile directory.
export type Uplift = {from: Str, to: Str}

## What the launcher needs besides the rustc command. `depfile` is the file rustc writes; the launcher writes its own for Buildlib beside the stamp. `early_signal` is the FIFO that takes one byte when the metadata is written, or empty when nothing waits for that.
export type CompileSpec = {
  epoch: Int,
  kind: TaskKind,
  unit: Str,
  env_file: Str,
  scripts: List[ScriptUse],
  plugins: List[Str],
  target_dir: Str,
  link_for: List[Str],
  pass_libraries: Bool,
  depfile: Str,
  uplift: List[Uplift],
  early_signal: Str,
}

## A dependency's `links` name and the result that holds its metadata.
export type ScriptMetadata = {links: Str, result: Str}

## What the launcher needs besides the build script's path.
export type ScriptSpec = {
  epoch: Int,
  kind: TaskKind,
  unit: Str,
  env_file: Str,
  out_dir: Str,
  target_dir: Str,
  library_path: Str,
  metadata: List[ScriptMetadata],
  plugins: List[Str],
  local: Bool,
  bins: List[Str],
  has_cdylib: Bool,
}

## A search path a build script printed. `inside` is set when it is in the script's own `OUT_DIR`.
export type SearchPath = {path: Str, inside: Bool}

## A linker argument and the targets it is for.
export type LinkArgument = {applies: Str, value: Str}

## A name and value in the order a build script printed them.
export type Pair = {name: Str, value: Str}

## The instructions of one build-script run.
export type ScriptResult = {
  search_paths: List[SearchPath],
  libraries: List[Str],
  link_arguments: List[LinkArgument],
  cfgs: List[Str],
  check_cfgs: List[Str],
  env: List[Pair],
  metadata: List[Pair],
}

## An inherited variable that a command read, as it was when the command ran.
export type EnvInput = {name: Str, present: Bool, value: Str}
