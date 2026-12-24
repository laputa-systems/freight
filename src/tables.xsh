##! Reading decoded TOML tables whose fields must all be known.

## A manifest, lockfile or configuration that the planner does not plan. The message names what it is.
export error PlanError = Unsupported | Malformed | Stale

## The failure for something that Cargo accepts and the planner does not.
export pure unsupported(what: Str) -> Error {
  PlanError.Unsupported(f"the planner does not support {what}")
}

## The table under `name`, or an empty one.
export pure table(from: Map[Any], name: Str) -> Result[Map[Any], Error] {
  (from.get(name) ?? {}).require(Map[Any])
}

## The text under `name`, or `missing`.
export pure text(from: Map[Any], name: Str, missing: Str = "") -> Result[Str, Error] {
  (from.get(name) ?? missing).require(Str)
}

## The list of texts under `name`, or an empty one.
export pure words(from: Map[Any], name: Str) -> Result[List[Str], Error] {
  (from.get(name) ?? []).require(List[Str])
}

## The switch under `name`, or `missing`.
export pure flag(from: Map[Any], name: Str, missing: Bool) -> Result[Bool, Error] {
  (from.get(name) ?? missing).require(Bool)
}

## Fail when the table has a field that is not listed.
export pure only(from: Map[Any], known: List[Str], what: Str) -> Result[Unit, Error] {
  for name in from.keys() {
    if name not in known {
      return Err(unsupported(f"'{name}' in {what}"))
    }
  }
}
