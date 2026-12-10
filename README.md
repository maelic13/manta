# Manta

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="logo/manta_dark.png">
    <source media="(prefers-color-scheme: light)" srcset="logo/manta_light.png">
    <img alt="Manta logo" src="logo/manta_light.png" width="360">
  </picture>
</p>

Manta is a strong, open-source UCI chess engine written in Zig. It provides the
chess-playing engine only; use it with a UCI-compatible chess interface for a
graphical board, game management and engine matches.

Manta 1 combines a tuned classical evaluation with alpha-beta search, lazy SMP,
clock management, pondering and optional Syzygy tablebase probing. Its
one-thread search is deterministic, and its built-in benchmark provides a
reproducible installation check.

## Download

- [Latest release](https://github.com/maelic13/manta/releases/latest)
- [All releases](https://github.com/maelic13/manta/releases)

Each release provides ready-to-run archives (`.zip` on Windows, `.tar.gz` on
Linux and macOS) containing the executable, its licences, this README and the
changelog. Pick the one that matches your computer:

| Your computer | Archive ends with |
|---|---|
| Windows PC with an Intel or AMD processor | `windows-x64.zip` |
| Windows PC with an ARM processor, such as Snapdragon | `windows-arm64.zip` |
| Linux with an Intel or AMD processor | `linux-x64.tar.gz` |
| Linux on ARM, such as a Raspberry Pi 4 or 5 with a 64-bit system | `linux-arm64.tar.gz` |
| Mac with Apple silicon (M1 or later) | `macos-arm64.tar.gz` |

On Windows, *Settings → System → About → System type* tells you whether you
have an x64-based or an ARM-based processor.

The Intel and AMD downloads are universal x86-64 binaries carrying four
profile-guided tiers (`base`, `sse42`, `avx2`, and `pext`). They run on any
64-bit Intel or AMD processor and automatically select the fastest tier at
startup (avoiding slow microcoded `pext` on AMD Bulldozer/Excavator and
Zen 1/2). Set `MANTA_ISA=base|sse42|avx2|pext` to force a specific supported
tier. The Windows and Linux downloads are self-contained (static CRT on Linux),
the macOS download requires macOS 11 or newer, and the ARM downloads run on any
64-bit ARM processor.

## Use Manta

1. Download and extract the archive for your computer, as described above.
2. On Linux or macOS, the extracted executable is already marked executable (if
   needed, run `chmod +x <binary>`).
3. Add the executable as a UCI engine in your chess interface.
4. Configure its options in the interface and start an analysis or game.

Release binaries are not code-signed or notarized. macOS quarantines a
downloaded executable until you clear it with
`xattr -d com.apple.quarantine <binary>`, and Windows SmartScreen may warn on
first run.

The engine supports the standard UCI lifecycle, position and search commands,
including `uci`, `isready`, `setoption`, `ucinewgame`, `position`, `go`, `stop`,
`ponderhit` and `quit`. It also provides `bench` for deterministic diagnostics.
See [docs/UCI.md](docs/UCI.md) for the complete protocol contract.

### UCI options

| Option | Default | Range or values | Purpose |
|---|---:|---|---|
| `Threads` | 1 | 1–1024 | Search worker threads |
| `Hash` | 64 | 1–1048576 MiB | Transposition-table size |
| `Clear Hash` | — | button | Clear the transposition table |
| `Ponder` | false | true/false | Allow pondering |
| `Move Overhead` | 10 | 0–5000 ms | Reserve time for GUI, OS and network delay |
| `SyzygyPath` | empty | path list | Directories containing Syzygy tablebases |
| `SyzygyProbeDepth` | 1 | 1–100 | Minimum search depth for non-root probing |
| `SyzygyProbeLimit` | 7 | 0–7 pieces | Largest tablebase cardinality to probe |
| `Syzygy50MoveRule` | true | true/false | Respect the fifty-move rule in tablebase results |

## Build from source

Manta requires Zig 0.17.1. From the repository root:

```text
zig build -Dpgo=true
```

This builds the fastest stripped `ReleaseFast` binary for the current host
(selecting the host's best portable CPU tier and training LLVM PGO on
`bench 13`) and writes the named executable to `zig-out/dist/` (e.g.,
`manta-dev-YYYYMMDD-<sha>-windows-x64-pext.exe`, or `manta-1.3.0-windows-x64-pext.exe`
on a release tag). For a quick non-PGO build without `clang`/`llvm-profdata`,
run `zig build` (which emits a `-nopgo` binary in `zig-out/dist/` and
`zig-out/bin/manta[.exe]`). To build an explicit tier (for example, `sse42`
for older x86-64 processors or `avx2` for AMD Zen 1/2 processors with slow
hardware PEXT):

```text
zig build -Dtier=sse42
```

Useful build options are:

| Option | Meaning |
|---|---|
| `-Dtier=auto` | Host's best portable tier (`pext`, `avx2`, `sse42`, `base`, or `arm64`); this is the default |
| `-Dtier=base\|sse42\|avx2\|pext\|avx512\|universal\|native\|arm64` | Select an explicit CPU tier (`avx2` is `x86-64-v3` without PEXT; `pext` enables fast BMI2 PEXT; `universal` bundles `base`/`sse42`/`avx2`/`pext`) |
| `-Dpgo=true` | Build with LLVM profile-guided optimization trained on `bench 13` (requires `ReleaseFast`, `clang`, and `llvm-profdata`) |
| `-Dprofile-symbols=true` | Keep line/inline debug symbols for `tools/profile.py` (default `false`; installs `manta.pdb` in `zig-out/bin/`, never `zig-out/dist/`) |
| `-Dstatic=true` | Link a static musl C runtime on Linux (no glibc dependency) |
| `-Doptimize=Debug\|ReleaseSafe\|ReleaseFast\|ReleaseSmall` | Select the Zig optimization mode |
| `-Dversion=X.Y.Z` | Override the embedded semantic version for a controlled build |

Cross-compilation and raw `-Dtarget`/`-Dcpu` overrides are not supported.
`ReleaseFast` builds align all Manta functions to 64 bytes for stable code
layout. Release artifacts are built natively on each supported platform.

To run the focused development gate or the complete test suite:

```text
zig build test-fast
zig build test
```

Additional development commands and build contracts are documented in
[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## Benchmark

Type `bench` into the running engine, the same way a chess interface sends it
commands. It searches 40 fixed positions to depth 13, or to the depth you give,
and can repeat the whole set up to 16 times:

```text
bench
bench 6
bench 13 3
```

Bench always uses one thread and its own 16 MiB hash, whatever `Threads` and
`Hash` are set to. The summary at the end reports the nodes searched, the time
taken and the speed in nodes per second.

Speed depends on your computer, but the node count does not, so it shows
whether your copy of Manta behaves correctly. A plain `bench` (depth 13 across
40 positions) takes about twenty seconds on a fast desktop and gives both a
steady speed reading and the exact fingerprint: Manta 1.3.0-dev searches `23,533,118` nodes on every supported system.

## License

Manta is released under the GNU General Public License version 3 or later. See
[LICENSE](LICENSE). The bundled Fathom tablebase probing code retains its own
copyright notices under `third_party/fathom`.

## Acknowledgements

Manta benefits from the knowledge shared by the open-source chess-programming
community. Special thanks go to the Stockfish project and its contributors for
their exceptional public engineering, testing culture and research.
