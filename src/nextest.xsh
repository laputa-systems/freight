##! Reads the settings of a profile from `.config/nextest.toml`. A setting that Freight does not have is an error that names it.
use tables

## When a failure's output is shown.
export enum FailureOutput: Str { Immediate = "immediate", Final = "final", Both = "immediate-final", Never = "never" }

## The least notable result that the summary lists. Each level has those before it too.
export enum Level: Str { None = "none", Fail = "fail", Retry = "retry", Slow = "slow", Pass = "pass", Skip = "skip", All = "all" }

## How a profile runs tests. A test is slow after `slow_after`, and it is stopped after `stop_after` unless that is null. `threads` is null for one test on each CPU. `junit` is a file name in the profile's own directory.
export type Profile = {
  filter: Str,
  slow_after: Duration,
  stop_after: Duration?,
  fail_fast: Bool,
  failure_output: FailureOutput,
  final_level: Level,
  retries: Int,
  threads: Int?,
  junit: Str?,
}

const DEFAULTS = Profile(
  filter: "all()", slow_after: 60s, stop_after: null, fail_fast: true, failure_output: .Immediate, final_level: .Fail,
  retries: 0, threads: null, junit: null,
)

const UNIT = rx"([0-9]+) *([a-z]+)"

pure bad(what: Str) -> Error {
  tables.PlanError.Malformed(f"the value of {what} in .config/nextest.toml")
}

## Read a duration such as `90s` or `1m 30s`.
export pure duration(text: Str) -> Result[Duration, Error] {
  var total = 0ms
  var rest = text.trim()
  return Err(tables.PlanError.Malformed("an empty duration")) when rest == ""
  while rest != "" {
    let found = UNIT.captures(rest)
    if found.is_empty() or ! rest.starts_with(found[0]) {
      return Err(tables.PlanError.Malformed(f"the duration '{text}'"))
    }
    let count = found[1].parse_int()?
    total += if found[2] in ["ms", "msec"] {
      1ms * count
    } else if found[2] in ["s", "sec", "secs", "second", "seconds"] {
      1s * count
    } else if found[2] in ["m", "min", "mins", "minute", "minutes"] {
      1m * count
    } else if found[2] in ["h", "hr", "hour", "hours"] {
      1h * count
    } else {
      return Err(tables.PlanError.Malformed(f"the duration '{text}'"))
    }
    rest = rest[found[0].count_chars()..].trim()
  }
  total
}

pure with_table(before: Profile, table: Map[Any], name: Str) -> Result[Profile, Error] {
  var profile = before
  for {key, value} in table {
    let what = f"profile.{name}.{key}"
    match key {
      "default-filter" => { profile = {...profile, filter: tables.text(table, key)?} }
      "slow-timeout" => {
        if let Ok(period) = value.require(Str) {
          profile = {...profile, slow_after: duration(period)?, stop_after: null}
          continue
        }
        let limits = tables.table(table, key)?
        tables.only(limits, ["period", "terminate-after"], what)?
        let period = duration(tables.text(limits, "period")?)?
        let stop_after: Duration? = if "terminate-after" in limits {
          let count = limits.get("terminate-after")?.require(Int)?
          return Err(bad(f"{what}.terminate-after")) when count < 1
          period * count
        } else {
          null
        }
        profile = {...profile, slow_after: period, stop_after: stop_after}
      }
      "fail-fast" => { profile = {...profile, fail_fast: tables.flag(table, key, true)?} }
      "failure-output" => { profile = {...profile, failure_output: value.require(FailureOutput)?} }
      "final-status-level" => { profile = {...profile, final_level: value.require(Level)?} }
      "retries" => {
        let count = value.require(Int) ?? -1
        return Err(bad(what)) when count < 0
        profile = {...profile, retries: count}
      }
      "test-threads" => {
        if (value.require(Str) ?? "") == "num-cpus" {
          profile = {...profile, threads: null}
          continue
        }
        let count = value.require(Int) ?? 0
        return Err(bad(what)) when count < 1
        profile = {...profile, threads: count}
      }
      "junit" => {
        let junit = tables.table(table, key)?
        tables.only(junit, ["path"], what)?
        profile = {...profile, junit: tables.text(junit, "path")?}
      }
      else => { return Err(tables.unsupported(f"{what} in .config/nextest.toml")) }
    }
  }
  profile
}

## The settings of the profile `name` for the workspace in `root`. They start from those of the profile `default`.
export proc profile(root: Path, name: Str) -> Result[Profile, Error] {
  let file = root / ".config/nextest.toml"
  let document = if file.exists()? { toml.read(file)?.require(Map[Any])? } else { {} }
  tables.only(document, ["profile"], ".config/nextest.toml")?
  let profiles = tables.table(document, "profile")?
  if name != "default" and name not in profiles {
    return Err(tables.PlanError.Malformed(f"no profile.{name} in .config/nextest.toml"))
  }
  let settled = with_table(DEFAULTS, tables.table(profiles, "default")?, "default")?
  if name == "default" { settled } else { with_table(settled, tables.table(profiles, name)?, name)? }
}
