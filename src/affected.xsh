##! Finds the test programs that a change can reach.
use graph

## The caller named no revision that this repository has.
export error AffectedError = NoBase(message: Str)

## The programs to test. `everything` says why these are all of them, or is null.
export type Affected = {programs: List[graph.TestProgram], base: Str, everything: Str?}

# What a package's sources say about files outside its directory. `anywhere` is true when they work out a path that no text shows. `words` are the last parts of the texts, which can name a binary.
type Outside = {anywhere: Bool, paths: List[Str], words: Set[Str]}

# Decide how every package is built or tested, wherever they are.
const SHARED = rx"(^|/)(Cargo\.(toml|lock)|\.cargo/.*|rust-toolchain(\.toml)?|\.config/nextest\.toml)$"
# Ways to leave a directory without writing where to.
const CLIMBS = rx"""\.(parent|ancestors)\(|"\.\."|--show-toplevel"""
const PLACES = rx"CARGO_MANIFEST_DIR|current_dir\(|--show-toplevel"

proc git(project: Path, arguments: List[Str]) -> Result[Str, Error] {
  let done = process.capture(process.command_argv("git", ["git", "-C", project.display(), @arguments]))?
  fail f"git {arguments.join(" ")}: {done.stderr.decode_lossy().trim()}" unless done.status.ok
  done.stdout.utf8()?
}

proc files(project: Path, arguments: List[Str]) -> Result[List[Str], Error] {
  [name for name in git(project, arguments)?.split("\0") if name != ""]
}

pure inside(file: Str, dir: Str) -> Bool {
  file == dir or file.starts_with(dir + "/")
}

# The innermost of these directories that has the file.
pure owner(file: Str, roots: List[Str]) -> Str? {
  var found: Str? = null
  for root in roots {
    if inside(file, root) and (found == null or root.count_chars() > found.count_chars()) {
      found = root
    }
  }
  found
}

# A path that starts with `../`, from `dir`, up to the first part that is only known when the program runs.
pure resolved(dir: Str, text: Str) -> Str {
  var parts = dir.split("/")
  for part in text.split("/") {
    continue when part in ["", "."]
    break when "{" in part or "*" in part
    parts = if part == ".." { parts[0..if parts.is_empty() { 0 } else { parts.len() - 1 }] } else { [@parts, part] }
  }
  parts.join("/")
}

proc outside(root: Str, sources: List[Str]) -> Result[Outside, Error] {
  var anywhere = false
  var paths: Set[Str] = set.from([])
  var words: Set[Str] = set.from([])
  for file in sources {
    let source = Path(file).read_bytes()?.decode_lossy()
    anywhere = anywhere or (PLACES.matches(source) and CLIMBS.matches(source))
    var here: List[Str] = []
    var last: List[Str] = []
    # Every second part is a text, or with an escaped quote the others are.
    for text in source.split("\"") {
      let parts = text.split("/")
      last += [parts[parts.len() - 1]]
      if "../" in text {
        # What comes before it can be put in when the program runs, and then it is a directory of the package.
        let up = text[text.find("../") ?? 0..]
        here += [resolved(dir, path) for dir in [root, Path(file).parent().display()] for path in [text, up]]
      }
    }
    paths = set.from([@[path for path in paths], @here])
    words = set.from([@[word for word in words], @last])
  }
  Outside(anywhere:, paths: [path for path in paths if ! inside(path, root)], words:)
}

## The programs that the changes of the work tree at `project` since it left `base` can reach, files that git does not know included. A program is reached through the packages that it is compiled from, through paths in their sources that lead out of them, and through the binaries that they name. A file that belongs to no package can reach every program.
export proc programs(project: Path, base: Str, plan: graph.Plan) -> Result[Affected, Error] {
  let top = git(project, ["rev-parse", "--show-toplevel"])?.trim()
  let fork = process.capture(process.command_argv("git", ["git", "-C", project.display(), "merge-base", base, "HEAD"]))?
  if ! fork.status.ok {
    let why = fork.stderr.decode_lossy().trim()
    return Err(AffectedError.NoBase(if why == "" { f"{base} and HEAD have no commit in common" } else { why }))
  }
  let commit = fork.stdout.utf8()?.trim()
  let changed = [
    f"{top}/{name}" for name in [
      @files(Path(top), ["diff", "--name-only", "--no-renames", "-z", commit])?,
      @files(Path(top), ["ls-files", "--others", "--exclude-standard", "-z"])?,
    ]
  ]
  let all = Affected(programs: plan.programs, base: commit, everything: null)
  return Ok({...all, programs: []}) when changed.is_empty()

  let roots = [root for root in set.from([root for {reach} in plan.programs for root in reach])]
  var touched: Set[Str] = set.from([])
  for file in changed {
    let root = owner(file, roots)
    return Ok({...all, everything: f"{file[top.count_chars() + 1..]} belongs to no package or to all"}) when root == null or SHARED.matches(file)
    touched = set.from([@[entry for entry in touched], root ?? ""])
  }

  var sources: Map[List[Str]] = {}
  for name in files(Path(top), ["ls-files", "--cached", "--others", "--exclude-standard", "-z", "--", "*.rs"])? {
    let file = f"{top}/{name}"
    if let root = owner(file, roots) {
      # A deleted file can still be in the index.
      sources[root] = [@sources.get(root) ?? [], file] when Path(file).is_file() ?? false
    }
  }
  let others = [root for root in roots if root not in touched]
  let found = others |> par-map { |root| outside(root, sources.get(root) ?? [])? }
  var hit = set.from([
    @[root for root in touched],
    @[
      others[index] for index in range(others.len())
      if found[index].anywhere or true in [inside(file, path) for file in changed for path in found[index].paths]
    ],
  ])
  # A binary that is reached can be started by one that another package starts.
  while true {
    let started = [name for {name, reach} in plan.binaries if true in [root in hit for root in reach]]
    let more = [
      others[index] for index in range(others.len())
      if others[index] not in hit and true in [name in found[index].words for name in started]
    ]
    break when more.is_empty()
    hit = set.from([@[root for root in hit], @more])
  }
  Ok({...all, programs: [program for program in plan.programs if true in [root in hit for root in program.reach]]})
}
