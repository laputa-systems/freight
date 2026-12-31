##! Chooses the tests of built programs, and which goes first.
use discovery
use filterset
use graph
use history
use report
use tests as test_programs

## Every `count`th test, starting with the one at `index`, which counts from 1.
export type Shard = {index: Int, count: Int}

## Which tests to take. With `names` a test must also contain one of them, and with `only_failed` it must be in `failed`, the tests that failed last time. `ambient` are the variables of this process, `jobs` programs are asked for their tests at once, and `remembered` is what earlier runs left.
export type Wanted = {
  filter: filterset.Filter,
  names: List[Str],
  ignored: discovery.Ignored,
  only_failed: Bool,
  shard: Shard?,
  failed: List[Str],
  remembered: history.History,
  ambient: Map[Bytes],
  jobs: Int,
}

pure narrowed(found: discovery.Selection, wanted: Wanted) -> discovery.Selection {
  var tests: List[discovery.Test] = []
  for index in range(found.tests.len()) {
    continue when wanted.only_failed and report.name(found, index) not in wanted.failed
    if let shard = wanted.shard {
      continue when index % shard.count != shard.index - 1
    }
    tests += [found.tests[index]]
  }
  {...found, tests: tests, skipped: found.skipped + found.tests.len() - tests.len()}
}

## The wanted tests of these programs, which must be built.
export proc choose(programs: List[graph.TestProgram], wanted: Wanted) -> Result[discovery.Found, Error] {
  let found = discovery.select(
    [discovery.program(program, wanted.ambient) for program in test_programs.executables(programs)?], wanted.filter, wanted.names,
    wanted.ignored, wanted.jobs, wanted.remembered.listings,
  )?
  {...found, selection: narrowed(found.selection, wanted)}
}

## Both selections as one. The tests of `before` keep their places.
export pure joined(before: discovery.Found, more: discovery.Found) -> discovery.Found {
  let shift = before.selection.programs.len()
  discovery.Found(
    selection: discovery.Selection(
      programs: [@before.selection.programs, @more.selection.programs],
      tests: [@before.selection.tests, @[{...test, program: test.program + shift} for test in more.selection.tests]],
      skipped: before.selection.skipped + more.selection.skipped,
    ),
    new: {...before.new, ...more.new},
  )
}

# Longer than any test, in nanoseconds.
const FOREVER = 1000000000000000

## The places of tests in the order to run them, the soonest news first: tests that failed last time, the quickest of them first, then those of programs that changed, then the longest, so that none of these is left over at the end. A test without a time can be long.
export pure ordered(found: discovery.Found, places: List[Int], wanted: Wanted) -> List[Int] {
  let {selection, new: changed} = found
  places |> sort-by { |index|
    let name = report.name(selection, index)
    let time = wanted.remembered.times.get(name) ?? FOREVER
    if name in wanted.failed {
      time
    } else if selection.programs[selection.tests[index].program].id in changed {
      3 * FOREVER - time
    } else {
      5 * FOREVER - time
    }
  }
}
