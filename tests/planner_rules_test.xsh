use platforms
use semver

type Accepted = {requirement: Str, version: Str, expected: Bool}

type Applied = {platform: Str, expected: Bool}

test version_requirements { |_|
  let cases: List[Accepted] = [
    {requirement: "", version: "0.1.0-pre", expected: true},
    {requirement: "*", version: "3.2.1", expected: true},
    {requirement: "1.2", version: "1.9.0", expected: true},
    {requirement: "1.2", version: "1.1.9", expected: false},
    {requirement: "1.2", version: "2.0.0", expected: false},
    {requirement: "0.3", version: "0.3.9", expected: true},
    {requirement: "0.3", version: "0.4.0", expected: false},
    {requirement: "0.0.3", version: "0.0.4", expected: false},
    {requirement: "0", version: "0.9.0", expected: true},
    {requirement: "=1.2", version: "1.2.7", expected: true},
    {requirement: "=1.2.3", version: "1.2.4", expected: false},
    {requirement: "~1.2.3", version: "1.2.9", expected: true},
    {requirement: "~1.2.3", version: "1.3.0", expected: false},
    {requirement: "1.*", version: "1.7.0", expected: true},
    {requirement: ">=1.2, <1.4", version: "1.3.9", expected: true},
    {requirement: ">=1.2, <1.4", version: "1.4.0", expected: false},
    {requirement: ">1.2", version: "1.2.9", expected: false},
    {requirement: "<=1.2", version: "1.2.9", expected: true},
    {requirement: "1.2.3", version: "1.3.0-rc.1", expected: false},
    {requirement: "1.2.3-rc.2", version: "1.2.3-rc.10", expected: true},
    {requirement: "1.2.3-rc.2", version: "1.2.3-rc.1", expected: false},
    {requirement: "1.2.3-rc.2", version: "1.2.3+build", expected: true},
  ]
  for case in cases {
    test.eq(semver.accepts(case.requirement, case.version)?, case.expected, f"'{case.requirement}' and {case.version}")?
  }
  let ordered = ["0.9.10", "1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-beta.2", "1.0.0-beta.11", "1.0.0", "1.2.0", "1.10.0"]
  test.eq([semver.sort_key(version)? for version in ordered] |> sort(), [semver.sort_key(version)? for version in ordered])?
}

test platform_conditions { |_|
  let cfgs = ["unix", "target_os=\"linux\"", "target_has_atomic=\"64\""]
  let cases: List[Applied] = [
    {platform: "", expected: true},
    {platform: "x86_64-unknown-linux-musl", expected: true},
    {platform: "x86_64-pc-windows-msvc", expected: false},
    {platform: "cfg(unix)", expected: true},
    {platform: "cfg(not(unix))", expected: false},
    {platform: "cfg(target_os = \"linux\")", expected: true},
    {platform: "cfg(all())", expected: true},
    {platform: "cfg(any())", expected: false},
    {platform: "cfg(all(unix, not(any(windows, target_os = \"macos\")), target_has_atomic = \"64\",))", expected: true},
    {platform: "cfg(any(false, all(true, unix)))", expected: true},
  ]
  for case in cases {
    test.eq(platforms.applies(case.platform, "x86_64-unknown-linux-musl", cfgs)?, case.expected, case.platform)?
  }
  for broken in ["cfg(unix windows)", "cfg(not(unix, windows))", "cfg(target_os = linux)", "cfg(maybe(unix))"] {
    test.ok(platforms.applies(broken, "x86_64-unknown-linux-musl", cfgs) is Err(_), broken)?
  }
}
