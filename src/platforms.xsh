##! The platform conditions of target-specific dependency tables.
use tables

const NAME = rx"^[A-Za-z_][A-Za-z0-9_]*$"
const PAIR = rx"""^([A-Za-z_][A-Za-z0-9_]*) *= *"([^"\\]*)"$"""

# Splits at the commas that are not inside parentheses or quotes.
pure arguments(text: Str) -> Result[List[Str], Error] {
  var found: List[Str] = []
  var start = 0
  var depth = 0
  var quoted = false
  for index in range(text.byte_len()) {
    match text.byte_at(index) ?? 0 {
      34 => { quoted = ! quoted }
      40 => { depth += if quoted { 0 } else { 1 } }
      41 => { depth -= if quoted { 0 } else { 1 } }
      44 => {
        if depth == 0 and ! quoted {
          found += [text.byte_slice(start, index - start)]
          start = index + 1
        }
      }
      else => {}
    }
  }
  found += [text.byte_slice(start)]
  [item.trim() for item in found if item.trim() != ""]
}

pure holds(expression: Str, cfgs: List[Str]) -> Result[Bool, Error] {
  for word in ["all", "any", "not"] {
    if expression.starts_with(f"{word}(") and expression.ends_with(")") {
      let inner = expression.byte_slice(word.byte_len() + 1, expression.byte_len() - word.byte_len() - 2)
      let parts = [holds(item, cfgs)? for item in arguments(inner)?]
      return match word {
        "all" => Ok(false not in parts)
        "any" => Ok(true in parts)
        else => if parts.len() == 1 { Ok(! parts[0]) } else { Err(tables.PlanError.Malformed(f"cfg({expression})")) }
      }
    }
  }
  if expression in ["true", "false"] {
    return Ok(expression == "true")
  }
  if NAME.matches(expression) {
    return Ok(expression in cfgs)
  }
  if ! PAIR.matches(expression) {
    return Err(tables.PlanError.Malformed(f"the platform condition '{expression}'"))
  }
  let pair = PAIR.captures(expression)
  f"{pair[1]}=\"{pair[2]}\"" in cfgs
}

## Whether a dependency table for `platform` applies to the target `triple`, whose compiler reports `cfgs`. An empty platform always applies.
export pure applies(platform: Str, triple: Str, cfgs: List[Str]) -> Result[Bool, Error] {
  if platform == "" {
    return Ok(true)
  }
  if platform.starts_with("cfg(") and platform.ends_with(")") {
    return holds(platform.byte_slice(4, platform.byte_len() - 5).trim(), cfgs)
  }
  platform == triple
}
