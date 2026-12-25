##! The files that decide a unit graph, as they were when it was captured.

## A file or directory that decides a unit graph. `changed` is the time of its last change of any kind, which no program can set back. The numbers are 0 when it did not exist.
export type Source = {path: Str, present: Bool, changed: Int, size: Int, inode: Int}

## The present state of what is at `path`.
export proc describe(path: Path) [fs, error] -> Result[Source, Error] {
  match fs.stat(path, follow_symlinks: true) {
    Ok(stat) => Source(path: path.display(), present: true, changed: stat.ctime_ns, size: stat.size, inode: stat.ino)
    Err(failure) if failure.errno == 2 or failure.errno == 20 => Source(path: path.display(), present: false, changed: 0, size: 0, inode: 0)
    Err(failure) => Err(failure)
  }
}

## The files that are not as they were.
export proc changed(sources: List[Source]) [fs, error] -> Result[List[Str], Error] {
  [source.path for source in sources if describe(Path(source.path))? != source]
}

## Every place where Cargo looks for its configuration when it runs in `project`.
export pure config_files(project: Path, cargo_home: Path) -> List[Path] {
  var dirs = [cargo_home]
  var dir = project
  while true {
    dirs += [dir / ".cargo"]
    break when dir.parent() == dir

    dir = dir.parent()
  }
  [dir / name for dir in dirs for name in ["config.toml", "config"]]
}
