##! Carries out the build that `beside` has prepared.
use kept
use replay

# A signal without a hook leaves the compilers running.
on HUP [process] {
  exit 129
}

on INT [process] {
  exit 130
}

on TERM [process] {
  exit 143
}

## Run the tasks that were kept for `key` in `target`.
cli main(target: Path, jobs: Int, key: Str) {
  let state = target / ".freight"
  let _lock = fs.lock(replay.building_lock(target))?
  let record = kept.load(state / "building", key)
  fail "the prepared build is gone" when record == null
  replay.carry_out_beside(kept.plan(record), target, jobs, state / "finished")?
}
