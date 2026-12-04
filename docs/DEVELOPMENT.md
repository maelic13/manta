# Manta development

Manta requires exactly Zig 0.17.1. For editor diagnostics use ZLS 0.17.x: ZLS
releases follow Zig's minor version, not its patch version, and the separated
build configurer introduced in Zig 0.17.0 stops ZLS 0.16.0 from working with
this compiler. No editor-specific configuration is required.

During an edit loop, run the bounded subset first:

```powershell
zig build test-fast -Doptimize=Debug
```

It runs executable library/domain and UCI unit tests plus build-version,
artifact and repository-policy checks. It deliberately excludes long search
qualification, fuzz, child-process transcript and historical-tool suites; it
never replaces the full gate required after behavior freezes.

For UCI/controller work, the focused process gate avoids unrelated long
qualification suites while still building and driving every active transcript:

```powershell
zig build test-uci -Doptimize=Debug
zig build test-uci -Doptimize=ReleaseSafe
```

Run these gates before committing:

```powershell
zig build check
zig build lint
zig build test -Doptimize=Debug
zig build test -Doptimize=ReleaseSafe
zig build test -Doptimize=ReleaseFast
```

The full `test` step compiles its artifacts in parallel and then executes test
processes serially. Several qualification roots are CPU-heavy; launching them
together can starve a correct Zig test runner beyond its fixed response bound.
Do not add `-j1`: ordinary build parallelism remains available during compile,
while the build graph itself owns reliable test-process scheduling.

Native fuzz exploration uses Zig's bounded fuzzer under Linux. Zig 0.16 does
not implement its built-in fuzzer on Windows, so Windows development uses WSL2:

```text
zig build fuzz -Doptimize=ReleaseSafe \
  --cache-dir /tmp/manta-zig-cache/local \
  --global-cache-dir /tmp/manta-zig-cache/global \
  --fuzz=100K
```

The ordinary `test` gate still runs each fuzz entry point as a deterministic
smoke test on every supported platform. Any discovered failure must be reduced
to a chess-meaningful deterministic regression before it is considered fixed.
Linux-local cache paths avoid unreliable cache renames when the checkout is on
the Windows-mounted `/mnt` filesystem.

The versioned board workload can be preflighted without timing or run in its
required modes:

```text
zig build board-bench -- --preflight-only
zig build board-bench -Doptimize=Debug
zig build board-bench -Doptimize=ReleaseFast
```

See [`BOARD_BENCHMARK.md`](BOARD_BENCHMARK.md) for the exact profile and
measurement contract. Build before beginning a timed run and keep the host
idle throughout measurement.

The scalar fallback evaluator has a separate versioned preflight and bounded
throughput diagnostic:

```text
zig build eval-bench -- --preflight-only
zig build eval-bench -Doptimize=ReleaseFast
```

See [`EVAL_BENCHMARK.md`](EVAL_BENCHMARK.md) for its frozen corpus, checksum,
sampling and Step-3.2 baseline.

Build the fastest supported executable for the current machine with one
command:

```powershell
zig build
```

This defaults to `ReleaseFast` and `-Dtier=auto`, which selects the host's best
portable tier (`pext`, `avx2`, `sse42`, `base`, or `arm64`) rather than
`-mcpu=native`. It keeps the ordinary development executable in `zig-out/bin`
and writes a versioned filename under `zig-out/dist`, for example
`manta-v1.3.0-dev-windows-x86-64-pext.exe`.

Build an explicit portable tier with:

```powershell
zig build -Dtier=sse42
```

Supported `-Dtier` values are `auto`, `base` (`x86_64` SSE2), `sse42`
(`x86_64_v2`), `avx2` (`x86_64_v3` without PEXT for slow-PEXT AMD Zen 1/2 and
Excavator CPUs), `pext` (`x86_64_v3` + fast BMI2 PEXT), `avx512` (`x86_64_v4` +
fast BMI2 PEXT), `universal` (4-tier x86-64 universal binary carrying `base`,
`sse42`, `avx2`, and `pext` behind `universal/dispatch.zig` with AMD
`0x15`/`0x17` slow-PEXT guard and `MANTA_ISA` override), `native` (explicit
host microarchitecture), and `arm64`.
`ReleaseFast` builds emit unoptimized whole-program Zig LLVM bitcode
(`--verbose-llvm-bc`) and compile it with `-mllvm -align-all-functions=6`
(64-byte function alignment) through `zig cc` (no external toolchain required).
Passing `-Dpgo=true` (with `clang` and `llvm-profdata` on `PATH`) runs the
bitcode PGO pipeline trained on `bench 13` (for single-tier builds, optional
`-Dpgo-profile=<path>` / `-Dpgo-profile-out=<path>`; for `-Dtier=universal`,
each of the four tiers trains and applies its own profile before assembly
isolation into `.mt_base`, `.mt_sse4`, `.mt_avx2`, and `.mt_pext`). On Linux,
passing `-Dstatic=true` links against static musl (`<arch>-linux-musl` with
`-static`) so release binaries carry no `PT_INTERP` / glibc dependency; macOS
builds pin minimum deployment target `11.0`.
Manta supports native host builds only, so direct `-Dtarget` and `-Dcpu`
overrides are rejected. Non-default `-Doptimize` modes are available for
diagnosis and are stated in the canonical filename.

To verify a binary's ISA contract, test universal tier selection, or compare
normalized `.text` instructions across Zig compiler upgrades or PGO rebuilds
(ignoring address/table shifts and PE link timestamps):

```powershell
python tools/diag/verify_isa.py --tier universal --binary zig-out/bin/manta.exe
python tools/diag/check_universal.py --binary zig-out/bin/manta.exe --native-only --bench 355879
python tools/diag/code_compare.py base.exe cand.exe
```

`zig build fmt` (and `zig build lint`) checks canonical formatting and parses
every repository Zig source. Repository rules, status-board sync, local
Markdown links/anchors, prediction freezes, disposition parity, citation
reachability, and Zig dependency direction are checked by the Python scripts
under `tools/diag/` (`check_rules.py`, `guide_board.py --check`,
`check_guide.py`, `check_freeze.py`, `check_dispositions.py`,
`check_citations.py`, `check_arch.py`, `phase_sweep.py --links`).
`zig build test` also builds Manta and drives every currently active canonical
UCI transcript as a real child process with bounded waits.

Compare deterministic random perft divide maps with a locally supplied UCI
oracle executable using:

```powershell
zig build differential-perft -- --oracle C:\path\to\engine.exe --positions 1000 --depth 3
```

The executable is a local development input and is never downloaded, embedded
or committed by this command. The fixed default seed is printed with the result
and can be overridden explicitly with `--seed`.

Sliding-attack tables are checked-in deterministic build inputs, so ordinary
builds never search for constants or initialize them at runtime. After an
intentional change to their generator or magic constants, regenerate them with:

```powershell
zig build generate-attacks
```

Then run the complete tests and review the binary diff. The exhaustive chess-
domain test compares both retained sliding algorithms with an independent
coordinate oracle over every relevant blocker subset.

Tests use named fixed seeds from `tests/support/seeds.zig`; never seed a
reproducible test from the clock or operating system. Temporary files use the
test runner's temporary directory and disappear on success. Retained local
failure evidence belongs under the gitignored `artifacts/<suite>/` tree and
must be enabled explicitly; normal test runs leave the worktree untouched.

ZLint is suspended from the lint command. No ZLint release builds with Zig
0.17.x: v0.10.0 and its dependencies still use build-system APIs that 0.17.0
removed. Its isolated tool package stays pinned to v0.10.0 with the reviewed
rules in [`zlint.json`](../zlint.json), so it can rejoin `lint` once a release
supports the pinned compiler. The package may fetch sources into ignored
`tools/zlint/zig-pkg/`; ordinary build, check and test commands never resolve
those dependencies. ZLint is a development tool, never a Manta runtime
dependency. The repository avoids negated `.gitignore` entries because ZLint
interprets them as lint exclusions.

The authoritative CI workflow runs identically for pull requests to `master`
and manual dispatches; it does not re-run on pushes to `master`, because
`master` receives only squash-merged pull requests that already passed CI. It
checks five native host targets, then reduces the quality and native results to
`CI / gate`. CI installs the
exact compiler from official platform archives, checks their pinned SHA-256
values and caches only the verified toolchain through current major action
versions. Setup is bounded to six minutes. This pull-request workflow validates
artifacts but does not publish them.

Each native matrix job builds and smoke-tests its canonically named portable
baseline through the same build entry point used locally. The supported native
matrix is Windows and Linux (x86-64 and ARM64) plus macOS ARM64, and the release
workflow publishes the same five targets. Windows ARM64 was excluded until 1.2.1
because Zig 0.16.0's native compiler crashed during ordinary project tests on
the hosted runner; Zig 0.17.0 passes the normal build, test and smoke path
without target-specific handling.

Protocol work must follow the normative [UCI behavioral contract](UCI.md) and
its [canonical transcript corpus](../tests/uci/README.md). Activate a staged
transcript only in its owning phase; do not weaken expected behavior to match an
incomplete implementation.

The separate `release.yml` workflow rehearses read-only on pull requests to
`master` and manual dispatches, and publishes on a `vX.Y.Z` tag push. It
validates version, changelog summary/highlights and declared `bench 6`
fingerprint through `tools/ci/release_check.py`, builds all five portable
binaries natively, verifies UCI identity and cross-platform bench agreement,
packages `.zip`/`.tar.gz` archives with licences, `README.md`, `CHANGELOG.md`
and `SHA256SUMS`, and publishes the GitHub Release only after every check
passes. The exact maintainer procedure is in [`RELEASING.md`](RELEASING.md).

WSL2 is the normal local Linux x86-64 environment; native target execution
remains required before a release artifact can be published. For any pull
request, the sole publisher requires the pull-request CI gate before
squash-merging, then deletes the merged short-lived branch once the merge and
local worktree are clean.
