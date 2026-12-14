#!/usr/bin/env python3
"""Collect Quetzal test/benchmark/synthesis results into a report.

Reads the logs `make test`, `make bench` and `make syn` leave in build/ and
writes:
  build/report/metrics.json   machine-readable numbers (kept as a CI artifact)
  build/report/summary.md     Markdown table (shown on the GitHub Actions run)

Usage: perf_report.py [--build build] [--baseline old_metrics.json]

With --baseline, each number is shown next to its change from the baseline
(CI passes the metrics of the last successful run on main).
"""
import argparse
import json
import re
import sys
from pathlib import Path

DMIPS_DIVISOR = 1757  # VAX 11/780 Dhrystones per second


def read(path):
    try:
        return Path(path).read_text(errors="replace")
    except OSError:
        return None


def tb_result(log):
    """Return (status, cycles) from a testbench log."""
    if log is None:
        return "missing", None
    m = re.search(r"\[tb\] PASS after (\d+) cycles", log)
    if m:
        return "pass", int(m.group(1))
    m = re.search(r"\[tb\] FAIL: test/exit code (\d+) after (\d+) cycles", log)
    if m:
        return f"fail (code {m.group(1)})", int(m.group(2))
    m = re.search(r"\[tb\] TIMEOUT after (\d+) cycles", log)
    if m:
        return "timeout", int(m.group(1))
    return "error", None


def isa_tests(logs_dir):
    tests = {}
    for log in sorted(Path(logs_dir).glob("rv32ui-p-*.log")):
        status, cycles = tb_result(read(log))
        tests[log.stem.removeprefix("rv32ui-p-")] = {"status": status, "cycles": cycles}
    return tests


def dhrystone(logs_dir):
    log = read(Path(logs_dir) / "dhrystone.log")
    status, cycles = tb_result(log)
    out = {"status": status, "cycles": cycles}
    if log:
        m = re.search(r"Dhrystones per Second:\s*(\d+)", log)
        if m:
            dps = int(m.group(1))
            out["dhrystones_per_sec_at_1mhz"] = dps
            out["dmips_per_mhz"] = round(dps / DMIPS_DIVISOR, 3)
        m = re.search(r"Microseconds for one run through Dhrystone:\s*(\d+)", log)
        if m:
            out["cycles_per_run"] = int(m.group(1))  # 1 us == 1 cycle at 1 MHz
    return out


def coremark(logs_dir):
    log = read(Path(logs_dir) / "coremark.log")
    status, cycles = tb_result(log)
    out = {"status": status, "cycles": cycles}
    if log:
        m = re.search(r"Iterations/Sec\s*:\s*([\d.]+)", log)
        if m:
            out["coremark_per_mhz"] = round(float(m.group(1)), 3)
        m = re.search(r"Total ticks\s*:\s*(\d+)", log)
        if m:
            out["total_ticks"] = int(m.group(1))
        m = re.search(r"Iterations\s*:\s*(\d+)", log)
        if m:
            out["iterations"] = int(m.group(1))
        m = re.search(r"\[0\]crcfinal\s*:\s*(0x[0-9a-fA-F]+)", log)
        if m:
            out["crcfinal"] = m.group(1).lower()
        # Correct results for the default 10 iterations.
        if out.get("iterations") == 10 and "crcfinal" in out:
            out["crc_ok"] = out["crcfinal"] == "0xfcaf"
    return out


def synthesis(syn_dir):
    rpt = read(Path(syn_dir) / "area.rpt")
    if rpt is None:
        return {"status": "missing"}
    out = {"status": "ok"}
    # `stat` prints the top module last; take the last match of each.
    cells = re.findall(r"^\s*(\d+)\s+[\d.E+-]*\s*cells\s*$", rpt, re.M) or \
            re.findall(r"Number of cells:\s*(\d+)", rpt)
    if cells:
        out["cells"] = int(cells[-1])
    area = re.findall(r"Chip area for (?:top )?module.*?:\s*([\d.]+)", rpt)
    if area:
        out["area_um2"] = round(float(area[-1]), 1)
    seq = re.findall(r"used for sequential elements:\s*([\d.]+)", rpt)
    if seq:
        out["sequential_area_um2"] = round(float(seq[-1]), 1)
    ffs = 0
    for m in re.finditer(r"^\s*(\d+)\s+(?:[\d.E+-]+\s+)?(sky130_fd_sc_hd__(?:dfrtp|dfstp|dfxtp|dfbbp|dfrbp|dfsbp|edfxtp|sdf\w*|dlx\w*|dfx\w*)_\d+)", rpt, re.M):
        ffs += int(m.group(1))
    if ffs:
        out["flip_flops"] = ffs
    return out


def fmt_delta(cur, base, lower_is_better):
    if cur is None or base is None or base == 0 or cur == base:
        return ""
    pct = (cur - base) / base * 100
    better = (cur < base) if lower_is_better else (cur > base)
    icon = "🟢" if better else "🔴"
    return f" ({icon} {pct:+.1f}%)"


def fmt(v):
    if v is None:
        return "—"
    if isinstance(v, float):
        return f"{v:,.1f}" if abs(v) >= 100 else f"{v:,.3f}"
    if isinstance(v, int):
        return f"{v:,}"
    return str(v)


def summary_md(m, base):
    b = base or {}
    lines = ["# Quetzal CI report", ""]
    if m.get("commit"):
        lines.append(f"Commit `{m['commit'][:10]}`" + (f", compared with main `{b['commit'][:10]}`" if b.get("commit") else ""))
        lines.append("")

    isa = m["isa"]
    passed = sum(1 for t in isa.values() if t["status"] == "pass")
    lines += ["## Headline numbers", "", "| Metric | Value |", "|---|---|"]
    lines.append(f"| ISA tests (rv32ui) | {passed} / {len(isa)} passed |")

    def row(name, cur, base_v, lower_is_better=False):
        lines.append(f"| {name} | {fmt(cur)}{fmt_delta(cur, base_v, lower_is_better)} |")

    d, bd = m["dhrystone"], b.get("dhrystone", {})
    c, bc = m["coremark"], b.get("coremark", {})
    s, bs = m["synthesis"], b.get("synthesis", {})
    row("Dhrystone DMIPS/MHz", d.get("dmips_per_mhz"), bd.get("dmips_per_mhz"))
    row("Dhrystone cycles / run", d.get("cycles_per_run"), bd.get("cycles_per_run"), True)
    row("CoreMark/MHz", c.get("coremark_per_mhz"), bc.get("coremark_per_mhz"))
    if "crc_ok" in c:
        lines.append(f"| CoreMark result check | {'✅ crcfinal ' + c['crcfinal'] if c['crc_ok'] else '❌ crcfinal ' + c['crcfinal'] + ' (want 0xfcaf)'} |")
    row("Area (µm², sky130_fd_sc_hd)", s.get("area_um2"), bs.get("area_um2"), True)
    row("  of which sequential (µm²)", s.get("sequential_area_um2"), bs.get("sequential_area_um2"), True)
    row("Cells", s.get("cells"), bs.get("cells"), True)
    row("Flip-flops", s.get("flip_flops"), bs.get("flip_flops"), True)
    if s.get("area_um2") and c.get("coremark_per_mhz"):
        eff = c["coremark_per_mhz"] / (s["area_um2"] / 1e6)
        beff = (bc["coremark_per_mhz"] / (bs["area_um2"] / 1e6)
                if bs.get("area_um2") and bc.get("coremark_per_mhz") else None)
        row("CoreMark/MHz per mm²", round(eff, 3), beff and round(beff, 3))
    lines.append("")
    lines.append(f"Benchmark status: Dhrystone **{d['status']}**, CoreMark **{c['status']}**, "
                 f"synthesis **{s['status']}**.")
    lines.append("")

    if isa:
        bisa = b.get("isa", {})
        lines += ["<details><summary>ISA tests: cycles per test</summary>", "",
                  "| Test | Result | Cycles |", "|---|---|---|"]
        for name, t in isa.items():
            icon = "✅" if t["status"] == "pass" else "❌"
            prev = bisa.get(name, {}).get("cycles")
            lines.append(f"| {name} | {icon} {t['status']} | {fmt(t['cycles'])}{fmt_delta(t['cycles'], prev, True)} |")
        lines += ["", "</details>", ""]

    lines += ["Benchmarks run in Verilator with a nominal 1 MHz clock, so per-second "
              "figures are per-MHz figures. CoreMark runs too briefly in simulation to be a "
              "valid published score. Area excludes routing; it is the Yosys cell-area sum."]
    return "\n".join(lines) + "\n"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--build", default="build")
    ap.add_argument("--baseline")
    ap.add_argument("--commit", default="")
    args = ap.parse_args()

    build = Path(args.build)
    logs = build / "sim" / "logs"
    metrics = {
        "commit": args.commit,
        "isa": isa_tests(logs),
        "dhrystone": dhrystone(logs),
        "coremark": coremark(logs),
        "synthesis": synthesis(build / "syn"),
    }

    base = None
    if args.baseline and Path(args.baseline).is_file():
        try:
            base = json.loads(Path(args.baseline).read_text())
        except ValueError:
            base = None

    out = build / "report"
    out.mkdir(parents=True, exist_ok=True)
    (out / "metrics.json").write_text(json.dumps(metrics, indent=2) + "\n")
    md = summary_md(metrics, base)
    (out / "summary.md").write_text(md)
    sys.stdout.write(md)


if __name__ == "__main__":
    main()
