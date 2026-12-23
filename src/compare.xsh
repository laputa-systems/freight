##! Compares the compiler and build-script runs of two recorded builds: Cargo's, and Freight's.
use recording

## Print every difference between two recordings and exit 1 when there is one.
cli main(reference: Path, reference_target: Str, freight: Path, freight_target: Str) {
  let expected = json.read(reference)?.require(recording.Recording)?
  let actual = json.read(freight)?.require(recording.Recording)?
  let found = recording.compare(expected, reference_target, actual, freight_target)?
  for row in found.differences {
    print f"{row.key}\n  {row.what}\n    cargo   {row.reference}\n    freight {row.freight}"
  }
  print f"{found.compared} runs compared, {found.differences.len()} differences"
  exit 1 unless found.differences.is_empty()
}
