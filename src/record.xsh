##! Runs a build under strace and writes every program it starts, with argv, environment and working directory for compiler and build-script runs.
use recording

## Run `command` in `cwd` and write its recording to `out`. The exit status is the command's.
cli main(out: Path, cwd: Path, ...command: List[Str]) {
  let found = recording.record(Path(out.display() + ".strace"), cwd, command)?
  out.write_atomic(json.encode(found)? + "\n")
  exit found.exit_code
}
