##! One pool of tokens, shared by the tasks of a build and the threads their compilers start. It speaks GNU Make's FIFO protocol, which rustc reads.

error JobserverError = Closed

const EMPTY_POOL_ERRNOS = [11, 35]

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

proc take(reader: Int) [process, net, error] -> Result[Bytes, Error] {
  loop {
    let _ = unix.poll_fds([{fd: reader, events: ["readable"]}])?
    match unix.read_fd(reader, 1) {
      Ok(token) => {
        return if token.is_empty() { Err(JobserverError.Closed("the build that started this task has ended")) } else { Ok(token) }
      }
      Err(failure) => {
        if (failure.errno ?? 0) not in EMPTY_POOL_ERRNOS {
          return Err(failure)
        }
      }
    }
  }
}

## Run `command` while holding one token of the pool at `file`. The command may take more itself.
export proc run_with_token(file: Path, command: Command) [process, net, error] -> Result[Status, Error] {
  let reader = unix.open_fd(file, nonblock: true)?
  # Without a writer of its own, a task that still waits when its build is killed sees the pool close.
  let token = take(reader)?
  let writer = unix.open_fd(file, write: true, nonblock: true)?
  let status = process.run(command)
  let _ = unix.write_fd(writer, token)?
  status?
}
