##! The files that decide a unit graph, as they were when it was captured.

## A manifest, lockfile or Cargo configuration file. `modified` and `size` are 0 when it did not exist.
export type Source = {path: Str, present: Bool, modified: Int, size: Int}

## The present state of the file at `path`.
export proc describe(path: Path) [fs, error] -> Result[Source, Error] {
  if ! path.exists()? {
    return Source(path: path.display(), present: false, modified: 0, size: 0)
  }
  let stat = fs.stat(path, follow_symlinks: true)?
  Source(path: path.display(), present: true, modified: stat.mtime_ns, size: stat.size)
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
