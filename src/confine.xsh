##! What a build script may reach when it runs confined: its package, what its dependencies left for it, the toolchain, the system's compilers and its own unit directory.
use c_build as make
use launch_model as launch

## What the declared paths depend on besides the task.
export type Host = {xsh: Path, launcher: Path, toolchain: Path, pool: Path, temporary: Path}

const SYSTEM = [
  "/bin", "/lib", "/lib64", "/usr", "/etc/clang23", "/etc/os-release", "/etc/ld-musl-x86_64.path", "/dev/urandom",
]

proc present(files: List[Str]) [fs] -> List[Path] {
  [Path(file) for file in files if Path(file).exists() ?? false]
}

proc access(task: make.MakeTask, spec: launch.ScriptSpec, program: Path, host: Host) [fs, error] -> Result[make.TaskAccess, Error] {
  let results = [Path(entry.result) for entry in spec.metadata].extend([Path(file) for file in spec.plugins])
  make.TaskAccess(
    read: [
      host.xsh, host.launcher.parent(), host.toolchain, task.cwd, program.parent(),
      @[file.parent().parent() for file in results], @present(SYSTEM),
    ],
    write: [Path(spec.env_file).parent(), host.pool, host.temporary, p"/dev/null"],
  )
}

## The confinement of every build script in `tasks`. Compiles stay unconfined.
export proc scripts(tasks: List[make.MakeTask], host: Host, runner: Path) [fs, error] -> Result[make.Confinement, Error] {
  var confined: Map[make.TaskAccess] = {}
  for task in tasks {
    let words = make.argv_text(task.argv)?
    let document = json.decode(words[3])?
    continue unless document.require(launch.TaskHead)?.kind == "script"

    let spec = document.require(launch.ScriptSpec)?
    Path(spec.env_file).parent().mkdir(parents: true)?
    confined[task.name] = access(task, spec, Path(words[4]), host)?
  }
  make.Confinement(xsh: host.xsh, runner:, tasks: confined)
}
