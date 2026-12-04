#!/usr/bin/env python3
"""Attribute a sampled profile from `tools/profile.py` to Manta engine regions via llvm-symbolizer.

Adapted from Basilisk's `tools/diag/profile_regions.py`. Uses full inline chains
(`llvm-symbolizer --inlines`) and repo-relative file paths (`src/...`,
`third_party/fathom/...`) so inlined work is charged to its innermost engine
frame rather than its caller, and identically named `root.zig` files never collide.
"""

from __future__ import annotations

import argparse
import collections
import json
import math
import pathlib
import shutil
import subprocess
import sys

SAMPLES_SCHEMA = "manta-profile-samples-v1"
REGIONS_SCHEMA = "manta-profile-regions-v1"
DEFAULT_MAP = pathlib.Path(__file__).with_name("profile_regions.json")


class ProfileRefused(ValueError):
    pass


def load_map(path: pathlib.Path = DEFAULT_MAP) -> dict:
    data = json.loads(path.read_text(encoding="utf-8"))
    if data.get("schema") != REGIONS_SCHEMA:
        raise ProfileRefused(f"{path} is not a {REGIONS_SCHEMA} map")
    by_rel: dict[str, str] = {}
    for region, files in data["regions"]:
        for rel in files:
            norm = rel.replace("\\", "/")
            if norm in by_rel:
                raise ProfileRefused(f"{norm} is mapped to both {by_rel[norm]} and {region}")
            by_rel[norm] = region
    data["by_rel"] = by_rel
    return data


def engine_relpath(path: str) -> str | None:
    """Extract repo-relative `src/...` or `third_party/fathom/...`, or None for stdlib/runtime."""
    norm = path.replace("\\", "/")
    lower = norm.lower()
    for marker in ("/src/", "/third_party/fathom/"):
        idx = lower.rfind(marker)
        if idx != -1:
            return norm[idx + 1 :]
    if lower.startswith("src/") or lower.startswith("third_party/fathom/"):
        return norm
    return None


def parse_symbolizer(text: str) -> dict[int, list[tuple[str, str]]]:
    chains: dict[int, list[tuple[str, str]]] = {}
    for block in text.replace("\r\n", "\n").strip().split("\n\n"):
        lines = [line for line in block.split("\n") if line.strip()]
        if not lines or not lines[0].startswith("0x"):
            continue
        address = int(lines[0], 16)
        frames = []
        for i in range(1, len(lines) - 1, 2):
            location = lines[i + 1].strip()
            parts = location.rsplit(":", 2)
            file_path = parts[0] if len(parts) == 3 else location
            frames.append((lines[i].strip(), file_path))
        chains[address] = frames
    return chains


def run_symbolizer(exe: pathlib.Path, addresses: list[int], symbolizer: str, inlines: bool = True) -> dict:
    args = [
        symbolizer,
        f"--obj={exe}",
        "--print-address",
        "--demangle",
        "--functions=linkage",
        "--inlines" if inlines else "--no-inlines",
    ]
    payload = "\n".join(hex(a) for a in addresses) + "\n"
    result = subprocess.run(args, input=payload, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        raise ProfileRefused(f"llvm-symbolizer failed ({result.returncode}): {result.stderr.strip()}")
    return parse_symbolizer(result.stdout)


def wilson(count: int, total: int, z: float = 1.959964) -> tuple[float, float]:
    if total == 0:
        return 0.0, 0.0
    p = count / total
    centre = (p + z * z / (2 * total)) / (1 + z * z / total)
    half = z * math.sqrt(p * (1 - p) / total + z * z / (4 * total * total)) / (1 + z * z / total)
    return max(0.0, centre - half), min(1.0, centre + half)


def analyse(samples: dict, chains: dict[int, list[tuple[str, str]]], regions: dict) -> dict:
    by_rel = regions["by_rel"]
    base = int(samples["image_base"], 16)
    counts = {int(rva, 16): int(n) for rva, n in samples["in_module"].items()}
    in_module = sum(counts.values())
    outside = int(samples.get("outside_module", 0))
    if in_module == 0:
        raise ProfileRefused("no sample landed in the engine's image")
    region_counts: collections.Counter = collections.Counter()
    inclusive: collections.Counter = collections.Counter()
    functions: collections.Counter = collections.Counter()
    unmapped: collections.Counter = collections.Counter()
    inlined = unresolved = 0
    for rva, n in counts.items():
        frames = chains.get(base + rva)
        if frames is None:
            raise ProfileRefused(f"symbolizer returned nothing for rva {rva:#x}")
        if len(frames) >= 2:
            inlined += n
        if not frames or frames[0][0] in ("??", ""):
            unresolved += n
        engine = []
        for fn, f in frames:
            rel = engine_relpath(f)
            if rel is not None:
                engine.append((fn, rel))
                if rel not in by_rel:
                    unmapped[rel] += n
        if not engine:
            region_counts["runtime"] += n
            continue
        fn, rel = engine[0]
        reg = by_rel.get(rel, "unmapped")
        region_counts[reg] += n
        functions[(fn, reg)] += n
        for r in {by_rel.get(r_path, "unmapped") for _, r_path in engine}:
            inclusive[r] += n

    if unmapped:
        files = ", ".join(f"{k} ({v})" for k, v in unmapped.most_common())
        raise ProfileRefused(f"engine files missing from the region map: {files}")
    inline_share = inlined / in_module
    if inline_share < regions["min_inline_share"]:
        raise ProfileRefused(
            f"only {inline_share:.1%} of samples carry an inline chain (minimum {regions['min_inline_share']:.0%}): "
            "binary or symbolizer lacks inline records"
        )
    unresolved_share = unresolved / in_module
    if unresolved_share > regions["max_unresolved_share"]:
        raise ProfileRefused(
            f"{unresolved_share:.1%} of samples have no function name (maximum {regions['max_unresolved_share']:.0%})"
        )
    engine_share = 1.0 - region_counts["runtime"] / in_module
    if engine_share < regions["min_engine_share"]:
        raise ProfileRefused(
            f"only {engine_share:.1%} of samples resolve to an engine source file "
            f"(minimum {regions['min_engine_share']:.0%}): ensure debug line tables / PDB are present"
        )
    total = in_module + outside
    if outside:
        region_counts["system"] += outside
    all_regions = sorted(
        set(region_counts.keys()) | set(inclusive.keys()),
        key=lambda r: (-region_counts.get(r, 0), -inclusive.get(r, 0), r),
    )
    shares = {}
    for region in all_regions:
        n = region_counts.get(region, 0)
        lo, hi = wilson(n, total)
        shares[region] = {
            "samples": n,
            "share": n / total,
            "interval": [lo, hi],
            "inline_inclusive": inclusive.get(region, 0) / total,
        }
    return {
        "label": samples.get("label", ""),
        "cohort": samples.get("cohort", ""),
        "exe_sha256": samples.get("sha256", ""),
        "samples": total,
        "in_module": in_module,
        "inline_share": inline_share,
        "unresolved_share": unresolved_share,
        "regions": shares,
        "top_functions": [
            {"function": fn, "region": region, "share": n / total} for (fn, region), n in functions.most_common(15)
        ],
    }


def render(report: dict) -> str:
    lines = [
        f"Profile{' [' + report['label'] + ']' if report['label'] else ''}: cohort "
        f"{report['cohort']}, {report['samples']:,} samples; inline chains on "
        f"{report['inline_share']:.1%}, unresolved {report['unresolved_share']:.2%}",
        "  region        self   [95%]            inline-inclusive",
    ]
    for region, data in report["regions"].items():
        lo, hi = data["interval"]
        lines.append(f"  {region:<11} {data['share']:6.1%}  [{lo:5.1%}, {hi:5.1%}]   {data['inline_inclusive']:6.1%}")
    lines.append("  top innermost engine functions:")
    for entry in report["top_functions"]:
        lines.append(f"    {entry['share']:6.2%}  {entry['region']:<10} {entry['function'][:90]}")
    return "\n".join(lines)


def find_symbolizer(explicit: str | None) -> str:
    for candidate in (explicit, shutil.which("llvm-symbolizer"), "C:/msys64/clang64/bin/llvm-symbolizer.exe"):
        if candidate and (pathlib.Path(candidate).exists() or shutil.which(candidate)):
            return candidate
    raise ProfileRefused("llvm-symbolizer not found; pass --symbolizer")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--samples", required=True, type=pathlib.Path)
    parser.add_argument("--map", type=pathlib.Path, default=DEFAULT_MAP)
    parser.add_argument("--symbolizer")
    parser.add_argument("--no-inlines", action="store_true")
    parser.add_argument("--json", type=pathlib.Path)
    args = parser.parse_args(argv)
    try:
        samples = json.loads(args.samples.read_text(encoding="utf-8"))
        if samples.get("schema") != SAMPLES_SCHEMA:
            raise ProfileRefused(f"{args.samples} is not a {SAMPLES_SCHEMA} file")
        exe = pathlib.Path(samples["exe"])
        if not exe.is_absolute():
            exe = args.samples.parent / exe
        base = int(samples["image_base"], 16)
        addresses = sorted(base + int(rva, 16) for rva in samples["in_module"])
        chains = run_symbolizer(exe, addresses, find_symbolizer(args.symbolizer), inlines=not args.no_inlines)
        report = analyse(samples, chains, load_map(args.map))
    except ProfileRefused as error:
        print(f"PROFILE REFUSED - {error}", file=sys.stderr)
        return 2
    print(render(report))
    if args.json:
        args.json.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
