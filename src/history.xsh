##! Remembers which tests each program has and how long each test took. Nothing in it says that a test may be skipped.

## A test as its program lists it.
export type Case = {name: Str, ignored: Bool}

## What a program answered when asked for its tests. `state` stands for the program file and everything it could read from its command and environment.
export type Listing = {state: Str, cases: List[Case]}

## The remembered listings by a program's id, and the last time that each test took in nanoseconds, by its name in reports.
export type History = {listings: Map[Listing], times: Map[Int]}

type ListingRow = {program: Str, state: Str, cases: Str}
type TimeRow = {test: Str, nanoseconds: Int}

const STEPS = [
  [
    "CREATE TABLE listing (program TEXT PRIMARY KEY, state TEXT NOT NULL, cases TEXT NOT NULL) WITHOUT ROWID",
    "CREATE TABLE time (test TEXT PRIMARY KEY, nanoseconds INTEGER NOT NULL) WITHOUT ROWID",
  ],
]

const NOTHING: History = {listings: {}, times: {}}

proc read(file: Path) -> Result[History, Error] {
  with db = sqlite.open(file, mode: .ReadOnly)? {
    sqlite.migrate(db, STEPS)?
    var listings: Map[Listing] = {}
    for {program, state, cases} in sqlite.rows(db, "SELECT program, state, cases FROM listing")?.require(List[ListingRow])? {
      listings[program] = Listing(state:, cases: json.decode(cases)?.require(List[Case])?)
    }
    let times = sqlite.rows(db, "SELECT test, nanoseconds FROM time")?.require(List[TimeRow])?
    History(listings:, times: {[row.test]: row.nanoseconds for row in times})
  }
}

## What `file` remembers. A missing one remembers nothing, and a damaged one is removed.
export proc load(file: Path) -> Result[History, Error] {
  return Ok(NOTHING) when ! file.exists()?

  if let Ok(history) = read(file) {
    return Ok(history)
  }
  file.remove()?
  NOTHING
}

## Add `news` to `file`, which [`load`] has read. Losing it after a power failure only costs time, so this does not wait for the disk.
export proc store(file: Path, news: History) -> Result[Unit, Error] {
  return when news.listings.is_empty() and news.times.is_empty()

  with db = sqlite.open(file)? {
    let _ = db.execute("PRAGMA synchronous = OFF")?
    sqlite.migrate(db, STEPS)?
    db.begin()?
    for {key, value} in news.listings {
      let _ = db.execute("INSERT OR REPLACE INTO listing VALUES (?, ?, ?)", [key, value.state, json.encode(value.cases)?])?
    }
    for {key, value} in news.times {
      let _ = db.execute("INSERT OR REPLACE INTO time VALUES (?, ?)", [key, value])?
    }
    db.commit()?
  }
}
