##! Which Cargo a toolchain has, and where the Cargos that the planner follows decide differently.
use tables

## The dependencies whose debug information keeps Cargo from stripping a unit when its profile says nothing about it.
export enum KeepsDebuginfo { Direct, Linked }

## The file in which rustup keeps what a toolchain was installed from.
export pure record(toolchain: Path) -> Path {
  toolchain / "lib/rustlib/multirust-channel-manifest.toml"
}

# The version in `[pkg.cargo]`, such as `0.102.0-nightly (c07ac2c4d 2026-11-06)`. The file has 33000 lines and this is among the first.
proc version(toolchain: Path) -> Result[Str, Error] {
  let file = record(toolchain)
  if ! file.exists()? {
    return Err(tables.unsupported(f"the toolchain {toolchain}, whose Cargo is unknown without {file}"))
  }
  var inside = false
  for line in file.lines()? {
    if inside and line.starts_with("version = ") {
      return Ok(toml.decode(line)?.require(Map[Str])?.get("version")?)
    }
    break when inside and line.starts_with("[")

    inside = line == "[pkg.cargo]"
  }
  Err(tables.PlanError.Malformed(f"no version of Cargo in {file}"))
}

## The rule of the toolchain's Cargo. One whose rules the tests do not compare with is an error that names its commit.
export proc keeps_debuginfo(toolchain: Path) -> Result[KeepsDebuginfo, Error] {
  let found = version(toolchain)?
  let commit = found.split("(")[-1].words()[0]
  match commit {
    "c07ac2c4d" => Ok(Direct)
    "ede6cefea" => Ok(Linked)
    else => Err(tables.unsupported(f"Cargo {commit}, which {toolchain} has; it follows c07ac2c4d and ede6cefea"))
  }
}
