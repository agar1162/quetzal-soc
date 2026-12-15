#!/usr/bin/env python3
"""Turn an RTL simulation's SAIF file into OpenSTA power-activity commands.

The SAIF (from the Verilator model built with --trace-saif) says how often
each RTL signal toggled and how long it was 1. Yosys keeps most RTL names in
the netlist (flip-flop outputs, pipeline and cache state, ...), so each
matching net's driving cell pin gets the measured toggle rate and duty
cycle; OpenSTA then propagates activity only through the unnamed logic in
between. SRAM macro control pins (ce, we, ...) are annotated from the
macro's ports in the simulation, which sets how often each SRAM is
actually read or written.

Usage: saif_activity.py --saif run.saif --netlist top.netlist.v \
           --scope tb_top/u_dut --clock tb_top/clk --out activity.tcl \
           [--stats activity_stats.txt]
"""
import argparse
import re
from pathlib import Path

OUTPUT_PINS = {"X", "Y", "Q", "Q_N", "HI", "LO"}
FLOP_RE = re.compile(r"sky130_fd_sc_hd__(df|edf|sdf|dl)")


def parse_saif(path):
    """Return {'a/b/net': (t0, t1, tc)}. Names lose their SAIF escapes."""
    stack = [[]]
    for tok in re.findall(r"\(|\)|[^\s()]+", Path(path).read_text()):
        if tok == "(":
            stack.append([])
        elif tok == ")":
            form = stack.pop()
            stack[-1].append(form)
        else:
            stack[-1].append(tok)
    nets = {}

    def walk(forms, path):
        for f in forms:
            if not isinstance(f, list) or not f:
                continue
            if f[0] == "INSTANCE":
                walk(f[2:], path + [f[1].replace("\\", "")])
            elif f[0] in ("NET", "PORT"):
                for entry in f[1:]:
                    vals = {e[0]: float(e[1]) for e in entry[1:] if isinstance(e, list) and len(e) == 2}
                    if "TC" in vals:
                        name = "/".join(path + [entry[0].replace("\\", "")])
                        nets[name] = (vals.get("T0", 0.0), vals.get("T1", 0.0), vals["TC"])
            elif f[0] == "SAIFILE":
                walk(f[1:], path)

    walk(stack[0], [])
    return nets


def norm(name):
    """Netlist identifier -> plain name (drop the escape and its space)."""
    return name.strip().lstrip("\\").strip()


def parse_netlist(path):
    """Return (drivers {net: (inst, pin, is_flop)}, macros {inst: {pin: net}},
    input ports [names], flop count)."""
    text = Path(path).read_text()
    drivers, macros, flops = {}, {}, 0
    for m in re.finditer(r"^\s+(\w+)\s+(\\\S+\s|\w+)\s*\((.*?)\);", text, re.S | re.M):
        cell, inst, body = m.group(1), norm(m.group(2)), m.group(3)
        if cell in ("module", "input", "output", "wire", "assign"):
            continue
        pins = re.findall(r"\.(\w+)\(\s*([^(){}]*?)\s*\)", body)
        if cell.startswith("sky130_fd_sc_hd__"):
            is_flop = bool(FLOP_RE.match(cell))
            flops += is_flop
            for pin, net in pins:
                if pin in OUTPUT_PINS and net:
                    drivers[norm(net)] = (inst, pin, is_flop)
        else:
            macros[inst] = {pin: norm(net) for pin, net in pins if net}
    ports = []
    for m in re.finditer(r"^\s*input\s+(?:\[(\d+):(\d+)\]\s+)?(\w+)\s*;", text, re.M):
        hi, lo, name = m.groups()
        if hi is None:
            ports.append(name)
        else:
            a, b = sorted((int(hi), int(lo)))
            ports += [f"{name}[{i}]" for i in range(a, b + 1)]
    return drivers, macros, ports, flops


def array_aliases(names):
    """Yosys flattens memories like `logic [W-1:0] r [N]` into r[k] with
    k = (N-1-word)*W + bit (word 0 in the top bits). Map r[w][b] -> r[k]."""
    dims = {}
    for n in names:
        m = re.match(r"(.*)\[(\d+)\]\[(\d+)\]$", n)
        if m:
            base, w, b = m.group(1), int(m.group(2)), int(m.group(3))
            nw, nb = dims.get(base, (0, 0))
            dims[base] = (max(nw, w + 1), max(nb, b + 1))
    alias = {}
    for n in names:
        m = re.match(r"(.*)\[(\d+)\]\[(\d+)\]$", n)
        if m:
            base, w, b = m.group(1), int(m.group(2)), int(m.group(3))
            nw, nb = dims[base]
            alias[n] = f"{base}[{(nw - 1 - w) * nb + b}]"
    return alias


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--saif", required=True)
    ap.add_argument("--netlist", required=True)
    ap.add_argument("--scope", default="tb_top/u_dut")
    ap.add_argument("--clock", default="tb_top/clk")
    ap.add_argument("--out", required=True)
    ap.add_argument("--stats")
    args = ap.parse_args()

    saif = parse_saif(args.saif)
    if args.clock not in saif:
        raise SystemExit(f"clock {args.clock} not in {args.saif}")
    cycles = saif[args.clock][2] / 2.0
    if cycles <= 0:
        raise SystemExit("clock never toggled")

    # RTL signals under the DUT, named the way Yosys names flattened nets.
    prefix = args.scope.rstrip("/") + "/"
    rtl = {}
    for full, v in saif.items():
        if full.startswith(prefix):
            rtl[full[len(prefix):].replace("/", ".")] = v
    alias = array_aliases(rtl)

    drivers, macros, ports, n_flops = parse_netlist(args.netlist)

    def act(v):
        t0, t1, tc = v
        duty = t1 / (t0 + t1) if t0 + t1 > 0 else 0.5
        return tc / cycles, min(max(duty, 0.0), 1.0)

    lines = [f"# Generated by saif_activity.py from {Path(args.saif).name}: "
             f"{int(cycles)} cycles of measured activity."]
    done, flops_hit, nets_hit = set(), 0, 0

    def annotate(inst, pin, v):
        a, d = act(v)
        lines.append(f"set_power_activity -pins [get_pins {{{inst}/{pin}}}] "
                     f"-activity {a:.6g} -duty {d:.4f}")

    for name, v in rtl.items():
        net = name if name in drivers else alias.get(name)
        if net in drivers and net not in done:
            inst, pin, is_flop = drivers[net]
            annotate(inst, pin, v)
            done.add(net)
            nets_hit += 1
            flops_hit += is_flop

    # SRAM control pins: annotate whatever drives them with the macro port's
    # measured activity (ce/we decide which internal-power case applies).
    macro_pins = 0
    for inst, pins in macros.items():
        for pin, net in pins.items():
            v = rtl.get(f"{inst}.{pin}")
            if v and net in drivers and net not in done:
                annotate(*drivers[net][:2], v)
                done.add(net)
                macro_pins += 1

    ports_hit = 0
    for p in ports:
        if p != "clk" and p in rtl:
            a, d = act(rtl[p])
            lines.append(f"set_power_activity -input_ports [get_ports {{{p}}}] "
                         f"-activity {a:.6g} -duty {d:.4f}")
            ports_hit += 1

    Path(args.out).write_text("\n".join(lines) + "\n")
    stats = {
        "cycles": int(cycles),
        "flops": n_flops,
        "flops_annotated": flops_hit,
        "nets_annotated": nets_hit,
        "macro_pins_annotated": macro_pins,
        "input_ports_annotated": ports_hit,
    }
    if args.stats:
        Path(args.stats).write_text("".join(f"{k} {v}\n" for k, v in stats.items()))
    pct = 100.0 * flops_hit / n_flops if n_flops else 0.0
    print(f"  Activity:  {int(cycles):,} cycles; {flops_hit}/{n_flops} flip-flops ({pct:.1f}%), "
          f"{nets_hit} nets, {macro_pins} SRAM pins, {ports_hit} inputs annotated")


if __name__ == "__main__":
    main()
