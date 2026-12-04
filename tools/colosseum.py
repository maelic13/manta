#!/usr/bin/env python3
"""Run a Manta gate, fixed match, null pair, Rule 7c SPSA tune, or gauntlet on Colosseum CLI.

Portable Python port of Rarog's `tools/colosseum.ps1`, using Manta's shared
guards in `tools/harness_common.py`. Zero adjudication (ADR-0071, natural-v1).

Examples:
    python tools/colosseum.py --mode sprt \\
        --engine-a tools/test_engines/manta-cand.exe \\
        --engine-b tools/test_engines/manta-base.exe \\
        --name-a cand --name-b base --max-pairs 24000 --seed 7 \\
        --dir local/tools/results/exp-sprt

    python tools/colosseum.py --mode spsa \\
        --engine tools/test_engines/manta-tune.exe \\
        --config-group search_v1 --ceiling 6000 --seed 7 \\
        --dir local/tools/results/exp-spsa
"""

from __future__ import annotations

import argparse
import datetime
import json
import os
import pathlib
import subprocess
import sys
from typing import Any

TOOLS_DIR = pathlib.Path(__file__).resolve().parent
REPO_ROOT = TOOLS_DIR.parent
sys.path.insert(0, str(TOOLS_DIR))
import harness_common as hc  # noqa: E402

TWO_ARM_MODES = ("sprt", "match", "calibrate")
RULE7C_PRODUCTION = {
    "first_checkpoint": 2000,
    "checkpoint_every": 1000,
    "window": 1000,
    "games_per_iteration": 30,
}

MODE_IGNORES: dict[str, dict[str, str]] = {
    "sprt": {
        "games": "--games sizes a fixed match; an SPRT is capped by --max-pairs",
        "config_group": "--config-group names a tune surface",
        "ceiling": "--ceiling is a tune's ceiling",
        "first_checkpoint": "--first-checkpoint is a tune's",
        "checkpoint_every": "--checkpoint-every is a tune's",
        "window": "--window is a tune's read",
        "games_per_iteration": "--games-per-iteration is a tune's",
        "allow_short_run": "--allow-short-run is a tune smoke's",
    },
    "match": {
        "max_pairs": "--max-pairs caps an SPRT; a fixed match is sized by --games",
        "bracket": "--bracket selects SPRT bounds; a fixed match has none",
        "config_group": "--config-group names a tune surface",
        "ceiling": "--ceiling is a tune's ceiling",
        "first_checkpoint": "--first-checkpoint is a tune's",
        "checkpoint_every": "--checkpoint-every is a tune's",
        "window": "--window is a tune's read",
        "games_per_iteration": "--games-per-iteration is a tune's",
        "allow_short_run": "--allow-short-run is a tune smoke's",
    },
    "calibrate": {
        "max_pairs": "--max-pairs caps an SPRT; a null pair is sized by --games",
        "bracket": "--bracket selects SPRT bounds; a null pair has none",
        "threads_b": "--threads-b gives arm B its own thread count; a null pair's arms are identical",
        "base_ms_b": "--base-ms-b gives arm B its own clock; a null pair's arms are identical",
        "increment_ms_b": "--increment-ms-b gives arm B its own clock; a null pair's arms are identical",
        "config_group": "--config-group names a tune surface",
        "ceiling": "--ceiling is a tune's ceiling",
        "first_checkpoint": "--first-checkpoint is a tune's",
        "checkpoint_every": "--checkpoint-every is a tune's",
        "window": "--window is a tune's read",
        "games_per_iteration": "--games-per-iteration is a tune's",
        "allow_short_run": "--allow-short-run is a tune smoke's",
    },
    "spsa": {
        "max_pairs": "--max-pairs caps an SPRT; a tune is sized by --ceiling",
        "games": "--games sizes a fixed match; a tune is sized by --ceiling",
        "bracket": "--bracket selects SPRT bounds; a tune has none",
        "engine_a": "a tune has one engine: pass --engine",
        "engine_b": "a tune has one engine: pass --engine",
        "threads_b": "--threads-b gives arm B its own thread count; a tune has one engine",
        "base_ms_b": "--base-ms-b gives arm B its own clock; a tune has one engine",
        "increment_ms_b": "--increment-ms-b gives arm B its own clock; a tune has one engine",
    },
    "gauntlet": {
        "max_pairs": "--max-pairs caps an SPRT",
        "bracket": "--bracket selects SPRT bounds",
        "config_group": "--config-group names a tune surface",
        "ceiling": "--ceiling is a tune's ceiling",
        "first_checkpoint": "--first-checkpoint is a tune's",
        "checkpoint_every": "--checkpoint-every is a tune's",
        "window": "--window is a tune's read",
        "games_per_iteration": "--games-per-iteration is a tune's",
        "allow_short_run": "--allow-short-run is a tune smoke's",
        "engine_a": "gauntlet participants are passed via --extra-arg",
        "engine_b": "gauntlet participants are passed via --extra-arg",
        "threads_b": "--threads-b gives arm B its own thread count; gauntlet participants carry their own",
        "base_ms_b": "--base-ms-b gives arm B its own clock; a gauntlet has one clock",
        "increment_ms_b": "--increment-ms-b gives arm B its own clock; a gauntlet has one clock",
    },
}


def build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--mode", choices=("sprt", "match", "calibrate", "spsa", "gauntlet"), default="sprt")
    ap.add_argument("--bracket", choices=("default", "removal", "repair", "wide"), default=None)
    ap.add_argument("--engine-a", default=None)
    ap.add_argument("--engine-b", default=None)
    ap.add_argument("--engine", default=None)
    ap.add_argument("--name-a", default="New")
    ap.add_argument("--name-b", default="Base")
    ap.add_argument("--dir", required=True, dest="run_dir")
    ap.add_argument("--max-pairs", type=int, default=None)
    ap.add_argument("--games", type=int, default=None)
    ap.add_argument("--config-group", default=None)
    ap.add_argument("--ceiling", type=int, default=None)
    ap.add_argument("--first-checkpoint", type=int, default=None)
    ap.add_argument("--checkpoint-every", type=int, default=None)
    ap.add_argument("--window", type=int, default=None)
    ap.add_argument("--games-per-iteration", type=int, default=None)
    ap.add_argument("--allow-short-run", action="store_true", default=False)
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--option-a", action="append", default=[], dest="options_a")
    ap.add_argument("--option-b", action="append", default=[], dest="options_b")
    ap.add_argument("--hash", type=int, default=64, dest="hash_mb")
    ap.add_argument("--threads", type=int, default=1)
    ap.add_argument("--threads-b", type=int, default=None)
    ap.add_argument("--base-ms", type=int, default=3000)
    ap.add_argument("--increment-ms", type=int, default=30)
    ap.add_argument("--base-ms-b", type=int, default=None)
    ap.add_argument("--increment-ms-b", type=int, default=None)
    ap.add_argument("--margin-ms", type=int, default=20)
    ap.add_argument("--nodes", type=int, default=None)
    ap.add_argument("--nodes-b", type=int, default=None)
    ap.add_argument("--movetime-ms", type=int, default=None)
    ap.add_argument("--movetime-ms-b", type=int, default=None)
    ap.add_argument("--foreign-b", action="store_true", default=False)
    ap.add_argument("--concurrency", type=int, default=0)
    ap.add_argument("--expect-revision", default="")
    ap.add_argument("--expect-bench", type=int, action="append", default=[])
    ap.add_argument("--allow-dirty-tree", action="store_true", default=False)
    ap.add_argument("--categorical-tune-build", action="store_true", default=False)
    ap.add_argument("--allow-busy-host", action="store_true", default=False)
    ap.add_argument("--dry-run", "--setup-only", action="store_true", default=False, dest="dry_run")
    ap.add_argument("--max-host-busy-percent", type=float, default=15.0)
    ap.add_argument("--time-loss-rate-ceiling", type=float, default=0.5)
    ap.add_argument("--extra-arg", action="append", default=[], dest="extra_args")
    ap.add_argument("--run-file", default="")
    ap.add_argument("--book", type=pathlib.Path, default=hc.DEFAULT_BOOK)
    ap.add_argument("--cli-path", type=pathlib.Path, default=hc.DEFAULT_COLOSSEUM_CLI)
    ap.add_argument("--pin-path", type=pathlib.Path, default=hc.DEFAULT_COLOSSEUM_PIN)
    ap.add_argument("--config-dir", type=pathlib.Path, default=TOOLS_DIR / "spsa_configs")
    return ap


def split_options(items: list[str]) -> list[str]:
    out: list[str] = []
    for item in items:
        for part in item.split(","):
            cleaned = part.strip().strip('"')
            if cleaned:
                out.append(cleaned)
    return out


def side_options(own: list[str], hash_mb: int, side_threads: int) -> list[str]:
    shared = [f"Hash={hash_mb}", f"Threads={side_threads}"]
    own_names = {hc.normalize_option_name(item.split("=", 1)[0]) for item in own}
    return [opt for opt in shared if hc.normalize_option_name(opt.split("=", 1)[0]) not in own_names] + list(own)


def check_mode_arguments(args: argparse.Namespace) -> dict[str, Any]:
    mode = args.mode
    ignored = []
    for field, why in MODE_IGNORES[mode].items():
        val = getattr(args, field)
        if val is not None and val is not False:
            ignored.append((field, why))
    if ignored:
        names = ", ".join(name for name, _ in ignored)
        raise hc.HarnessError(
            f"--mode {mode} ignores: {names}. {ignored[0][1]}. Remove the option or change --mode."
        )

    bracket = args.bracket or "default"
    threads_b = args.threads_b if args.threads_b is not None else args.threads
    base_ms_b = args.base_ms_b if args.base_ms_b is not None else args.base_ms
    increment_ms_b = args.increment_ms_b if args.increment_ms_b is not None else args.increment_ms
    clock_odds = (base_ms_b != args.base_ms) or (increment_ms_b != args.increment_ms)

    nodes = args.nodes or 0
    movetime_ms = args.movetime_ms or 0
    if clock_odds and nodes > 0:
        raise hc.HarnessError("--base-ms-b/--increment-ms-b set a clock; a fixed-node read (--nodes) has none.")
    for field in ("movetime_ms", "movetime_ms_b", "nodes_b", "foreign_b"):
        val = getattr(args, field)
        if val is not None and val is not False and mode != "match":
            raise hc.HarnessError(f"--{field.replace('_', '-')} is for --mode match only.")
    if args.nodes_b is not None and nodes <= 0:
        raise hc.HarnessError("--nodes-b needs --nodes for arm A.")
    if args.movetime_ms_b is not None and movetime_ms <= 0:
        raise hc.HarnessError("--movetime-ms-b needs --movetime-ms for arm A.")
    if movetime_ms > 0 and nodes > 0:
        raise hc.HarnessError("--movetime-ms and --nodes cannot be combined.")
    if clock_odds and movetime_ms > 0:
        raise hc.HarnessError("--base-ms-b/--increment-ms-b set a clock; --movetime-ms has none.")
    if nodes > 0 and mode != "match":
        raise hc.HarnessError("--nodes is for --mode match only.")

    arm_b_nodes = args.nodes_b if args.nodes_b is not None else nodes
    arm_b_movetime_ms = args.movetime_ms_b if args.movetime_ms_b is not None else movetime_ms
    limit_odds = clock_odds or (arm_b_nodes != nodes) or (arm_b_movetime_ms != movetime_ms)

    if mode in TWO_ARM_MODES:
        if not args.engine_a or not args.engine_b:
            raise hc.HarnessError(f"--mode {mode} needs --engine-a and --engine-b.")
        if args.name_a == args.name_b:
            raise hc.HarnessError(f"--name-a and --name-b are both '{args.name_a}'; arms need distinct names.")
    if mode == "sprt" and (args.max_pairs is None or args.max_pairs <= 0):
        raise hc.HarnessError("--max-pairs is required for a gate: the finite cap belongs to the registration.")
    if mode == "match" and args.games is not None and (args.games < 2 or args.games % 2 != 0):
        raise hc.HarnessError("--games must be a positive even number.")

    first_cp = args.first_checkpoint if args.first_checkpoint is not None else RULE7C_PRODUCTION["first_checkpoint"]
    every_cp = args.checkpoint_every if args.checkpoint_every is not None else RULE7C_PRODUCTION["checkpoint_every"]
    window = args.window if args.window is not None else RULE7C_PRODUCTION["window"]
    gpi = args.games_per_iteration if args.games_per_iteration is not None else RULE7C_PRODUCTION["games_per_iteration"]
    checkpoints: list[int] = []
    if mode == "spsa":
        if not args.engine:
            raise hc.HarnessError("--mode spsa needs --engine (the tune build).")
        if not args.config_group:
            raise hc.HarnessError("--config-group is required: name a registered surface in tools/spsa_configs.")
        if args.ceiling is None or args.ceiling <= 0:
            raise hc.HarnessError("--ceiling is required: the registered ceiling in iterations (Rule 7c).")
        if not args.allow_short_run:
            for key, actual in (
                ("first_checkpoint", first_cp),
                ("checkpoint_every", every_cp),
                ("window", window),
                ("games_per_iteration", gpi),
            ):
                if actual != RULE7C_PRODUCTION[key]:
                    raise hc.HarnessError(
                        f"Rule 7c production shape has {key}={RULE7C_PRODUCTION[key]}, not {actual}; "
                        "pass --allow-short-run for an instrument smoke only."
                    )
            if args.concurrency not in (0, 15):
                raise hc.HarnessError(
                    f"Rule 7c production shape plays 15 slots, not --concurrency {args.concurrency}; "
                    "pass --allow-short-run for an instrument smoke only."
                )
        if args.ceiling < first_cp or first_cp < window or every_cp < 1 or window < 1 or gpi < 2:
            raise hc.HarnessError("A tune needs window <= first_checkpoint <= ceiling and games_per_iteration >= 2.")
        k = first_cp
        while k < args.ceiling:
            checkpoints.append(k)
            k += every_cp
        checkpoints.append(args.ceiling)

    if mode == "gauntlet" and not args.extra_args:
        raise hc.HarnessError("--mode gauntlet needs participants, labels and ratings in --extra-arg.")

    return {
        "bracket": bracket,
        "threads_b": threads_b,
        "base_ms_b": base_ms_b,
        "increment_ms_b": increment_ms_b,
        "clock_odds": clock_odds,
        "nodes": nodes,
        "arm_b_nodes": arm_b_nodes,
        "movetime_ms": movetime_ms,
        "arm_b_movetime_ms": arm_b_movetime_ms,
        "limit_odds": limit_odds,
        "first_checkpoint": first_cp,
        "checkpoint_every": every_cp,
        "window": window,
        "games_per_iteration": gpi,
        "checkpoints": checkpoints,
    }


def validate_resolved_policy(
    dry: dict[str, Any],
    *,
    args: argparse.Namespace,
    cfg: dict[str, Any],
    book: pathlib.Path,
    seed: int,
    expected_concurrency: int,
    game_cpus: list[int],
) -> tuple[list[str], str, list[int]]:
    resolved = dry["resolved_configuration"]
    violations: list[str] = []
    mode = args.mode
    expected_cmd = "tournament" if mode == "gauntlet" else mode
    if dry.get("command") != expected_cmd:
        violations.append(f"resolved command is '{dry.get('command')}', expected '{expected_cmd}'")

    adjudication = resolved.get("adjudication") or {}
    for rule in ("draw", "resign", "max_moves"):
        if adjudication.get(rule) is not None:
            violations.append(f"adjudication.{rule} is set; Manta plays games out (ADR-0071, natural-v1)")

    controls = [
        (field, resolved[field])
        for field in ("engine_a_time_control", "engine_b_time_control", "engine_time_control", "time_control")
        if field in resolved
    ]
    if not controls:
        violations.append("the resolved configuration states no time control")
    for name, control in controls:
        ctrl = control.get("control") or {}
        kind = next(iter(ctrl.keys()), "")
        side_b = name == "engine_b_time_control"
        if cfg["nodes"] > 0:
            expected_nodes = cfg["arm_b_nodes"] if side_b else cfg["nodes"]
            if kind != "Nodes":
                violations.append(f"{name} is '{kind}', expected fixed nodes ({expected_nodes})")
            elif int(ctrl["Nodes"]["nodes"]) != expected_nodes:
                violations.append(f"{name} is {ctrl['Nodes']['nodes']} nodes, expected {expected_nodes}")
        elif cfg["movetime_ms"] > 0:
            expected_ms = cfg["arm_b_movetime_ms"] if side_b else cfg["movetime_ms"]
            if kind != "PerMove":
                violations.append(f"{name} is '{kind}', expected fixed movetime {expected_ms} ms")
            elif int(ctrl["PerMove"]["ms"]) != expected_ms:
                violations.append(f"{name} is {ctrl['PerMove']['ms']} ms, expected {expected_ms}")
        else:
            expected_base = cfg["base_ms_b"] if side_b else args.base_ms
            expected_inc = cfg["increment_ms_b"] if side_b else args.increment_ms
            if kind != "Increment":
                violations.append(f"{name} is '{kind}', expected Increment {expected_base}+{expected_inc} ms")
            else:
                if int(ctrl["Increment"]["base_ms"]) != expected_base:
                    violations.append(f"{name} base is {ctrl['Increment']['base_ms']} ms, expected {expected_base}")
                if int(ctrl["Increment"]["inc_ms"]) != expected_inc:
                    violations.append(f"{name} increment is {ctrl['Increment']['inc_ms']} ms, expected {expected_inc}")
        if int(control.get("margin_ms", -1)) != args.margin_ms:
            violations.append(f"{name} margin is {control.get('margin_ms')} ms, expected {args.margin_ms}")

    option_sets = [
        (field, resolved[field]["options"])
        for field in ("engine_a", "engine_b", "engine")
        if field in resolved and isinstance(resolved[field], dict) and "options" in resolved[field]
    ]
    syzygy_by_side: dict[str, str] = {}
    for name, opts in option_sets:
        h_val = opts.get("Hash", {}).get("value")
        t_val = opts.get("Threads", {}).get("value")
        if h_val is None or int(h_val) != args.hash_mb:
            violations.append(f"{name} Hash is {h_val}, expected {args.hash_mb}")
        expected_threads = cfg["threads_b"] if name == "engine_b" else args.threads
        if t_val is None or int(t_val) != expected_threads:
            violations.append(f"{name} Threads is {t_val}, expected {expected_threads}")
        syz = opts.get("SyzygyPath", {}).get("value")
        syzygy_by_side[name] = "" if syz is None else str(syz)

    syzygy_paths = sorted(set(syzygy_by_side.values()))
    syzygy_record = "none"
    if len(syzygy_paths) > 1:
        sides_str = ", ".join(f"{k}='{v}'" for k, v in sorted(syzygy_by_side.items()))
        violations.append(f"SyzygyPath differs between sides ({sides_str})")
    elif len(syzygy_paths) == 1 and syzygy_paths[0]:
        wdl_files = 0
        dtz_files = 0
        for folder in [p.strip() for p in syzygy_paths[0].split(os.pathsep) if p.strip()]:
            p = pathlib.Path(folder)
            if p.is_dir():
                wdl_files += len(list(p.glob("*.rtbw")))
                dtz_files += len(list(p.glob("*.rtbz")))
        if wdl_files == 0:
            violations.append(f"SyzygyPath '{syzygy_paths[0]}' holds no .rtbw tables")
        syzygy_record = f"{syzygy_paths[0]} ({wdl_files} WDL, {dtz_files} DTZ files)"

    if mode == "gauntlet":
        participants = resolved.get("plan", {}).get("participants") or []
        if len(participants) < 2:
            violations.append(f"gauntlet plan names {len(participants)} participant(s)")
        for entry in participants:
            launch = entry.get("participant", {}).get("launch", {})
            h_val = (launch.get("options") or {}).get("Hash", {}).get("value")
            if str(h_val) != str(args.hash_mb):
                violations.append(
                    f"participant '{launch.get('label')}' Hash is '{h_val}', expected {args.hash_mb}"
                )

    openings = resolved.get("openings") or {}
    resolved_book = pathlib.Path(openings.get("path", "")).resolve() if openings.get("path") else None
    if resolved_book != book.resolve():
        violations.append(f"book is '{openings.get('path')}', expected '{book}'")
    if str(openings.get("order")) != "Random":
        violations.append(f"opening order is '{openings.get('order')}', expected Random")
    if openings.get("wrap"):
        violations.append("openings wrap; a run must not replay its own book")

    execution = resolved.get("execution") or {}
    if int(execution.get("concurrency", -1)) != expected_concurrency:
        violations.append(f"concurrency is {execution.get('concurrency')}, expected {expected_concurrency}")

    cores_per_game = int((execution.get("allocation") or {}).get("cores_per_game", 1))
    max_threads = max(args.threads, cfg["threads_b"])
    if max_threads > 1 and cores_per_game < max_threads:
        violations.append(
            f"cores_per_game is {cores_per_game} for Threads {max_threads}; pass --extra-arg --cores-per-game --extra-arg {max_threads}"
        )

    if str(resolved.get("engine_processes")) != "per-slot":
        violations.append(f"engine_processes is '{resolved.get('engine_processes')}', expected 'per-slot'")
    if int(resolved.get("master_seed", -1)) != seed:
        violations.append(f"resolved seed is {resolved.get('master_seed')}, expected {seed}")

    if mode == "sprt":
        design = resolved.get("design") or {}
        if str((design.get("parameters") or {}).get("model")) != "normalized":
            violations.append(f"SPRT model is '{(design.get('parameters') or {}).get('model')}', expected normalized")
        if int(design.get("max_pairs", -1)) != args.max_pairs:
            violations.append(f"cap is {design.get('max_pairs')} pairs, expected {args.max_pairs}")

    if mode == "spsa":
        settings = resolved.get("settings") or {}
        if int(settings.get("iterations", -1)) != args.ceiling:
            violations.append(f"tune horizon is {settings.get('iterations')}, expected {args.ceiling}")
        if int(settings.get("games_per_iteration", -1)) != cfg["games_per_iteration"]:
            violations.append(
                f"games_per_iteration is {settings.get('games_per_iteration')}, expected {cfg['games_per_iteration']}"
            )
        if abs(float(resolved.get("r_end", 0.0)) - 0.00155) > 1e-12:
            violations.append(f"r_end is {resolved.get('r_end')}, expected Rule 7c's 0.00155")
        if resolved.get("final_window_percent") is not None:
            violations.append("final_window_percent is set; Rule 7c theta is a checkpoint's centres")
        if (resolved.get("tune") or {}).get("seeded_from"):
            violations.append("resolved tune is seeded_from another run; Rule 7c requires one continuous run")

    slot_cpus_set: set[int] = set()
    for slot in execution.get("slots") or []:
        for side in ("engine_a", "engine_b", "engine"):
            if side in slot and isinstance(slot[side], dict):
                for cpu in (slot[side].get("allocation") or {}).get("cpus") or []:
                    slot_cpus_set.add(int(cpu["number"]))
    slot_cpus = sorted(slot_cpus_set)
    physical_cpus = [c for c in slot_cpus if c % 2 == 0]
    off_game = [c for c in physical_cpus if c not in game_cpus]
    if slot_cpus and off_game:
        violations.append(f"slots use physical cores outside game-core set ({off_game}); CPU 0 is reserved for OS")

    placement = execution.get("placement_policy") or {}
    pmode = str(placement.get("mode", ""))
    if pmode == "auto":
        if int(placement.get("headroom_physical_cores", 0)) < 1:
            violations.append("placement leaves no physical core of headroom")
    elif pmode == "explicit":
        listed = sorted({int(c["number"]) for c in placement.get("cpus") or []})
        not_game = [c for c in listed if c not in game_cpus]
        if not_game:
            violations.append(f"explicit placement names CPUs outside game-core set ({not_game})")
        free_game = [c for c in game_cpus if c not in slot_cpus]
        if len(free_game) < 1:
            violations.append("explicit placement leaves no game core free as headroom")
    else:
        violations.append(f"placement is '{pmode}', expected auto or explicit")

    return violations, syzygy_record, slot_cpus


def run_colosseum(args: argparse.Namespace) -> int:
    options_a = split_options(args.options_a)
    options_b = split_options(args.options_b)
    cfg = check_mode_arguments(args)
    mode = args.mode

    print("\nPreflight:")
    host_state = hc.assert_host_idle(
        max_busy_percent=args.max_host_busy_percent,
        allow_busy=args.allow_busy_host,
    )
    cli = hc.assert_colosseum_cli(args.cli_path, args.pin_path)

    run_file_defaults = {
        "sprt": TOOLS_DIR / "colosseum" / f"sprt-{cfg['bracket']}.toml",
        "match": TOOLS_DIR
        / "colosseum"
        / (
            "match-fixed-nodes.toml"
            if cfg["nodes"] > 0
            else "match-fixed-movetime.toml"
            if cfg["movetime_ms"] > 0
            else "match-fixed.toml"
        ),
        "calibrate": TOOLS_DIR / "colosseum" / "calibrate-null.toml",
        "spsa": args.config_dir / "colosseum" / f"{args.config_group}.run.toml",
        "gauntlet": TOOLS_DIR / "colosseum" / "gauntlet.toml",
    }
    run_file = pathlib.Path(args.run_file) if args.run_file else run_file_defaults[mode]
    if not run_file.is_file():
        raise hc.HarnessError(f"Run file not found: {run_file}")
    run_file = run_file.resolve()

    engines: list[dict[str, Any]] = []
    if mode in TWO_ARM_MODES:
        engines = [
            {"path": pathlib.Path(args.engine_a), "label": args.name_a, "options": options_a},
            {"path": pathlib.Path(args.engine_b), "label": args.name_b, "options": options_b},
        ]
    elif mode == "spsa":
        engines = [{"path": pathlib.Path(args.engine), "label": "tune", "options": []}]

    for arm in engines:
        if not arm["path"].is_file():
            raise hc.HarnessError(f"Not found: {arm['path']}")
        arm["path"] = arm["path"].resolve()
    if not args.book.is_file():
        raise hc.HarnessError(f"Not found: {args.book}")
    book = args.book.resolve()

    if args.categorical_tune_build:
        if mode != "match":
            raise hc.HarnessError("--categorical-tune-build is for --mode match only.")
        if engines[0]["path"] != engines[1]["path"]:
            raise hc.HarnessError("--categorical-tune-build requires ONE binary on both sides.")
        if "|".join(options_a) == "|".join(options_b):
            raise hc.HarnessError("--categorical-tune-build needs the two sides to differ by UCI options.")
        print("  Categorical A/B on one tune build: PGO-gate rule waived and recorded.")

    manifests: dict[str, dict[str, Any] | None] = {}
    foreign_label = args.name_b if args.foreign_b else None
    foreign_id_name: str | None = None
    for arm in engines:
        sidecar = arm["path"].with_suffix(".json")
        has_sidecar = sidecar.is_file()
        if arm["label"] == foreign_label:
            if has_sidecar:
                raise hc.HarnessError(f"--foreign-b declared, but {arm['label']} has a sidecar ({sidecar}).")
            foreign_id_name = hc.get_engine_id_name(arm["path"])
            manifests[arm["label"]] = None
            print(f"  {arm['label']} is a foreign arm: SHA-256 {hc.file_sha256(arm['path'])}, id name '{foreign_id_name}'.")
            continue
        if not has_sidecar and mode in ("sprt", "match"):
            raise hc.HarnessError(
                f"NO SIDECAR - {arm['label']} ({arm['path']}) has none. Rebuild with tools/build_test.ps1; "
                "a foreign engine in a fixed match is arm B with --foreign-b."
            )
        kind = "tune" if (mode == "spsa" or args.categorical_tune_build) else "gate"
        manifests[arm["label"]] = hc.assert_engine_provenance(
            arm["path"],
            arm["label"],
            kind=kind,
            require_manifest=(mode == "spsa"),
            require_binary_hash=(mode == "spsa"),
            allow_dirty_tree=args.allow_dirty_tree,
            expect_revision=args.expect_revision,
        )

    if args.expect_bench:
        bench_arms = [arm for arm in engines if arm["label"] != foreign_label]
        if len(args.expect_bench) != len(bench_arms):
            raise hc.HarnessError(
                f"--expect-bench takes one fingerprint per sidecar arm; {len(bench_arms)} arm(s), "
                f"{len(args.expect_bench)} given."
            )
        for arm, expected in zip(bench_arms, args.expect_bench):
            manifest = manifests[arm["label"]]
            if not manifest:
                raise hc.HarnessError(f"--expect-bench given but {arm['label']} has no sidecar.")
            actual = int(manifest.get("bench_nodes") or 0)
            if actual != expected:
                raise hc.HarnessError(
                    f"WRONG FINGERPRINT - {arm['label']} benched {actual}, not the registered {expected}."
                )
        print(f"  Bench fingerprints match registration: {', '.join(map(str, args.expect_bench))}")

    if args.foreign_b:
        print(f"  Build flavor and compiler equality not checkable: {args.name_b} is foreign.")
    elif mode in TWO_ARM_MODES:
        hc.assert_engine_arm_equality(manifests, args.name_a, args.name_b)

    if mode in TWO_ARM_MODES:
        sha_a = hc.file_sha256(engines[0]["path"])
        sha_b = hc.file_sha256(engines[1]["path"])
        if mode == "calibrate" and sha_a != sha_b:
            raise hc.HarnessError("A null pair requires byte-identical engine binaries (SHA-256 differs).")
        if mode != "calibrate" and sha_a == sha_b:
            if "|".join(options_a) == "|".join(options_b) and cfg["threads_b"] == args.threads and not cfg["limit_odds"]:
                raise hc.HarnessError(
                    "Identical binaries AND options require --mode calibrate; an SPRT centred on zero is invalid."
                )
            print("  NOTE: one binary on both sides, differing only by UCI options, threads or limits.")

    advertised: dict[str, list[hc.UciOption]] = {}
    for idx, arm in enumerate(engines):
        details = hc.get_engine_uci_options(arm["path"])
        advertised[arm["label"]] = details
        hc.assert_advertised_options(details, arm["options"], arm["label"])
        arm_threads = cfg["threads_b"] if idx == 1 else args.threads
        hc.assert_advertised_options(details, [f"Hash={args.hash_mb}", f"Threads={arm_threads}"], arm["label"])

    surface_files: list[pathlib.Path] = []
    if mode == "spsa":
        surface_path = args.config_dir / f"config_{args.config_group}.json"
        fixed_path = args.config_dir / f"fixed_{args.config_group}.json"
        if not surface_path.is_file():
            raise hc.HarnessError(f"Config not found: {surface_path}")
        surface = json.loads(surface_path.read_text(encoding="utf-8"))
        fixed = json.loads(fixed_path.read_text(encoding="utf-8")) if fixed_path.is_file() else None
        tuned = hc.assert_tune_surface(
            advertised["tune"],
            surface,
            args.ceiling,
            engines[0]["path"].name,
            fixed=fixed,
            rule7c=True,
        )
        print(f"  Tune surface verified: {len(tuned)} coordinates at ceiling N = {args.ceiling}")
        if run_file.name != f"{args.config_group}.run.toml":
            raise hc.HarnessError(f"A tune's run file is {args.config_group}.run.toml, not {run_file.name}.")
        surface_dir = run_file.parent
        chk = subprocess.run(
            [
                sys.executable,
                str(TOOLS_DIR / "spsa_config_to_colosseum.py"),
                args.config_group,
                "--rule7c",
                "--ceiling",
                str(args.ceiling),
                "--configs",
                str(args.config_dir),
                "--out",
                str(surface_dir),
                "--check",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        if chk.returncode != 0:
            raise hc.HarnessError(
                f"Colosseum surface for '{args.config_group}' in {surface_dir} is stale or missing: "
                f"{chk.stderr.strip() or chk.stdout.strip()}"
            )
        surface_files = [surface_path]
        if fixed_path.is_file():
            surface_files.append(fixed_path)
        surface_files.append(surface_dir / f"{args.config_group}.tune.toml")

    run_dir = pathlib.Path(args.run_dir).resolve()
    existing_cfg = run_dir / "resolved-config.json"
    seed = args.seed
    if existing_cfg.is_file():
        existing_seed = int(json.loads(existing_cfg.read_text(encoding="utf-8"))["master_seed"])
        if seed == 0:
            seed = existing_seed
            print(f"  Resuming {run_dir} at its recorded seed {seed}")
        elif seed != existing_seed:
            raise hc.HarnessError(
                f"{run_dir} holds a run at seed {existing_seed}; --seed {seed} would be refused on resume."
            )
    seed = hc.choose_seed(seed)

    expected_concurrency = args.concurrency if args.concurrency > 0 else (15 if mode == "spsa" else 14)
    cmd_args: list[str] = ["--run-file", str(run_file)]
    if mode == "gauntlet":
        cmd_args += ["tournament", "run"]
    if mode == "sprt":
        cmd_args += [str(engines[0]["path"]), str(engines[1]["path"]), "--max-pairs", str(args.max_pairs)]
    elif mode in ("match", "calibrate"):
        cmd_args += [str(engines[0]["path"]), str(engines[1]["path"])]
        if args.games is not None and args.games > 0:
            cmd_args += ["--games", str(args.games)]
    elif mode == "spsa":
        cmd_args += [
            str(engines[0]["path"]),
            "--iterations",
            str(args.ceiling),
            "--games-per-iteration",
            str(cfg["games_per_iteration"]),
        ]

    if mode in TWO_ARM_MODES:
        cmd_args += ["--a-label", args.name_a, "--b-label", args.name_b]
    if mode not in ("spsa", "gauntlet"):
        for opt in side_options(options_a, args.hash_mb, args.threads):
            cmd_args += ["--a-option", opt]
        for opt in side_options(options_b, args.hash_mb, cfg["threads_b"]):
            cmd_args += ["--b-option", opt]
    if args.concurrency > 0:
        cmd_args += ["--concurrency", str(args.concurrency)]
    if cfg["nodes"] > 0:
        cmd_args += ["--a-nodes", str(cfg["nodes"]), "--b-nodes", str(cfg["arm_b_nodes"])]
    if cfg["movetime_ms"] > 0:
        cmd_args += ["--a-movetime-ms", str(cfg["movetime_ms"]), "--b-movetime-ms", str(cfg["arm_b_movetime_ms"])]
    if cfg["clock_odds"]:
        cmd_args += ["--b-base-ms", str(cfg["base_ms_b"]), "--b-increment-ms", str(cfg["increment_ms_b"])]
    cmd_args += ["--seed", str(seed), "--dir", str(run_dir)]
    cmd_args += list(args.extra_args)

    results_dir = REPO_ROOT / "local" / "tools" / "results"
    results_dir.mkdir(parents=True, exist_ok=True)
    stamp = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
    label = run_dir.name
    dry_path = results_dir / f"colosseum_{mode}_{label}_{stamp}.dry-run.json"
    manifest_path = results_dir / f"colosseum_{mode}_{label}_{stamp}.manifest.txt"
    log_path = results_dir / f"colosseum_{mode}_{label}_{stamp}.log"

    dry_proc = subprocess.run(
        [str(cli.path), *cmd_args, "--dry-run", "--json"],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )
    if dry_proc.stderr.strip():
        print(f"  Runner: {dry_proc.stderr.strip()}")
    dry_path.write_text(dry_proc.stdout, encoding="utf-8")
    if dry_proc.returncode != 0:
        raise hc.HarnessError(
            f"colosseum-cli refused the dry run (exit {dry_proc.returncode}): "
            f"{dry_proc.stderr.strip() or dry_proc.stdout.strip()}; nothing was played."
        )
    dry = json.loads(dry_proc.stdout)
    game_cpus = [c.cpu for c in hc.get_game_cpus()]
    violations, syzygy_record, slot_cpus = validate_resolved_policy(
        dry,
        args=args,
        cfg=cfg,
        book=book,
        seed=seed,
        expected_concurrency=expected_concurrency,
        game_cpus=game_cpus,
    )
    if violations:
        for v in violations:
            print(f"  POLICY: {v}", file=sys.stderr)
        raise hc.HarnessError(
            f"The resolved configuration is not Manta's policy ({len(violations)} field(s): "
            f"{'; '.join(violations)}). Dry run: {dry_path}"
        )
    print("  Resolved configuration matches policy in every checked field.")

    resolved = dry["resolved_configuration"]
    repo_sha_proc = subprocess.run(
        ["git", "-C", str(REPO_ROOT), "rev-parse", "HEAD"], capture_output=True, text=True, check=False
    )
    repo_sha = repo_sha_proc.stdout.strip() if repo_sha_proc.returncode == 0 else "n/a"
    repo_dirty = bool(
        subprocess.run(
            ["git", "-C", str(REPO_ROOT), "status", "--porcelain"], capture_output=True, text=True, check=False
        ).stdout.strip()
    )

    if cfg["nodes"] > 0:
        clock_text = (
            f"A {cfg['nodes']}, B {cfg['arm_b_nodes']} nodes/move (fixed nodes)"
            if cfg["arm_b_nodes"] != cfg["nodes"]
            else f"{cfg['nodes']} nodes/move (fixed nodes)"
        )
    elif cfg["movetime_ms"] > 0:
        clock_text = (
            f"A {cfg['movetime_ms']}ms, B {cfg['arm_b_movetime_ms']}ms/move (fixed movetime)"
            if cfg["arm_b_movetime_ms"] != cfg["movetime_ms"]
            else f"{cfg['movetime_ms']}ms/move (fixed movetime)"
        )
    elif cfg["clock_odds"]:
        clock_text = f"A {args.base_ms}ms + {args.increment_ms}ms, B {cfg['base_ms_b']}ms + {cfg['increment_ms_b']}ms"
    else:
        clock_text = f"{args.base_ms}ms + {args.increment_ms}ms"

    lines = [
        f"mode:             {mode}" + (f" ({cfg['bracket']} bracket)" if mode == "sprt" else ""),
        f"run_file:         {run_file}",
        f"run_file_sha256:  {hc.file_sha256(run_file)}",
        f"run_directory:    {run_dir}",
    ]
    for arm in engines:
        m = manifests[arm["label"]]
        lines += [
            f"engine_{arm['label']}:  {arm['path']}",
            f"  sha256:         {hc.file_sha256(arm['path'])}",
            f"  git_sha:        {m.get('git_sha') if m else 'unknown (no sidecar)'}",
            f"  git_dirty:      {m.get('git_dirty') if m else 'unknown'}",
            f"  flavor:         {m.get('flavor') if m else 'unknown'}",
            f"  compiler:       {hc.manifest_compiler(m) if m else 'unknown'}",
            f"  bench_nodes:    {m.get('bench_nodes') if m else 'unknown'}",
            f"  options:        {' '.join(arm['options']) if arm['options'] else '(none)'}",
        ]
        if arm["label"] == foreign_label:
            lines.append(f"  id_name:        {foreign_id_name}")
            lines.append("  foreign:        yes (--foreign-b)")
    for sf in surface_files:
        lines.append(f"surface:          {sf}")
        lines.append(f"  sha256:         {hc.file_sha256(sf)}")
    lines += [
        f"expect_revision:  {args.expect_revision or '(not constrained)'}",
        f"expect_bench:     {', '.join(map(str, args.expect_bench)) if args.expect_bench else '(not constrained)'}",
        f"repo_revision:    {repo_sha}",
        f"repo_dirty:       {repo_dirty}",
        f"runner:           {cli.path}",
        f"runner_version:   {cli.version}",
        f"runner_sha256:    {cli.sha256}",
        f"runner_revision:  {cli.pin['revision']}",
        f"syzygy:           {syzygy_record}",
        f"book:             {book}",
        f"book_sha256:      {hc.file_sha256(book)}",
        f"opening_order:    {resolved['openings']['order']}",
        f"opening_seed:     {seed}",
        f"time_control:     {clock_text}; margin {args.margin_ms}ms",
        "adjudication:     none (natural-v1; games play to a rules result)",
        f"hash_mb:          {args.hash_mb}",
        f"threads:          {('A ' + str(args.threads) + ', B ' + str(cfg['threads_b'])) if cfg['threads_b'] != args.threads else args.threads}",
        f"concurrency:      {resolved['execution']['concurrency']}",
        f"slot_cpus:        {','.join(map(str, slot_cpus))}",
    ]
    if mode == "sprt":
        d = resolved["design"]["parameters"]
        lines.append(f"test_design:      SPRT elo0={d['elo0']} elo1={d['elo1']} alpha={d['alpha']} beta={d['beta']} model={d['model']}")
        lines.append(f"game_budget:      {int(resolved['design']['max_pairs']) * 2} games ({resolved['design']['max_pairs']} pairs)")
    if mode == "spsa":
        lines.append(f"tune_surface:     {args.config_group}, {len(resolved['tune']['parameters'])} coordinates")
        lines.append(f"tune_ceiling:     {args.ceiling} iterations x {cfg['games_per_iteration']} games")
        lines.append(f"tune_r_end:       {resolved['r_end']}")
        lines.append(f"tune_checkpoints: {', '.join(map(str, cfg['checkpoints']))} (window {cfg['window']})")
        lines.append(hc.format_colosseum_rail_warnings(dry.get("rail_warnings")))
    lines += [
        f"host_busy_percent: {'unreadable' if host_state.busy_percent is None else f'{host_state.busy_percent:.1f}'}",
        f"categorical:      {'yes (--categorical-tune-build)' if args.categorical_tune_build else 'no'}",
        f"host_idle_waived: {host_state.waived}" + (f" ({'; '.join(host_state.reasons)})" if host_state.reasons else ""),
        f"dry_run_json:     {dry_path}",
        f"dry_run_sha256:   {hc.file_sha256(dry_path)}",
        f"config_sha256:    {dry.get('config_sha256')}",
        f"command:          {cli.path} {' '.join(cmd_args)}",
        f"started_utc:      {datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%d %H:%M:%SZ')}",
    ]
    manifest_path.write_text("\n".join(lines) + "\n", encoding="utf-8")

    print("\n=======================================================")
    print(f"  Colosseum {mode}" + (f" [{cfg['bracket']}]" if mode == "sprt" else "") + f": {' vs '.join(a['label'] for a in engines)}")
    print(f"  TC: {clock_text}  Margin: {args.margin_ms}ms  Hash: {args.hash_mb}  Conc: {resolved['execution']['concurrency']}")
    print(f"  Adjudication: none    Book: {book.name} (random, seed {seed})")
    print(f"  Runner: {cli.version}, sha256 {cli.sha256[:8]}...")
    print(f"  Manifest: {manifest_path}")
    print(f"  Run dir:  {run_dir}")
    print("=======================================================\n")

    if args.dry_run:
        with manifest_path.open("a", encoding="utf-8") as mf:
            mf.write("dry_run_only:     true (no game was played)\n")
        print(f"Dry run only; no game was played. Resolved configuration: {dry_path}")
        return 0

    if mode == "spsa":
        return _run_spsa_loop(
            cli=cli,
            cmd_args=cmd_args,
            run_dir=run_dir,
            args=args,
            cfg=cfg,
            manifest_path=manifest_path,
            log_path=log_path,
        )

    run_exit = _stream_command([str(cli.path), *cmd_args], log_path, manifest_path)
    record_path = run_dir / "run-record.json"
    if not record_path.is_file():
        with manifest_path.open("a", encoding="utf-8") as mf:
            mf.write(f"exit_code:        {run_exit}\nrun_record:       MISSING\n")
        raise hc.HarnessError(f"colosseum-cli exited {run_exit} and wrote no run-record.json in {run_dir}.")

    record = json.loads(record_path.read_text(encoding="utf-8"))
    fields = {f["label"]: f["value"] for f in (record.get("progress") or {}).get("fields") or []}
    faults_str = fields.get("faults", "(not reported)")
    scored = int((record.get("official_sample") or {}).get("scored_games", 0))

    status = None
    status_failure = None
    try:
        status = hc.get_colosseum_run_status(cli.path, run_dir)
    except hc.HarnessError as exc:
        status_failure = str(exc)

    ptnml = (
        status["durable"]["checkpoint"].get("pentanomial")
        if status and status.get("durable", {}).get("checkpoint")
        else (record.get("official_sample") or {}).get("pentanomial")
    )
    ptnml_str = ", ".join(map(str, ptnml)) if ptnml else ""
    recount_failure = None
    if mode in ("match", "sprt", "calibrate") and (run_dir / "games.pgn").is_file():
        rc = subprocess.run(
            [sys.executable, str(TOOLS_DIR / "diag" / "colosseum_recount.py"), "--json", str(run_dir)],
            capture_output=True,
            text=True,
            check=False,
        )
        try:
            rec = json.loads(rc.stdout)[0]
            if rc.returncode != 0:
                recount_failure = (
                    f"PGN recount ({rec['pentanomial']}, {rec['official_games']} games) disagrees with "
                    f"{rec['recorded_source']} ({rec['recorded_pentanomial']})."
                )
            elif not rec.get("comparable"):
                recount_failure = "Runner recorded no pentanomial to check PGN recount against."
            else:
                ptnml_str += " (recount of games.pgn agrees)"
        except Exception as exc:
            recount_failure = f"colosseum_recount.py failed (exit {rc.returncode}): {exc}"
        if recount_failure:
            ptnml_str += " (RECOUNT FAILED)"

    exit_info = hc.resolve_colosseum_exit(mode, run_exit)
    completion = [
        f"completed_utc:    {datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%d %H:%M:%SZ')}",
        f"exit_code:        {run_exit} ({exit_info.verdict or exit_info.kind})",
        f"run_status:       {record.get('status')}",
        f"scored_games:     {scored}",
        f"completed_pairs:  {(record.get('official_sample') or {}).get('completed_pairs', 0)}",
        f"pentanomial:      {ptnml_str}",
        f"faults:           {faults_str}",
        *hc.format_colosseum_results(record),
    ]
    for artifact in ("result.json", "results.txt", "run-record.json", "games.pgn", "resolved-config.json"):
        p = run_dir / artifact
        if p.is_file():
            completion.append(f"{artifact}_sha256: {hc.file_sha256(p)}")
    with manifest_path.open("a", encoding="utf-8") as mf:
        mf.write("\n".join(completion) + "\n")

    if exit_info.kind == "cancelled":
        raise hc.HarnessError(f"Run cancelled with {scored} games scored. Resume with --dir {run_dir}.")
    if exit_info.kind == "invalid":
        raise hc.HarnessError(f"Runner invalidated the run under its fault policy (exit {run_exit}). See {run_dir}.")
    if exit_info.kind != "outcome":
        raise hc.HarnessError(f"colosseum-cli exited {run_exit} ({exit_info.kind}). See {log_path} and {run_dir}.")
    if status_failure:
        raise hc.HarnessError(status_failure)
    assert status is not None
    if (status.get("durable", {}).get("journal") or {}).get("refused"):
        raise hc.HarnessError(f"Run journal does not match checkpoint. See {run_dir}.")
    if recount_failure:
        raise hc.HarnessError(f"{recount_failure} See {run_dir}.")

    hc.assert_colosseum_run_faults(status, scored, args.time_loss_rate_ceiling, run_dir)
    print(f"\nRun finished: status '{record.get('status')}', outcome '{exit_info.verdict}', {scored} scored games.")
    print(f"  Manifest: {manifest_path}")
    print(f"  Evidence: {run_dir}")
    return 0


def _stream_command(cmd: list[str], log_path: pathlib.Path, manifest_path: pathlib.Path) -> int:
    returned = False
    try:
        with log_path.open("w", encoding="utf-8") as log_handle:
            proc = subprocess.Popen(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                encoding="utf-8",
                errors="replace",
                bufsize=1,
            )
            assert proc.stdout is not None
            for line in proc.stdout:
                sys.stdout.write(line)
                sys.stdout.flush()
                log_handle.write(line)
            proc.wait()
            returned = True
            return int(proc.returncode)
    finally:
        if not returned:
            with manifest_path.open("a", encoding="utf-8") as mf:
                mf.write(
                    f"interrupted_utc:  {datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%d %H:%M:%SZ')}\n"
                    "interrupted:      wrapper stopped before runner reported; re-run same command to resume.\n"
                )


def _run_spsa_loop(
    *,
    cli: hc.ColosseumCliInfo,
    cmd_args: list[str],
    run_dir: pathlib.Path,
    args: argparse.Namespace,
    cfg: dict[str, Any],
    manifest_path: pathlib.Path,
    log_path: pathlib.Path,
) -> int:
    reader = TOOLS_DIR / "spsa_read.py"
    reads_path = run_dir / "spsa-read.jsonl"

    def get_completed() -> int:
        if not (run_dir / "checkpoint.json").is_file():
            return 0
        proc = subprocess.run(
            [str(cli.path), "spsa", "history", str(run_dir), "--json"],
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            raise hc.HarnessError(f"colosseum-cli spsa history exited {proc.returncode} on {run_dir}.")
        return int(json.loads(proc.stdout)["report"]["completed_iterations"])

    def checkpoint_read_exists(at: int) -> bool:
        if not reads_path.is_file():
            return False
        for line in reads_path.read_text(encoding="utf-8").splitlines():
            if line.strip() and int(json.loads(line)["at"]) == at:
                return True
        return False

    def read_checkpoint(at: int, *, write_theta: bool = False) -> dict[str, Any]:
        read_cmd = [
            sys.executable,
            str(reader),
            str(run_dir),
            "--at",
            str(at),
            "--window",
            str(cfg["window"]),
            "--first",
            str(cfg["first_checkpoint"]),
            "--every",
            str(cfg["checkpoint_every"]),
            "--cli",
            str(cli.path),
            "--record",
            "--json",
        ]
        if write_theta:
            read_cmd.append("--write-theta")
        proc = subprocess.run(read_cmd, capture_output=True, text=True, check=False)
        if proc.returncode != 0:
            raise hc.HarnessError(f"tools/spsa_read.py failed at iteration {at} (exit {proc.returncode}): {proc.stderr}")
        return json.loads(proc.stdout)

    if reads_path.is_file():
        non_empty = [ln for ln in reads_path.read_text(encoding="utf-8").splitlines() if ln.strip()]
        if non_empty:
            last = json.loads(non_empty[-1])
            fault_accepted = last["verdict"] == "FAULT" and (run_dir / "faults-accepted.json").is_file()
            if not fault_accepted:
                if last["verdict"] == "FAULT":
                    raise hc.HarnessError(f"STOPPED - {run_dir} read FAULT at iteration {last['at']}.")
                if last["verdict"] != "CONTINUE" or (run_dir / f"theta-{last['at']}.txt").is_file():
                    raise hc.HarnessError(
                        f"STOPPED - {run_dir} ended at iteration {last['at']} with {last['verdict']}; never extend."
                    )

    verdict = ""
    read: dict[str, Any] = {}
    for cp in cfg["checkpoints"]:
        completed = get_completed()
        if completed > cp:
            if not checkpoint_read_exists(cp):
                raise hc.HarnessError(f"Run is past checkpoint {cp}, which was never read.")
            continue
        if completed < cp:
            seg_log = log_path.with_name(log_path.stem + f"_to{cp}.log")
            seg_exit = _stream_command([str(cli.path), *cmd_args, "--stop-after-iteration", str(cp)], seg_log, manifest_path)
            expected_exit = 0 if cp == args.ceiling else 6
            if seg_exit != expected_exit:
                raise hc.HarnessError(
                    f"colosseum-cli exited {seg_exit} before iteration {cp} (expected {expected_exit}); see {seg_log}."
                )
            if get_completed() != cp:
                raise hc.HarnessError(f"Run paused at {get_completed()}, not checkpoint {cp}.")
        read = read_checkpoint(cp)
        verdict = str(read["verdict"])
        if verdict == "CONTINUE" and (run_dir / "STOP").is_file():
            read = read_checkpoint(cp, write_theta=True)
            verdict = "STOP_MAINTAINER"
        with manifest_path.open("a", encoding="utf-8") as mf:
            mf.write(
                f"checkpoint {cp:5d}:  {verdict}; max |z| {read['max_abs_z']} (line {read['familywise_line']}); "
                f"excess {read['excess_sd']} SD\n"
            )
        print(f"Checkpoint {cp}: {verdict} (max |z| {read['max_abs_z']} vs {read['familywise_line']})")
        if verdict != "CONTINUE":
            break

    status = hc.get_colosseum_run_status(cli.path, run_dir)
    if (status.get("durable", {}).get("journal") or {}).get("refused"):
        raise hc.HarnessError(f"Journal refused on {run_dir}.")
    if verdict in ("STOP_QUIET", "STOP_CEILING", "STOP_MAINTAINER"):
        theta_path = run_dir / f"theta-{read['at']}.txt"
        print(f"Tune stopped ({verdict}) at iteration {read['at']}. Theta: {theta_path}")
        return 0
    if verdict == "STOP_RAIL":
        raise hc.HarnessError(f"RAIL - {', '.join(read.get('rails', []))} at iteration {read['at']}: re-register range.")
    if verdict == "FAULT":
        raise hc.HarnessError(f"FAULT at iteration {read['at']}. Inspect and run spsa_read.py --accept-faults if valid.")
    raise hc.HarnessError(f"Unexpected SPSA verdict '{verdict}'.")


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return run_colosseum(args)
    except hc.HarnessError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
