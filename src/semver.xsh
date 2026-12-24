##! Versions and version requirements as Cargo reads them.
use tables

type Written = {numbers: List[Str], pre: Str}

type Version = {major: Int, minor: Int, patch: Int, pre: Str}

# A part that the requirement leaves out is -1.
type Comparator = {op: Str, major: Int, minor: Int, patch: Int, pre: Str}

const ABSENT = -1
const OPERATORS = [">=", "<=", ">", "<", "=", "~", "^"]

pure malformed(text: Str) -> Error {
  tables.PlanError.Malformed(f"'{text}' is not a version")
}

pure padded(number: Int) -> Result[Str, Error] {
  let digits = f"{number}"
  "0".repeat(20 - digits.byte_len())? + digits
}

# Text that sorts as the pre-release does: numbers before words, fewer parts before more, and a release after all.
pure pre_key(pre: Str) -> Result[Str, Error] {
  if pre == "" {
    return Ok("~")
  }
  let parts = [
    if rx"^[0-9]+$".matches(part) { "0" + padded(part as Int)? } else { "1" + part }
    for part in pre.split(".")
  ]
  parts.join("\t")
}

pure split_version(text: Str) -> Written {
  let cut = text.split("+")[0].split("-")
  {numbers: cut[0].split("."), pre: cut[1..].join("-")}
}

pure parse(text: Str) -> Result[Version, Error] {
  let {numbers, pre} = split_version(text)
  if numbers.len() != 3 {
    return Err(malformed(text))
  }
  Version(major: numbers[0] as Int, minor: numbers[1] as Int, patch: numbers[2] as Int, pre:)
}

## Text that sorts as the versions do.
export pure sort_key(text: Str) -> Result[Str, Error] {
  let version = parse(text)?
  let build = text.split("+")[1..].join("+")
  [padded(version.major)?, padded(version.minor)?, padded(version.patch)?, pre_key(version.pre)?, build].join("\t")
}

pure part(numbers: List[Str], index: Int) -> Result[Int, Error] {
  if index >= numbers.len() or numbers[index] in ["*", "x", "X"] { ABSENT } else { numbers[index] as Int }
}

pure comparator(text: Str) -> Result[Comparator, Error] {
  var op = ""
  for candidate in OPERATORS {
    if text.starts_with(candidate) {
      op = candidate
      break
    }
  }
  let {numbers, pre} = split_version(text.byte_slice(op.byte_len()).trim())
  if op == "" {
    op = if true in [number in ["*", "x", "X"] for number in numbers] { "=" } else { "^" }
  }
  Comparator(op:, major: part(numbers, 0)?, minor: part(numbers, 1)?, patch: part(numbers, 2)?, pre:)
}

pure equal(version: Version, to: Comparator) -> Bool {
  if to.major == ABSENT {
    return true
  }
  version.major == to.major and (to.minor == ABSENT or version.minor == to.minor) and
    (to.patch == ABSENT or (version.patch == to.patch and version.pre == to.pre))
}

pure above(version: Version, than: Comparator) -> Result[Bool, Error] {
  if version.major != than.major {
    return Ok(version.major > than.major)
  }
  if than.minor == ABSENT {
    return Ok(false)
  }
  if version.minor != than.minor {
    return Ok(version.minor > than.minor)
  }
  if than.patch == ABSENT {
    return Ok(false)
  }
  if version.patch != than.patch {
    return Ok(version.patch > than.patch)
  }
  pre_key(version.pre)? > pre_key(than.pre)?
}

pure below(version: Version, than: Comparator) -> Result[Bool, Error] {
  ! equal(version, than) and ! above(version, than)? and
    (version.major < than.major or (than.minor != ABSENT and (version.minor < than.minor or than.patch != ABSENT)))
}

pure compatible(version: Version, to: Comparator) -> Result[Bool, Error] {
  let fixed = if to.op == "~" {
    version.major == to.major and (to.minor == ABSENT or version.minor == to.minor)
  } else if to.major > 0 or to.minor == ABSENT {
    version.major == to.major
  } else if to.minor > 0 or to.patch == ABSENT {
    version.major == to.major and version.minor == to.minor
  } else {
    version.major == to.major and version.minor == to.minor and version.patch == to.patch
  }
  fixed and (equal(version, to) or above(version, to)?)
}

pure satisfies(version: Version, wanted: Comparator) -> Result[Bool, Error] {
  if wanted.major == ABSENT {
    return Ok(true)
  }
  match wanted.op {
    "=" => Ok(equal(version, wanted))
    ">" => above(version, wanted)
    ">=" => Ok(equal(version, wanted) or above(version, wanted)?)
    "<" => below(version, wanted)
    "<=" => Ok(equal(version, wanted) or below(version, wanted)?)
    else => compatible(version, wanted)
  }
}

## Whether a requirement such as `1.2`, `>=1, <3` or `*` accepts the version. An empty requirement accepts every version.
export pure accepts(requirement: Str, text: Str) -> Result[Bool, Error] {
  if requirement.trim() == "" {
    return Ok(true)
  }
  let version = parse(text)?
  let wanted = [comparator(item.trim())? for item in requirement.split(",")]
  for item in wanted {
    if ! satisfies(version, item)? {
      return Ok(false)
    }
  }
  if version.pre == "" {
    return Ok(true)
  }
  let named = [
    item.pre != "" and item.major == version.major and item.minor == version.minor and item.patch == version.patch
    for item in wanted
  ]
  true in named
}
