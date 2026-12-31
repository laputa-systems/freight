##! One pool of tokens, shared by the tasks of a build and the threads their compilers start. It speaks GNU Make's FIFO protocol, which rustc reads.

## Make a pool of `tokens` at `file`. It lasts until the calling process ends. A former pool, which a killed compiler may have left short, is dropped.
export proc create(file: Path, tokens: Int) [fs, process, net, error] -> Result[Unit, Error] {
  file.remove()?
  fs.mkfifo(file, 0o600)?
  let _ = unix.open_fd(file, nonblock: true)?
  let writer = unix.open_fd(file, write: true, nonblock: true)?
  let _ = unix.write_fd(writer, bytes.from_text("+".repeat(tokens)?))?
}

## Wait for a token of the pool at `file` behind everything that waits already. The process ends when it has one.
export proc request(file: Path) [process, error] -> Result[ProcessHandle, Error] {
  spawn process.command_argv("dd", ["dd", f"if={file}", "of=/dev/null", "bs=1", "count=1"], stderr: p"/dev/null")?
}

## Put `count` tokens back.
export proc give_back(file: Path, count: Int) [fs, error] -> Result[Unit, Error] {
  file.write("+".repeat(count)?)? when count > 0
}

## The variable that makes rustc, Kache and build scripts use the pool at `file`.
export pure makeflags(file: Str) -> Str {
  f"-j --jobserver-auth=fifo:{file}"
}
