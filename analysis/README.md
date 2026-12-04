# Analysis packets

Working research packets, mechanism audits, and Zig toolchain feature surveys
for open phases live in this directory (see [PROCESS.md](../docs/PROCESS.md#2-research-packet-and-implementation-handoff)).

- Register predictions in a separate commit before recording results
  (`python tools/diag/check_freeze.py`).
- At phase close, unreferenced study files are swept into `local/analysis/`
  by `python tools/diag/phase_sweep.py --apply` while remaining permanently
  readable in Git history.
