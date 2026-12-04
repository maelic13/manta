# UCI transcript corpus

These files are the canonical process-level examples for the
[Manta UCI behavioral contract](../../docs/UCI.md). They freeze observable
behavior before the asynchronous process harness exists.

## Transcript notation

| Prefix | Meaning |
|---|---|
| `@phase N` | First numbered phase that must activate the transcript. |
| `< text` | Send `text` followed by LF to stdin. |
| `> text` | Require this exact next stdout line. |
| `! silence D` | Require no stdout for duration `D`, except well-formed search info inside an `allow-info` region. |
| `! sleep D` | Wait for duration `D` before the next step. |
| `! send-oversized-line` | Send a line larger than `RES-001` without storing it in the corpus. |
| `! allow-info begin/end` | Permit well-formed search `info` lines between the markers. While the next expectation is itself a completed iteration, another completed-iteration line is not skipped: it fails the case as a missing, repeated or out-of-order depth. |
| `! close-stdin` | Close the process stdin stream. |
| `! block-stdout` / `! unblock-stdout` | Apply or release presenter backpressure. |
| `! fail-next K` | Inject the named resource failure at its owning port. |
| `! exit CODE within D` | Require process exit with the code inside the bound. |
| `---` | End one process case and start a fresh process for the next case. |

Unlisted stdout is forbidden. stderr is captured separately and may contain
only diagnostics allowed by the behavioral contract. Durations are upper
bounds, not sleeps.

The harness substitutes these typed placeholders:

| Placeholder | Meaning |
|---|---|
| `{{VERSION}}` | Exact authoritative UCI identity (`X.Y.Z` on release; `dev-<yyyymmdd>-<8hex>` or `dev-<yyyymmdd>-m-<8hex>` on dev builds). |
| `{{BUILD_INFO}}` | Startup-banner `<tier>, <kinds>` metadata (never emitted in `id name`). |
| `{{OPTION_DECLARATIONS}}` | Zero or more exact declarations from the active authoritative registry, in canonical order. |
| `{{U64}}` | One unsigned decimal 64-bit value. |
| `{{I64}}` | One signed decimal 64-bit value. |
| `{{POSITIVE_U64}}` | One positive unsigned decimal 64-bit value. |
| `{{DECIMAL}}` | One finite non-negative decimal value. |
| `{{EMPTY}}` | One empty output line. |
| `{{ROOT_MOVE_INFO}}` | One syntactically valid live root-move line: `info depth <D> currmove <legal move> currmovenumber <N>`. |
| `{{ITERATION_INFO}}` | One completed-iteration score/depth/PV line satisfying the ordinary search-info contract. |
| `{{ITERATION_FIELDS}}` | The fields after `info depth <D> ` in one completed-iteration line: `seldepth`, `score`, `nodes`, `nps`, `hashfull`, `time` and the PV. A transcript spells the depth literally, as in `info depth 3 {{ITERATION_FIELDS}}`. |
| `{{SEARCH_INFO}}` | One valid root-move or completed-iteration line. Root-move lines may coalesce or drop under load; every completed iteration reaches the interface, so the placeholder matches whichever arrives first. |
| `{{BESTMOVE_LINE}}` | One legal `bestmove`, with an optional legal `ponder` continuation. |
| `{{PONDER}}` | Either nothing or one ` ponder <legal UCI move>` continuation. |
| `{{BENCH_POSITION_LINES}}` | Exactly 40 ordered ADR-0021 bench record lines of `bench <index>/40  depth {{U64}}  score {{I64}}  nodes {{U64}}  ebf {{DECIMAL}}  time {{U64}}ms  nps {{U64}}`, with contiguous indices 1 through 40. |

Placeholders never match line endings or arbitrary text. Phase 1.2 owns the
parser for this notation and must reject unknown directives or placeholders.

The harness validates the complete corpus on every run and executes every case
at or before active Step 6.3.2. All 26 current process cases are active. A frozen
command owned by a later phase receives the exact temporary `not available
yet` diagnostic; its eventual implementation must activate the staged case
rather than add partial behavior.

## Corpus

- [Startup and handshake](01-startup-handshake.transcript)
- [Unknown commands and debug](02-unknown-debug.transcript)
- [Readiness and ordered barriers](03-readiness-barriers.transcript)
- [Option transactions](04-options.transcript)
- [Transactional position replacement](05-position-transaction.transcript)
- [Search lifecycle](06-search-lifecycle.transcript)
- [Ponder lifecycle](07-ponder-lifecycle.transcript)
- [Perft diagnostic](08-perft.transcript)
- [Terminal positions](09-terminal-position.transcript)
- [Quit and EOF](10-shutdown.transcript)
- [Built-in bench](11-bench.transcript)
- [Output backpressure](12-output-backpressure.transcript)
- [SMP ownership and lifecycle](13-smp.transcript)
- [Integrated time telemetry and thread allocation](14-time-management.transcript)
