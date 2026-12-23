##! One pool of tokens, shared by the tasks of a build and the threads their compilers start. It speaks GNU Make's FIFO protocol, which rustc reads.

error JobserverError = Closed

## Make a pool of `tokens` at `file`. It lasts until the calling process ends. A former pool, which a killed compiler may have left short, is dropped.
export proc create(file: Path, tokens: Int) [fs, process, net, error] -> Result[Unit, Error] {
  file.remove()?
  fs.mkfifo(file, 0o600)?
  let _ = unix.open_fd(file, nonblock: true)?
  let writer = unix.open_fd(file, write: true, nonblock: true)?
  let _ = unix.write_fd(writer, bytes.from_text("+".repeat(tokens)?))?
}

## The variable that makes rustc, Kache and build scripts use the pool at `file`.
export pure makeflags(file: Str) -> Str {
  f"-j --jobserver-auth=fifo:{file}"
}

# A blocked `dd` waits in the kernel's queue behind earlier readers. A poll would lose every token to the compiler threads that already wait for one.
proc take(file: Path) [process, error] -> Result[Bytes, Error] {
  let token = run.bytes dd if=$file bs=1 count=1 2> /dev/null
  if token.is_empty() { Err(JobserverError.Closed("the build that started this task has ended")) } else { Ok(token) }
}

## Run `command` while holding one token of the pool at `file`. The command may take more itself.
export proc run_with_token(file: Path, command: Command) [process, net, error] -> Result[Status, Error] {
  # Without a writer of its own, a task that still waits when its build is killed sees the pool close.
  let token = take(file)?
  let _ = unix.open_fd(file, nonblock: true)?
  let writer = unix.open_fd(file, write: true, nonblock: true)?
  let status = process.run(command)
  let _ = unix.write_fd(writer, token)?
  status?
}
