##! What a plan was made from, so that a later build can tell whether it still holds.
use capture_source
use manifest
use workspace

# A file's time of change can lag behind the clock by one tick of the kernel, at most 10 ms.
const CLOCK_LAG_MS = 20

## Everything that a plan depends on besides variables and arguments: files whose content matters, what the directories of the local packages show about their targets, the directories that member patterns name, and the unpacked crates, of which nothing changes but their presence.
export type Inputs = {
  sources: List[capture_source.Source],
  layouts: Map[manifest.Layout],
  folders: Map[List[Str]],
  crates: List[Str],
}

proc compared(inputs: Inputs) -> Result[Bool, Error] {
  for source in inputs.sources {
    return false when capture_source.describe(Path(source.path))? != source
  }
  for {key, value} in inputs.layouts {
    return false when manifest.layout(Path(key))? != value
  }
  for {key, value} in inputs.folders {
    return false when workspace.folder(Path(key))? != value
  }
  for crate in inputs.crates {
    return false when ! Path(crate).exists()?
  }
  true
}

## Whether nothing has changed. What cannot be read has.
export proc unchanged(inputs: Inputs) -> Bool {
  compared(inputs) ?? false
}

## Whether the files stayed as they were while they were read, from `started` in milliseconds until they were described. `absent` lists those that did not exist when they were looked for.
export pure settled(sources: List[capture_source.Source], absent: List[Str], started: Int) -> Bool {
  let limit = (started - CLOCK_LAG_MS) * 1000000
  true not in [if source.present { source.changed >= limit } else { source.path not in absent } for source in sources]
}
