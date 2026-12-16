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


def tb_stats(log, out):
    """Add instret/CPI/mispredicts from the testbench's stats line."""
    m = log and re.search(r"\[tb\] stats: instret (\d+)\s+CPI ([\d.]+).*?mispredicts (\d+)", log)
    if m:
        out["instret"] = int(m.group(1))
        out["cpi"] = float(m.group(2))
        out["mispredicts"] = int(m.group(3))


def dhrystone(logs_dir):
    log = read(Path(logs_dir) / "dhrystone.log")
    status, cycles = tb_result(log)
    out = {"status": status, "cycles": cycles}
    tb_stats(log, out)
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
    tb_stats(log, out)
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
        # CoreMark checks its list/matrix/state CRCs for any iteration count
        # and prints "ERROR! ... crc" on a mismatch; it also flags runs that
        # are too short to be valid. crcfinal is only known for 10 iterations.
        errors = re.findall(r"^.*ERROR!.*$", log, re.M)
        if errors:
            out["errors"] = errors
        out["valid"] = "Correct operation validated" in log and not errors
        crc_errors = [e for e in errors if "crc" in e.lower()]
        if out.get("iterations") == 10 and "crcfinal" in out:
            out["crc_ok"] = out["crcfinal"] == "0xfcaf" and not crc_errors
        elif "crcfinal" in out:
            out["crc_ok"] = not crc_errors and "seedcrc" in log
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


def sta(syn_dir):
    """Timing and power from `make sta` (sta_metrics.txt, power.rpt)."""
    txt = read(Path(syn_dir) / "sta_metrics.txt")
    if txt is None:
        return {"status": "missing"}
    raw = dict(line.split(" ", 1) for line in txt.splitlines() if " " in line)
    out = {"status": "ok"}
    for key in ("clock_period_ns", "activity", "wns_ns", "whs_ns",
                "internal_wns_ns", "input_wns_ns", "output_wns_ns"):
        try:
            out[key] = round(float(raw[key]), 4)
        except (KeyError, ValueError):
            pass
    for key in ("critical_start", "critical_end", "activity_source"):
        if key in raw:
            out[key] = raw[key].strip()
    act = read(Path(syn_dir) / "activity_stats.txt")
    if act and out.get("activity_source") == "simulation":
        stats = dict(line.split(" ", 1) for line in act.splitlines() if " " in line)
        out["activity_program"] = stats.get("program", "?").strip()
        for key in ("cycles", "flops", "flops_annotated"):
            if stats.get(key, "").strip().isdigit():
                out[f"activity_{key}"] = int(stats[key])
    period = out.get("clock_period_ns")
    if out.get("internal_wns_ns") is not None:
        out["timing_met"] = out["internal_wns_ns"] >= 0
    io = [out[k] for k in ("input_wns_ns", "output_wns_ns") if out.get(k) is not None]
    if io:
        out["io_timing_met"] = min(io) >= 0
    # Fmax from internal (clk -> clk) paths only: I/O slack depends on the
    # assumed external delays. The critical path needs (period - slack).
    wns = out.get("internal_wns_ns")
    if period and wns is not None:
        if period - wns > 0:
            out["critical_path_ns"] = round(period - wns, 3)
            out["fmax_mhz"] = round(1000.0 / (period - wns), 1)

    pwr = read(Path(syn_dir) / "power.rpt")
    num = r"(-?[\d.]+(?:[eE][-+]?\d+)?)"
    m = pwr and re.search(rf"^Total\s+{num}\s+{num}\s+{num}\s+{num}", pwr, re.M)
    if m:
        internal, switching, leakage, total = (float(g) for g in m.groups())
        out["power_w"] = {"internal": internal, "switching": switching,
                          "leakage": leakage, "total": total}
        for group in ("Sequential", "Combinational", "Clock", "Macro", "Pad"):
            g = re.search(rf"^{group}\s+{num}\s+{num}\s+{num}\s+{num}", pwr, re.M)
            if g:
                out["power_w"][group.lower()] = float(g.group(4))
        if period:
            # Energy per clock cycle at the analysed clock: P * T.
            out["energy_per_cycle_pj"] = round(total * period * 1e3, 3)
    elif pwr is not None:
        out["status"] = "no power total"
    warns = set()
    for name in ("sta.log", "power.rpt", "timing.rpt"):
        warns.update(re.findall(r"^Warning\s*\d*:.*$", read(Path(syn_dir) / name) or "", re.M))
    if warns:
        out["warnings"] = sorted(warns)
    return out


def energy(m):
    """Energy per benchmark unit of work, from cycles and energy per cycle."""
    epc = m["sta"].get("energy_per_cycle_pj")
    if epc is None:
        return {}
    out = {}
    c, d = m["coremark"], m["dhrystone"]
    if c.get("total_ticks") and c.get("iterations"):
        out["coremark_iteration_uj"] = round(epc * c["total_ticks"] / c["iterations"] / 1e6, 3)
    if d.get("cycles_per_run"):
        out["dhrystone_run_nj"] = round(epc * d["cycles_per_run"] / 1e3, 4)
    cpi = c.get("cpi") or d.get("cpi")
    if cpi:
        out["instruction_pj"] = round(epc * cpi, 3)
    if c.get("cycles"):
        out["coremark_total_uj"] = round(epc * c["cycles"] / 1e6, 3)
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


# Which settings each section's numbers depend on: a section is compared
# with the baseline only if these match (and the baseline recorded them).
SECTION_SETTINGS = {
    "bench": ("coremark_iters",),
    "syn": ("clock_period_ns", "corner"),
    "sta": ("clock_period_ns", "corner", "coremark_iters", "activity_source"),
}


def comparable(m, base, section):
    """Return (ok, differing settings) for comparing one section."""
    if not base:
        return False, []
    cur, old = m.get("settings", {}), base.get("settings", {})
    diff = [k for k in SECTION_SETTINGS[section] if cur.get(k) is None or cur.get(k) != old.get(k)]
    return not diff, diff


def summary_md(m, base):
    b = base or {}
    lines = ["# Quetzal CI report", ""]
    if m.get("commit"):
        lines.append(f"Commit `{m['commit'][:10]}`" + (f", compared with main `{b['commit'][:10]}`" if b.get("commit") else ""))
        lines.append("")
    skipped = {}
    for sec in SECTION_SETTINGS:
        ok, diff = comparable(m, base, sec)
        if base and not ok:
            skipped[sec] = diff
    if skipped:
        old = b.get("settings", {})
        what = sorted({k for d in skipped.values() for k in d})
        desc = ", ".join(f"{k} {old.get(k, 'not recorded')} → {m.get('settings', {}).get(k, '?')}" for k in what)
        names = {"bench": "benchmarks", "syn": "synthesis", "sta": "timing/power"}
        lines += [f"Not compared with main for {', '.join(names[s] for s in skipped)}: "
                  f"different settings ({desc}).", ""]

    def base_for(section, d):
        return d if comparable(m, base, section)[0] else {}

    isa = m["isa"]
    passed = sum(1 for t in isa.values() if t["status"] == "pass")
    lines += ["## Headline numbers", "", "| Metric | Value |", "|---|---|"]
    if isa:
        lines.append(f"| ISA tests (rv32ui) | {passed} / {len(isa)} passed |")

    def row(name, cur, base_v, lower_is_better=False):
        lines.append(f"| {name} | {fmt(cur)}{fmt_delta(cur, base_v, lower_is_better)} |")

    d, bd = m["dhrystone"], base_for("bench", b.get("dhrystone", {}))
    c, bc = m["coremark"], base_for("bench", b.get("coremark", {}))
    s, bs = m["synthesis"], base_for("syn", b.get("synthesis", {}))
    row("Dhrystone DMIPS/MHz", d.get("dmips_per_mhz"), bd.get("dmips_per_mhz"))
    row("Dhrystone cycles / run", d.get("cycles_per_run"), bd.get("cycles_per_run"), True)
    row("CoreMark/MHz", c.get("coremark_per_mhz"), bc.get("coremark_per_mhz"))
    if "crc_ok" in c:
        lines.append(f"| CoreMark result check | {'✅ CRCs validated (crcfinal ' + c['crcfinal'] + ')' if c['crc_ok'] else '❌ ' + '; '.join(c.get('errors', [])[:2] or ['crcfinal ' + c['crcfinal'] + ' (want 0xfcaf)'])} |")
    if c.get("errors") and c.get("crc_ok"):
        lines.append(f"| CoreMark run validity | ⚠️ {c['errors'][0].strip()} |")
    row("Area (µm², sky130_fd_sc_hd)", s.get("area_um2"), bs.get("area_um2"), True)
    row("  of which sequential (µm²)", s.get("sequential_area_um2"), bs.get("sequential_area_um2"), True)
    row("Cells", s.get("cells"), bs.get("cells"), True)
    row("Flip-flops", s.get("flip_flops"), bs.get("flip_flops"), True)
    if s.get("area_um2") and c.get("coremark_per_mhz"):
        eff = c["coremark_per_mhz"] / (s["area_um2"] / 1e6)
        beff = (bc["coremark_per_mhz"] / (bs["area_um2"] / 1e6)
                if bs.get("area_um2") and bc.get("coremark_per_mhz") else None)
        row("CoreMark/MHz per mm²", round(eff, 3), beff and round(beff, 3))
    row("CPI (CoreMark)", c.get("cpi"), bc.get("cpi"), True)
    lines.append("")

    t, bt = m["sta"], base_for("sta", b.get("sta", {}))
    if t["status"] != "missing":
        lines += [f"## Timing (OpenSTA, {t.get('clock_period_ns', '?')} ns target)", "",
                  "| Metric | Value |", "|---|---|"]
        if "timing_met" in t:
            lines.append(f"| Setup timing, internal | {'✅ met' if t['timing_met'] else '❌ violated'} |")
        if "io_timing_met" in t:
            lines.append(f"| Setup timing, I/O (assumed 20% external delay) | "
                         f"{'✅ met' if t['io_timing_met'] else '⚠️ violated'} |")
        row("Internal setup slack (ns)", t.get("internal_wns_ns"), bt.get("internal_wns_ns"))
        row("Input → reg slack (ns)", t.get("input_wns_ns"), bt.get("input_wns_ns"))
        row("Reg → output slack (ns)", t.get("output_wns_ns"), bt.get("output_wns_ns"))
        row("Worst hold slack (ns)", t.get("whs_ns"), bt.get("whs_ns"))
        row("Internal critical path (ns)", t.get("critical_path_ns"), bt.get("critical_path_ns"), True)
        row("Fmax (MHz)", t.get("fmax_mhz"), bt.get("fmax_mhz"))
        if t.get("fmax_mhz") and c.get("coremark_per_mhz"):
            cm = round(t["fmax_mhz"] * c["coremark_per_mhz"], 1)
            bcm = (round(bt["fmax_mhz"] * bc["coremark_per_mhz"], 1)
                   if bt.get("fmax_mhz") and bc.get("coremark_per_mhz") else None)
            row("CoreMark at Fmax", cm, bcm)
        if t.get("critical_start"):
            lines.append(f"| Critical path | `{t['critical_start']}` → `{t['critical_end']}` |")
        lines.append("")

        p, bp = t.get("power_w"), bt.get("power_w", {})
        if p:
            mw = lambda v: None if v is None else round(v * 1e3, 3)
            e, be = m["energy"], base_for("sta", b.get("energy", {}))
            if t.get("activity_source") == "simulation":
                fl, fa = t.get("activity_flops"), t.get("activity_flops_annotated")
                cov = f", {fa:,} of {fl:,} flip-flops ({100 * fa / fl:.1f}%)" if fl and fa else ""
                how = (f"switching activity measured in RTL simulation of "
                       f"{t.get('activity_program', '?')} ({fmt(t.get('activity_cycles'))} cycles{cov})")
            else:
                how = (f"vectorless estimate, input activity {t.get('activity', '?')}: "
                       f"no simulation activity was found")
            lines += [f"## Power and energy (at {t.get('clock_period_ns', '?')} ns)", "",
                      f"Power uses {how}.", "",
                      "| Metric | Value |", "|---|---|"]
            row("Total power (mW)", mw(p["total"]), mw(bp.get("total")), True)
            row("  internal (mW)", mw(p["internal"]), mw(bp.get("internal")), True)
            row("  switching (mW)", mw(p["switching"]), mw(bp.get("switching")), True)
            row("  leakage (mW)", mw(p["leakage"]), mw(bp.get("leakage")), True)
            for grp in ("clock", "sequential", "combinational", "macro"):
                if grp in p:
                    row(f"  {grp} (mW)", mw(p[grp]), mw(bp.get(grp)), True)
            row("Energy per cycle (pJ)", t.get("energy_per_cycle_pj"), bt.get("energy_per_cycle_pj"), True)
            row("Energy per instruction (pJ)", e.get("instruction_pj"), be.get("instruction_pj"), True)
            row("Energy per CoreMark iteration (µJ)", e.get("coremark_iteration_uj"), be.get("coremark_iteration_uj"), True)
            row("Energy per Dhrystone run (nJ)", e.get("dhrystone_run_nj"), be.get("dhrystone_run_nj"), True)
            row("Energy for the whole CoreMark run (µJ)", e.get("coremark_total_uj"), be.get("coremark_total_uj"), True)
            lines.append("")

    if t.get("warnings"):
        lines += ["<details><summary>OpenSTA warnings</summary>", ""]
        lines += [f"- `{w}`" for w in t["warnings"]] + ["", "</details>", ""]
    lines.append(f"Benchmark status: Dhrystone **{d['status']}**, CoreMark **{c['status']}**, "
                 f"synthesis **{s['status']}**, timing/power **{t['status']}**.")
    lines.append("")

    if isa:
        bisa = base_for("bench", b.get("isa", {}))
        lines += ["<details><summary>ISA tests: cycles per test</summary>", "",
                  "| Test | Result | Cycles |", "|---|---|---|"]
        for name, t in isa.items():
            icon = "✅" if t["status"] == "pass" else "❌"
            prev = bisa.get(name, {}).get("cycles")
            lines.append(f"| {name} | {icon} {t['status']} | {fmt(t['cycles'])}{fmt_delta(t['cycles'], prev, True)} |")
        lines += ["", "</details>", ""]

    lines += ["Benchmarks run in Verilator with a nominal 1 MHz clock, so per-second "
              "figures are per-MHz figures. CoreMark runs at least the 10 M cycles it requires "
              "(20 iterations by default). Area excludes routing; it is the Yosys cell-area sum. "
              "Timing and power are from OpenSTA on the synthesized netlist with an ideal clock "
              "and no wires, so they are optimistic (no clock-tree or wire power). Fmax comes "
              "from internal register/SRAM paths; I/O paths assume 20% of the cycle outside "
              "the chip, and reset is excluded (it gets its own buffer tree in layout). Power uses "
              "the toggle rates of each RTL signal measured while CoreMark runs, applied to the "
              "netlist cells that drive them; energy figures multiply it by the benchmarks' "
              "cycle counts. Good for comparing commits, not a silicon measurement."]
    return "\n".join(lines) + "\n"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--build", default="build")
    ap.add_argument("--baseline")
    ap.add_argument("--commit", default="")
    ap.add_argument("--setting", action="append", default=[], metavar="KEY=VALUE",
                    help="run settings, recorded so only like-for-like runs are compared")
    args = ap.parse_args()

    build = Path(args.build)
    logs = build / "sim" / "logs"
    metrics = {
        "commit": args.commit,
        "isa": isa_tests(logs),
        "dhrystone": dhrystone(logs),
        "coremark": coremark(logs),
        "synthesis": synthesis(build / "syn"),
        "sta": sta(build / "syn"),
    }
    metrics["energy"] = energy(metrics)
    settings = dict(kv.split("=", 1) for kv in args.setting if "=" in kv)
    if metrics["sta"].get("activity_source"):
        settings["activity_source"] = metrics["sta"]["activity_source"]
    if "clock_period_ns" in settings:
        settings["clock_period_ns"] = str(float(settings["clock_period_ns"]))
    metrics["settings"] = settings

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
