##! Reads the part of nextest's filter language that the fleet uses. A filter says which tests a run takes.

## A filter that cannot be read or that needs more of the language.
export error FilterError = Syntax | Unsupported

## What a filter can ask about a test.
export type Subject = {package: Str, binary: Str, test: Str}

# Opened and Closed are parentheses, which only the parser sees.
enum Op { Not, And, Or, Always, Match, Opened, Closed }

enum How { Equal, Contains, Pattern }

enum Field: Str { Package = "package", Binary = "binary", Test = "test" }

type Step = {op: Op, always: Bool, field: Field, how: How, text: Str, pattern: Regex?}

## A parsed filter, as steps for a stack.
export type Filter = {steps: List[Step]}

type Token = {op: Op, step: Step, rest: Str}

const PREDICATE = rx"^(package|binary|test|all|none)\("
const WORD = rx"^(not|and|or)\b"
const BLANK = rx"^\s+"
const GLOB = rx"[*?\[\]{}]"

pure malformed(what: Str) -> Error {
  FilterError.Syntax(f"the filter has {what}")
}

pure left(text: Str) -> Str {
  BLANK.replace(text, with: "")
}

pure plain(op: Op) -> Step {
  Step(op:, always: false, field: .Test, how: .Equal, text: "", pattern: null)
}

# The end of a pattern: the first slash without a backslash before it.
pure closing_slash(text: Str) -> Int? {
  var index = 1
  while index < text.count_chars() {
    let letter = text[index..index + 1]
    return index when letter == "/"
    index += if letter == "\\" { 2 } else { 1 }
  }
  null
}

pure matcher(field: Field, body: Str) -> Result[Step, Error] {
  let text = body.trim()
  return Err(malformed(f"an empty {field}()")) when text in ["", "=", "~"]
  if text.starts_with("/") {
    let inner = text[1..text.count_chars() - 1].replace("\\/", with: "/")
    return Ok({...plain(.Match), field, how: .Pattern, text: inner, pattern: regex.compile(inner)?})
  }
  if rx"[\\,]".matches(text) {
    return Err(FilterError.Unsupported(f"{field}({text}): commas and backslashes are not supported outside /regex/"))
  }
  if text.starts_with("=") {
    return Ok({...plain(.Match), field, how: .Equal, text: text[1..].trim()})
  }
  if text.starts_with("~") {
    return Ok({...plain(.Match), field, how: .Contains, text: text[1..].trim()})
  }
  if text.starts_with("#") or (field != .Test and GLOB.matches(text)) {
    return Err(FilterError.Unsupported(f"{field}({text}): globs are not supported, use =, ~ or /regex/"))
  }
  Ok({...plain(.Match), field, how: if field == .Test { .Contains } else { .Equal }, text})
}

pure token(text: Str) -> Result[Token, Error] {
  for {spelled, op} in [
    {spelled: "(", op: Opened}, {spelled: ")", op: Closed}, {spelled: "&", op: And}, {spelled: "|", op: Or},
    {spelled: "+", op: Or}, {spelled: "!", op: Not},
  ] {
    return Ok(Token(op:, step: plain(op), rest: text[1..])) when text.starts_with(spelled)
  }
  if WORD.matches(text) {
    let word = WORD.captures(text)[1]
    let op = match word { "not" => Not, "and" => And, else => Or }
    return Ok(Token(op:, step: plain(op), rest: text[word.count_chars()..]))
  }
  if ! PREDICATE.matches(text) {
    return Err(FilterError.Unsupported(f"the filter has '{text}', which starts with nothing that Freight knows"))
  }
  let name = PREDICATE.captures(text)[1]
  let body = text[name.count_chars() + 1..]
  let inner = left(body)
  let skipped = body.count_chars() - inner.count_chars()
  let from = if inner.starts_with("/") {
    let slash = closing_slash(inner)
    return Err(malformed(f"a pattern without its second slash in {name}()")) when slash == null
    skipped + (slash ?? 0) + 1
  } else {
    0
  }
  let end = body[from..].find(")")
  return Err(malformed(f"no ')' after {name}(")) when end == null
  let close = from + (end ?? 0)
  let content = body[0..close]
  if from > 0 and body[from..close].trim() != "" {
    return Err(malformed(f"'{body[from..close].trim()}' after the pattern in {name}()"))
  }
  let step = if name in ["all", "none"] {
    return Err(malformed(f"something in {name}()")) unless content.trim() == ""
    {...plain(.Always), always: name == "all"}
  } else {
    matcher(name.require(Field)?, content)?
  }
  Ok(Token(op: step.op, step:, rest: body[close + 1..]))
}

pure strength(op: Op) -> Int {
  match op { Not => 3, And => 2, Or => 1, else => 0 }
}

## Read a filter.
export pure parse(text: Str) -> Result[Filter, Error] {
  var steps: List[Step] = []
  var waiting: List[Op] = []
  var rest = left(text)
  var wants_operand = true
  while rest != "" {
    let {op, step, rest: after} = token(rest)?
    let starts = op in [Match, Always, Not, Opened]
    return Err(malformed(f"'{rest}' where {if wants_operand { "a test set" } else { "an operator" }} belongs")) when starts != wants_operand
    rest = left(after)
    if op in [Match, Always] {
      steps += [step]
      wants_operand = false
    } else if op == .Closed {
      while ! waiting.is_empty() and waiting[waiting.len() - 1] != .Opened {
        steps += [plain(waiting[waiting.len() - 1])]
        waiting = waiting[0..waiting.len() - 1]
      }
      return Err(malformed("a ')' too many")) when waiting.is_empty()
      waiting = waiting[0..waiting.len() - 1]
    } else {
      while op in [And, Or] and ! waiting.is_empty() and strength(waiting[waiting.len() - 1]) >= strength(op) {
        steps += [plain(waiting[waiting.len() - 1])]
        waiting = waiting[0..waiting.len() - 1]
      }
      waiting += [op]
      wants_operand = true
    }
  }
  return Err(malformed("no test set at its end")) when wants_operand
  while ! waiting.is_empty() {
    let op = waiting[waiting.len() - 1]
    return Err(malformed("a '(' that nothing closes")) when op == .Opened
    steps += [plain(op)]
    waiting = waiting[0..waiting.len() - 1]
  }
  Filter(steps:)
}

pure matched(step: Step, subject: Subject, known: Bool) -> Bool? {
  return null when step.field == .Test and ! known
  let value = match step.field { Package => subject.package, Binary => subject.binary, Test => subject.test }
  match step.how {
    Equal => value == step.text
    Contains => step.text in value
    Pattern => step.pattern?.matches(value)
  }
}

pure evaluate(filter: Filter, subject: Subject, known: Bool) -> Bool? {
  var stack: List[Bool?] = []
  for step in filter.steps {
    let top = stack.len() - 1
    match step.op {
      Always => { stack += [step.always] }
      Match => { stack += [matched(step, subject, known)] }
      Not => {
        let value = stack[top]
        stack = stack[0..top].push(if value == null { null } else { value == false })
      }
      And => {
        let pair = [stack[top - 1], stack[top]]
        stack = stack[0..top - 1].push(if false in pair { false } else if null in pair { null } else { true })
      }
      Or => {
        let pair = [stack[top - 1], stack[top]]
        stack = stack[0..top - 1].push(if true in pair { true } else if null in pair { null } else { false })
      }
      else => {}
    }
  }
  stack[0]
}

pure joined(filters: List[Filter], op: Op) -> Filter {
  let steps = filters |> flat-map { |filter| filter.steps }
  Filter(steps: [@steps, @[plain(op) for _ in range(filters.len() - 1)]])
}

## A filter that takes what one of these takes. There must be one.
export pure either(filters: List[Filter]) -> Filter {
  joined(filters, .Or)
}

## A filter that takes what all of these take. There must be one.
export pure all_of(filters: List[Filter]) -> Filter {
  joined(filters, .And)
}

## The first `package()` or `binary()` of the filter that matches none of `programs`, which is likely misspelled.
export pure unmatched(filter: Filter, programs: List[Subject]) -> Str? {
  for step in filter.steps {
    continue when step.op != .Match or step.field == .Test
    if ! (programs |> any { |program| matched(step, program, true) ?? false }) {
      return f"{step.field}({step.text})"
    }
  }
  null
}

## Whether the filter takes this test.
export pure takes(filter: Filter, subject: Subject) -> Bool {
  evaluate(filter, subject, true) ?? false
}

## Whether the filter can take a test of this program, so that listing its tests is needed.
export pure may_take(filter: Filter, package: Str, binary: Str) -> Bool {
  evaluate(filter, Subject(package:, binary:, test: ""), false) ?? true
}
