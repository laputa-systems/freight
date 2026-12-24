##! One pool of tokens, shared by the tasks of a build and the threads their compilers start. It speaks GNU Make's FIFO protocol, which rustc reads.

## Make an empty pool at `file`; `run_tasks` fills it. It lasts until the calling process ends. A former pool, which a killed compiler may have left short, is dropped.
export proc create(file: Path) [fs, process, net, error] -> Result[Unit, Error] {
  file.remove()?
  fs.mkfifo(file, 0o600)?
  let _ = unix.open_fd(file, nonblock: true)?
  let _ = unix.open_fd(file, write: true, nonblock: true)?
}

## The variable that makes rustc, Kache and build scripts use the pool at `file`.
export pure makeflags(file: Str) -> Str {
  f"-j --jobserver-auth=fifo:{file}"
}

