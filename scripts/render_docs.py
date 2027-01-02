#!/usr/bin/env python3
"""Render MemShield SVG documentation figures from real simulation artifacts.

Pure Python standard library (zero third-party dependencies).
Produces:
  - docs/assets/architecture.svg
  - docs/assets/secded_matrix.svg
  - docs/assets/waveform_ecc_scrub.svg   (parsed from build/memshield_sys.vcd)
  - docs/assets/waveform_mbist_saf.svg   (parsed from build/memshield_sys.vcd)
"""
from __future__ import annotations

import html
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "docs" / "assets"
VCD_PATH = ROOT / "build" / "memshield_sys.vcd"

ENC_MASKS = [
    0x2606BD25,
    0xDEBA8050,
    0x413D89AA,
    0x31234ED1,
    0xC2C1323B,
    0x2DCC624C,
    0x98505586,
]


def esc(s: str) -> str:
    return html.escape(s, quote=True)


def render_architecture() -> str:
    w, h = 1120, 620
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" font-family="Inter, Segoe UI, Arial, sans-serif">
  <defs>
    <marker id="arr" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
      <path d="M0,1 L9,5 L0,9 z" fill="#475569"/>
    </marker>
    <marker id="arrBlue" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
      <path d="M0,1 L9,5 L0,9 z" fill="#0284c7"/>
    </marker>
    <marker id="arrRed" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
      <path d="M0,1 L9,5 L0,9 z" fill="#dc2626"/>
    </marker>
    <marker id="arrGrn" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
      <path d="M0,1 L9,5 L0,9 z" fill="#059669"/>
    </marker>
    <filter id="shadow" x="-5%" y="-5%" width="110%" height="115%">
      <feDropShadow dx="0" dy="2" stdDeviation="3" flood-color="#0f172a" flood-opacity="0.08"/>
    </filter>
  </defs>

  <rect width="{w}" height="{h}" fill="#f8fafc" rx="12"/>
  <text x="28" y="36" font-size="20" font-weight="700" fill="#0f172a">MemShield v2 Architecture — ECC + Scrub + 7-BG March C− + Word-Level BISR</text>
  <text x="28" y="57" font-size="12.5" fill="#475569">Single shared OpenTitan SECDED(39,32) pair · ECC-safe partial RMW · strict UE non-writeback · bounded anti-starvation scrub · spare-word BISR/BIRA</text>

  <!-- Outer macro frame -->
  <rect x="195" y="78" width="895" height="512" rx="12" fill="#ffffff" stroke="#94a3b8" stroke-width="1.5" stroke-dasharray="6,4"/>
  <text x="212" y="100" font-size="11.5" font-weight="700" fill="#64748b">memshield_top (default ADDR_W=4, NUM_SPARES=2 → 18 × 39-bit physical storage; AXI/PYNQ: 1,026 × 39-bit)</text>

  <!-- ctrl frame -->
  <rect x="215" y="114" width="665" height="456" rx="10" fill="#f1f5f9" stroke="#cbd5e1" stroke-width="1.2"/>
  <text x="230" y="135" font-size="11.5" font-weight="700" fill="#334155">memshield_ctrl</text>

  <!-- Host Interface (left) -->
  <rect x="24" y="160" width="142" height="215" rx="8" fill="#0f172a" filter="url(#shadow)"/>
  <text x="95" y="186" font-size="13" font-weight="700" fill="#ffffff" text-anchor="middle">Host Bus</text>
  <text x="95" y="205" font-size="10.5" fill="#94a3b8" text-anchor="middle">valid / ready</text>
  <text x="38" y="232" font-size="11" fill="#e2e8f0">req_valid, req_we</text>
  <text x="38" y="250" font-size="11" fill="#e2e8f0">req_is_csr</text>
  <text x="38" y="268" font-size="11" fill="#e2e8f0">req_addr[3:0]</text>
  <text x="38" y="286" font-size="11" fill="#e2e8f0">req_wdata[31:0]</text>
  <line x1="36" y1="300" x2="154" y2="300" stroke="#334155"/>
  <text x="38" y="320" font-size="11" fill="#7dd3fc">req_ready</text>
  <text x="38" y="338" font-size="11" fill="#7dd3fc">rsp_valid, rsp_err[1:0]</text>
  <text x="38" y="356" font-size="11" fill="#7dd3fc">rsp_rdata[31:0]</text>

  <!-- Alert/Status outputs (bottom left) -->
  <rect x="24" y="420" width="142" height="125" rx="8" fill="#1e293b" filter="url(#shadow)"/>
  <text x="95" y="444" font-size="12.5" font-weight="700" fill="#ffffff" text-anchor="middle">Alerts &amp; Status</text>
  <text x="38" y="468" font-size="11" fill="#fbbf24">irq_ce (sticky)</text>
  <text x="38" y="486" font-size="11" fill="#f87171">irq_ue (sticky)</text>
  <text x="38" y="504" font-size="11" fill="#34d399">mbist_busy</text>
  <text x="38" y="522" font-size="11" fill="#34d399">mbist_done / fail</text>

  <!-- CSR Bank & Telemetry -->
  <rect x="236" y="156" width="198" height="170" rx="8" fill="#e0f2fe" stroke="#0284c7" stroke-width="1.5" filter="url(#shadow)"/>
  <text x="335" y="179" font-size="13" font-weight="700" fill="#0c4a6e" text-anchor="middle">CSR Bank 0 + Bank 1</text>
  <text x="248" y="200" font-size="10" fill="#0f172a">• 0x1000..103C: legacy v1 (16 regs)</text>
  <text x="248" y="218" font-size="10" fill="#0f172a">• 0x1040..107C: UNMAPPED (SLVERR)</text>
  <text x="248" y="236" font-size="10" fill="#0f172a">• 0x1080..10BC: BISR / 7-BG / Scrub</text>
  <text x="248" y="254" font-size="10" fill="#0f172a">• CTRL[31] cmd_only · seq &amp; rej</text>
  <text x="248" y="272" font-size="10" fill="#0f172a">• march_cyc / init_cyc split</text>
  <text x="248" y="290" font-size="10" fill="#0f172a">• IRQ_MASK · repeat-err · CE thresh</text>
  <text x="248" y="308" font-size="10" fill="#0f172a">• VERSION_EXT = 0x4D53_0200</text>

  <!-- Controller FSM & Arbiter -->
  <rect x="236" y="346" width="198" height="118" rx="8" fill="#ede9fe" stroke="#7c3aed" stroke-width="1.5" filter="url(#shadow)"/>
  <text x="335" y="369" font-size="13" font-weight="700" fill="#4c1d95" text-anchor="middle">7-State Arbiter FSM</text>
  <text x="248" y="390" font-size="10" fill="#1e1b4b">ST_IDLE · ST_HOST_RD_WAIT</text>
  <text x="248" y="406" font-size="10" fill="#1e1b4b">ST_HOST_RMW_WAIT (ECC wstrb)</text>
  <text x="248" y="422" font-size="10" fill="#1e1b4b">ST_DEMAND_WB · ST_SCRUB_WAIT/WB</text>
  <text x="248" y="446" font-size="10" font-weight="600" fill="#6d28d9">ST_MBIST · force_req preempt</text>

  <!-- Autonomous Scrubber -->
  <rect x="236" y="482" width="198" height="72" rx="8" fill="#dcfce7" stroke="#059669" stroke-width="1.5" filter="url(#shadow)"/>
  <text x="335" y="504" font-size="12.5" font-weight="700" fill="#064e3b" text-anchor="middle">memshield_scrubber</text>
  <text x="248" y="523" font-size="10" fill="#065f46">SCRUB_MAX_WAIT=64 anti-starve</text>
  <text x="248" y="540" font-size="10" fill="#047857">high-prio · adaptive · pause in MBIST</text>

  <!-- OpenTitan Encoder -->
  <rect x="466" y="156" width="186" height="82" rx="8" fill="#dbeafe" stroke="#2563eb" stroke-width="1.6" filter="url(#shadow)"/>
  <text x="559" y="178" font-size="12" font-weight="700" fill="#1e3a8a" text-anchor="middle">prim_secded_39_32_enc</text>
  <text x="559" y="196" font-size="10.5" fill="#1e40af" text-anchor="middle">OpenTitan Apache-2.0</text>
  <text x="559" y="214" font-size="10.5" fill="#1e3a8a" text-anchor="middle">32b → 39b (82 XOR gates)</text>
  <text x="559" y="229" font-size="9.5" fill="#3b82f6" text-anchor="middle">shared: host write + repair WB</text>

  <!-- Fault Injector (Write & Read) -->
  <rect x="684" y="156" width="174" height="110" rx="8" fill="#fee2e2" stroke="#dc2626" stroke-width="1.5" filter="url(#shadow)"/>
  <text x="771" y="178" font-size="12" font-weight="700" fill="#991b1b" text-anchor="middle">Fault Injector</text>
  <text x="696" y="198" font-size="10" fill="#7f1d1d">00: disabled</text>
  <text x="696" y="214" font-size="10" fill="#7f1d1d">01: 1-shot WR XOR (SEU/MBU)</text>
  <text x="696" y="230" font-size="10" fill="#7f1d1d">10: 1-shot RD XOR (disturb)</text>
  <text x="696" y="246" font-size="10" fill="#7f1d1d">11: persistent stuck-at</text>
  <text x="696" y="260" font-size="9.5" fill="#b91c1c">bypassed on repair write-back</text>

  <!-- OpenTitan Decoder -->
  <rect x="466" y="280" width="186" height="92" rx="8" fill="#dbeafe" stroke="#2563eb" stroke-width="1.6" filter="url(#shadow)"/>
  <text x="559" y="302" font-size="12" font-weight="700" fill="#1e3a8a" text-anchor="middle">prim_secded_39_32_dec</text>
  <text x="559" y="320" font-size="10.5" fill="#1e40af" text-anchor="middle">OpenTitan Apache-2.0</text>
  <text x="559" y="338" font-size="10.5" fill="#1e3a8a" text-anchor="middle">39b → 32b + syn[6:0] + err[1:0]</text>
  <text x="559" y="356" font-size="9.5" fill="#dc2626" text-anchor="middle">err=10 (UE) blocks write-back</text>

  <!-- Repair Holding Reg -->
  <rect x="466" y="394" width="186" height="54" rx="7" fill="#fef3c7" stroke="#d97706" stroke-width="1.4" filter="url(#shadow)"/>
  <text x="559" y="416" font-size="11.5" font-weight="700" fill="#92400e" text-anchor="middle">wb_data_q [31:0]</text>
  <text x="559" y="434" font-size="10" fill="#b45309" text-anchor="middle">breaks dec → enc timing path</text>

  <!-- March C- MBIST Engine -->
  <rect x="466" y="472" width="392" height="82" rx="8" fill="#ecfdf5" stroke="#059669" stroke-width="1.6" filter="url(#shadow)"/>
  <text x="662" y="495" font-size="13" font-weight="700" fill="#064e3b" text-anchor="middle">memshield_mbist — 7-BG March C− + ELEM_CLR Recovery</text>
  <text x="662" y="514" font-size="10" fill="#065f46" text-anchor="middle">M0: ⇑(w0) · M1: ⇑(r0,w1) · M2: ⇑(r1,w0) · M3: ⇓(r0,w1) · M4: ⇓(r1,w0) · M5: ⇑(r0) · CLR: ⇑(w0)</text>
  <text x="662" y="534" font-size="9.5" fill="#047857" text-anchor="middle">7 backgrounds (741/741 intra-word CFid) · raw 39b · spare-range test · fail_pulse → BIRA · 240+16 cyc @ 16w</text>

  <!-- BISR / BIRA Translation -->
  <rect x="708" y="294" width="136" height="146" rx="8" fill="#334155" filter="url(#shadow)"/>
  <text x="776" y="317" font-size="12" font-weight="700" fill="#fbbf24" text-anchor="middle">memshield_bisr</text>
  <text x="776" y="335" font-size="9.5" fill="#e2e8f0" text-anchor="middle">BIRA + Addr Xlate</text>
  <text x="776" y="355" font-size="9.5" fill="#cbd5e1" text-anchor="middle">• Spare-first test</text>
  <text x="776" y="371" font-size="9.5" fill="#cbd5e1" text-anchor="middle">• Dup suppress</text>
  <text x="776" y="387" font-size="9.5" fill="#cbd5e1" text-anchor="middle">• Even-parity LUT</text>
  <text x="776" y="403" font-size="9.5" fill="#cbd5e1" text-anchor="middle">• Bypass diag MBIST</text>
  <text x="776" y="419" font-size="9.5" fill="#7dd3fc" text-anchor="middle">Volatile (not eFuse)</text>

  <!-- SRAM Array -->
  <rect x="910" y="220" width="160" height="260" rx="10" fill="#0f766e" filter="url(#shadow)"/>
  <text x="990" y="248" font-size="12.5" font-weight="700" fill="#ffffff" text-anchor="middle">SRAM (FF / BRAM)</text>
  <text x="990" y="268" font-size="10.5" fill="#ccfbf1" text-anchor="middle">(DEPTH + SPARES) × 39b</text>
  <rect x="928" y="282" width="90" height="106" rx="4" fill="#14b8a6" stroke="#ccfbf1"/>
  <text x="973" y="330" font-size="10.5" font-weight="700" fill="#042f2e" text-anchor="middle">32-bit</text>
  <text x="973" y="345" font-size="10.5" font-weight="700" fill="#042f2e" text-anchor="middle">Data</text>
  <rect x="1020" y="282" width="32" height="106" rx="4" fill="#fbbf24" stroke="#fef3c7"/>
  <text x="1036" y="330" font-size="9.5" font-weight="700" fill="#78350f" text-anchor="middle">7b</text>
  <text x="1036" y="344" font-size="9.5" font-weight="700" fill="#78350f" text-anchor="middle">ECC</text>
  <rect x="928" y="396" width="124" height="36" rx="4" fill="#f97316" stroke="#ffedd5"/>
  <text x="990" y="418" font-size="9.5" font-weight="700" fill="#ffffff" text-anchor="middle">NUM_SPARES × 39b</text>
  <text x="990" y="452" font-size="9.5" fill="#99f6e4" text-anchor="middle">Exact DEPTH FFs (no 2^N pad)</text>
  <text x="990" y="467" font-size="9.5" fill="#99f6e4" text-anchor="middle">XC7: 2×RAMB36E1 w/ spares</text>

  <!-- Connections -->
  <line x1="166" y1="242" x2="234" y2="242" stroke="#0284c7" stroke-width="2.2" marker-end="url(#arrBlue)"/>
  <line x1="234" y1="366" x2="166" y2="366" stroke="#475569" stroke-width="2" marker-end="url(#arr)"/>
  <line x1="236" y1="444" x2="166" y2="480" stroke="#475569" stroke-width="2" marker-end="url(#arr)"/>
  <line x1="434" y1="196" x2="464" y2="196" stroke="#0284c7" stroke-width="2" marker-end="url(#arrBlue)"/>
  <line x1="652" y1="196" x2="682" y2="196" stroke="#dc2626" stroke-width="2" marker-end="url(#arrRed)"/>
  <line x1="771" y1="266" x2="771" y2="300" stroke="#dc2626" stroke-width="2" marker-end="url(#arrRed)"/>
  <line x1="708" y1="330" x2="654" y2="330" stroke="#0284c7" stroke-width="2" marker-end="url(#arrBlue)"/>
  <line x1="559" y1="372" x2="559" y2="392" stroke="#d97706" stroke-width="2" marker-end="url(#arr)"/>
  <path d="M466,421 L450,421 L450,214 L464,214" fill="none" stroke="#d97706" stroke-width="2" marker-end="url(#arr)"/>
  <line x1="335" y1="482" x2="335" y2="466" stroke="#059669" stroke-width="2" marker-end="url(#arrGrn)"/>
  <path d="M776,472 L776,426" fill="none" stroke="#059669" stroke-width="2" marker-end="url(#arrGrn)"/>
  <line x1="844" y1="340" x2="908" y2="340" stroke="#0f766e" stroke-width="2.4" marker-end="url(#arr)"/>
  <line x1="908" y1="382" x2="844" y2="382" stroke="#0f766e" stroke-width="2.4" marker-end="url(#arr)"/>
  <text x="876" y="332" font-size="9.5" fill="#0f766e" text-anchor="middle">wdata[38:0]</text>
  <text x="876" y="396" font-size="9.5" fill="#0f766e" text-anchor="middle">rdata[38:0]</text>
  <path d="M466,312 L434,312" fill="none" stroke="#475569" stroke-width="1.8" marker-end="url(#arr)"/>
  <text x="450" y="305" font-size="9" fill="#475569" text-anchor="middle">err/syn</text>

  <!-- Bottom note -->
  <text x="28" y="606" font-size="11" fill="#64748b">Source: shiventaparia/MemShield · Apache-2.0 · OpenTitan prim_secded_39_32_enc.sv &amp; dec.sv (verbatim) · chipflow / LibreLane IHP SG13G2</text>
</svg>
'''


def render_secded_matrix() -> str:
    cell_w, cell_h = 19, 22
    x0, y0 = 90, 92
    w, h = 920, 410
    cells = []
    for c in range(39):
        cx = x0 + c * cell_w
        label = f"d{c}" if c < 32 else f"c{c-32}"
        lbl_col = "#334155" if c < 32 else "#b45309"
        cells.append(f'<text x="{cx + cell_w/2:.1f}" y="{y0 - 8}" font-size="8.5" fill="{lbl_col}" text-anchor="middle">{label}</text>')
    # divider between data and check bits
    div_x = x0 + 32 * cell_w
    cells.append(f'<line x1="{div_x}" y1="{y0 - 20}" x2="{div_x}" y2="{y0 + 7*cell_h + 6}" stroke="#d97706" stroke-width="2" stroke-dasharray="3,2"/>')

    for r in range(7):
        ry = y0 + r * cell_h
        row_mask = ENC_MASKS[r] | (1 << (32 + r))
        cells.append(f'<text x="{x0 - 12}" y="{ry + 15}" font-size="10.5" font-weight="600" fill="#1e293b" text-anchor="end">syn[{r}]</text>')
        for c in range(39):
            cx = x0 + c * cell_w
            bit = (row_mask >> c) & 1
            if bit:
                fill = "#2563eb" if c < 32 else "#d97706"
            else:
                fill = "#f1f5f9"
            cells.append(f'<rect x="{cx + 1}" y="{ry + 1}" width="{cell_w - 2}" height="{cell_h - 2}" rx="2.5" fill="{fill}" stroke="#cbd5e1" stroke-width="0.6"/>')
        wt = (row_mask & 0xFFFFFFFF).bit_count()
        cells.append(f'<text x="{x0 + 39*cell_w + 12}" y="{ry + 15}" font-size="10" fill="#475569">wt={wt}+1</text>')

    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" font-family="Inter, Segoe UI, Arial, sans-serif">
  <rect width="{w}" height="{h}" fill="#f8fafc" rx="12"/>
  <text x="28" y="34" font-size="18" font-weight="700" fill="#0f172a">OpenTitan Hsiao SECDED(39,32) Parity-Check Matrix H &amp; Fault Coverage</text>
  <text x="28" y="54" font-size="12" fill="#475569">All 32 data columns have odd weight 3 · all 7 check columns have weight 1 · minimum Hamming distance d_min = 4</text>

  {"".join(cells)}

  <text x="{x0 + 16*cell_w}" y="{y0 + 7*cell_h + 22}" font-size="10.5" font-weight="600" fill="#1e40af" text-anchor="middle">32 Data Bits (d0..d31 — weight 3 each)</text>
  <text x="{x0 + 35.5*cell_w}" y="{y0 + 7*cell_h + 22}" font-size="10.5" font-weight="600" fill="#b45309" text-anchor="middle">7 Check (c0..c6)</text>

  <!-- Summary cards -->
  <rect x="28" y="294" width="206" height="86" rx="8" fill="#ecfdf5" stroke="#059669" stroke-width="1.4"/>
  <text x="131" y="321" font-size="11.5" font-weight="700" fill="#065f46" text-anchor="middle">Single-Bit Errors (SEC)</text>
  <text x="131" y="348" font-size="21" font-weight="800" fill="#047857" text-anchor="middle">39 / 39 (100%)</text>
  <text x="131" y="368" font-size="10" fill="#065f46" text-anchor="middle">Corrected · err=2'b01 · formal-proven</text>

  <rect x="248" y="294" width="206" height="86" rx="8" fill="#eff6ff" stroke="#2563eb" stroke-width="1.4"/>
  <text x="351" y="321" font-size="11.5" font-weight="700" fill="#1e40af" text-anchor="middle">Double-Bit Errors (DED)</text>
  <text x="351" y="348" font-size="21" font-weight="800" fill="#1d4ed8" text-anchor="middle">741 / 741 (100%)</text>
  <text x="351" y="368" font-size="10" fill="#1e40af" text-anchor="middle">Detected · err=2'b10 · no write-back</text>

  <rect x="468" y="294" width="206" height="86" rx="8" fill="#fffbeb" stroke="#d97706" stroke-width="1.4"/>
  <text x="571" y="321" font-size="11.5" font-weight="700" fill="#92400e" text-anchor="middle">Triple-Bit Errors C(39,3)</text>
  <text x="571" y="348" font-size="20" font-weight="800" fill="#b45309" text-anchor="middle">9,136 / 9,139 miscorr.</text>
  <text x="571" y="368" font-size="10" fill="#92400e" text-anchor="middle">3 check-only leave data intact · 0 silent</text>

  <rect x="688" y="294" width="204" height="86" rx="8" fill="#f1f5f9" stroke="#64748b" stroke-width="1.4"/>
  <text x="790" y="321" font-size="11.5" font-weight="700" fill="#334155" text-anchor="middle">Combinational Overhead</text>
  <text x="790" y="348" font-size="20" font-weight="800" fill="#0f172a" text-anchor="middle">82 + 236 cells</text>
  <text x="790" y="368" font-size="10" fill="#475569" text-anchor="middle">Generic Yosys enc + dec (shared pair)</text>
</svg>
'''


def parse_vcd(path: Path, wanted_suffixes: list[str]) -> tuple[dict[str, list[tuple[int, str]]], int]:
    """Minimal VCD parser for top/dut scalar and vector signals."""
    id_to_names: dict[str, list[str]] = {}
    name_to_width: dict[str, int] = {}
    scope_stack: list[str] = []
    in_defs = True
    cur_t = 0
    traces: dict[str, list[tuple[int, str]]] = {}

    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.strip()
        if not line:
            continue
        if in_defs:
            if line.startswith("$scope"):
                scope_stack.append(line.split()[2])
            elif line.startswith("$upscope"):
                scope_stack.pop()
            elif line.startswith("$var"):
                parts = line.split()
                width = int(parts[2])
                vid = parts[3]
                name = parts[4]
                full = ".".join(scope_stack + [name])
                if full in wanted_suffixes:
                    id_to_names.setdefault(vid, []).append(full)
                    name_to_width[full] = width
                    traces[full] = []
            elif line.startswith("$enddefinitions"):
                in_defs = False
        else:
            if line.startswith("#"):
                cur_t = int(line[1:])
            elif line[0] in "01xzXZ":
                val = line[0]
                vid = line[1:]
                for nm in id_to_names.get(vid, []):
                    traces[nm].append((cur_t, val))
            elif line[0] in "bB":
                parts = line.split()
                val = parts[0][1:]
                vid = parts[1]
                for nm in id_to_names.get(vid, []):
                    traces[nm].append((cur_t, val))
    return traces, cur_t


def val_at(ev: list[tuple[int, str]], t: int) -> str:
    last = "x"
    for et, v in ev:
        if et > t:
            break
        last = v
    return last


def fmt_bus(raw: str, width: int) -> str:
    if any(c in raw.lower() for c in "xz"):
        return raw
    return f"0x{int(raw, 2):0{(width + 3) // 4}X}"


def render_waveform_svg(
    title: str,
    subtitle: str,
    traces: dict[str, list[tuple[int, str]]],
    sigs: list[tuple[str, str, int, str]],  # (vcd_name, label, width, color)
    t_start: int,
    t_end: int,
    markers: list[tuple[int, str, str]] = (),
) -> str:
    x_lbl = 165
    plot_w = 880
    row_h = 34
    y0 = 86
    h = y0 + len(sigs) * row_h + 52
    w = x_lbl + plot_w + 35
    span = max(1, t_end - t_start)

    def tx(t: int) -> float:
        return x_lbl + (t - t_start) * plot_w / span

    elems = [
        f'<rect width="{w}" height="{h}" fill="#0f172a" rx="12"/>',
        f'<text x="24" y="34" font-size="17" font-weight="700" fill="#f8fafc">{esc(title)}</text>',
        f'<text x="24" y="54" font-size="11.5" fill="#94a3b8">{esc(subtitle)}</text>',
    ]

    # Grid lines
    step = max(10000, ((span // 8) // 10000) * 10000)
    gt = ((t_start + step - 1) // step) * step
    while gt <= t_end:
        gx = tx(gt)
        elems.append(f'<line x1="{gx:.1f}" y1="{y0 - 6}" x2="{gx:.1f}" y2="{y0 + len(sigs)*row_h}" stroke="#1e293b" stroke-width="1"/>')
        elems.append(f'<text x="{gx:.1f}" y="{y0 + len(sigs)*row_h + 18}" font-size="10" fill="#64748b" text-anchor="middle">{gt // 1000} ns</text>')
        gt += step

    for mt, mlabel, mcol in markers:
        if t_start <= mt <= t_end:
            mx = tx(mt)
            elems.append(f'<line x1="{mx:.1f}" y1="{y0 - 16}" x2="{mx:.1f}" y2="{y0 + len(sigs)*row_h}" stroke="{mcol}" stroke-width="1.3" stroke-dasharray="4,3"/>')
            elems.append(f'<text x="{mx:.1f}" y="{y0 - 20}" font-size="9.5" font-weight="700" fill="{mcol}" text-anchor="middle">{esc(mlabel)}</text>')

    for idx, (name, label, width, color) in enumerate(sigs):
        ev = traces.get(name, [])
        ry = y0 + idx * row_h
        mid = ry + row_h / 2
        elems.append(f'<text x="{x_lbl - 12}" y="{mid + 4:.1f}" font-size="11" font-weight="600" fill="#e2e8f0" text-anchor="end">{esc(label)}</text>')
        elems.append(f'<line x1="{x_lbl}" y1="{ry + row_h}" x2="{x_lbl + plot_w}" y2="{ry + row_h}" stroke="#1e293b" stroke-width="0.6"/>')

        pts = [(t_start, val_at(ev, t_start))]
        for et, v in ev:
            if t_start < et < t_end:
                if v != pts[-1][1]:
                    pts.append((et, v))
        pts.append((t_end, pts[-1][1]))

        if width == 1:
            d = []
            for i in range(len(pts) - 1):
                t0, v = pts[i]
                t1 = pts[i + 1][0]
                yy = (ry + 6) if v == "1" else (ry + row_h - 8) if v == "0" else mid
                if i == 0:
                    d.append(f"M{tx(t0):.1f},{yy:.1f}")
                else:
                    d.append(f"L{tx(t0):.1f},{yy:.1f}")
                d.append(f"L{tx(t1):.1f},{yy:.1f}")
            elems.append(f'<path d="{" ".join(d)}" fill="none" stroke="{color}" stroke-width="1.8"/>')
        else:
            for i in range(len(pts) - 1):
                t0, v = pts[i]
                t1 = pts[i + 1][0]
                x1, x2 = tx(t0), tx(t1)
                if x2 - x1 < 1.5:
                    continue
                fill = "#1e293b"
                elems.append(f'<rect x="{x1:.1f}" y="{ry + 5}" width="{x2 - x1:.1f}" height="{row_h - 11}" rx="3" fill="{fill}" stroke="{color}" stroke-width="1.2"/>')
                if x2 - x1 >= 34:
                    txt = fmt_bus(v, width) if width > 3 else f"{int(v, 2) if v.isdigit() else v}"
                    elems.append(f'<text x="{(x1 + x2)/2:.1f}" y="{mid + 3.5:.1f}" font-size="9.5" fill="#f8fafc" text-anchor="middle">{esc(txt)}</text>')

    elems.append(f'<text x="24" y="{h - 12}" font-size="10" fill="#64748b">Generated directly from Icarus Verilog simulation trace build/memshield_sys.vcd (100 MHz clock, 10 ns period)</text>')
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" font-family="JetBrains Mono, Consolas, Inter, monospace">{"".join(elems)}</svg>\n'


def render_bisr_flow() -> str:
    w, h = 980, 360
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" font-family="Inter, Segoe UI, Arial, sans-serif">
  <defs>
    <marker id="ba" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto">
      <path d="M0,1 L9,5 L0,9 z" fill="#334155"/>
    </marker>
  </defs>
  <rect width="{w}" height="{h}" fill="#f8fafc" rx="12"/>
  <text x="26" y="32" font-size="17" font-weight="700" fill="#0f172a">Word-Level BISR / BIRA Flow &amp; Logical-to-Physical Translation</text>
  <text x="26" y="51" font-size="11.5" fill="#475569">Real extra physical words [DEPTH .. DEPTH+NUM_SPARES−1] · volatile even-parity FF repair table (not eFuse/OTP, not physical row redundancy)</text>

  <!-- 5-stage horizontal flow -->
  <rect x="26" y="76" width="166" height="80" rx="8" fill="#dbeafe" stroke="#2563eb" stroke-width="1.4"/>
  <text x="109" y="101" font-size="11.5" font-weight="700" fill="#1e3a8a" text-anchor="middle">1. Test Spares First</text>
  <text x="109" y="119" font-size="9.5" fill="#1e40af" text-anchor="middle">spare_test_start (bit 6)</text>
  <text x="109" y="134" font-size="9.5" fill="#1e40af" text-anchor="middle">March C− on [DEPTH..]</text>
  <text x="109" y="148" font-size="9" fill="#3b82f6" text-anchor="middle">marks spare_ok_q[s]</text>

  <rect x="216" y="76" width="166" height="80" rx="8" fill="#fef3c7" stroke="#d97706" stroke-width="1.4"/>
  <text x="299" y="101" font-size="11.5" font-weight="700" fill="#92400e" text-anchor="middle">2. Physical MBIST</text>
  <text x="299" y="119" font-size="9.5" fill="#b45309" text-anchor="middle">bypass=1 (raw array)</text>
  <text x="299" y="134" font-size="9.5" fill="#b45309" text-anchor="middle">faults cannot hide behind</text>
  <text x="299" y="148" font-size="9" fill="#b45309" text-anchor="middle">active spare mappings</text>

  <rect x="406" y="76" width="166" height="80" rx="8" fill="#fee2e2" stroke="#dc2626" stroke-width="1.4"/>
  <text x="489" y="101" font-size="11.5" font-weight="700" fill="#991b1b" text-anchor="middle">3. BIRA Allocation</text>
  <text x="489" y="119" font-size="9.5" fill="#b91c1c" text-anchor="middle">dup addr → multi_hit=1</text>
  <text x="489" y="134" font-size="9.5" fill="#b91c1c" text-anchor="middle">only healthy free spares</text>
  <text x="489" y="148" font-size="9" fill="#b91c1c" text-anchor="middle">else spare_exhausted=1</text>

  <rect x="596" y="76" width="166" height="80" rx="8" fill="#ede9fe" stroke="#7c3aed" stroke-width="1.4"/>
  <text x="679" y="101" font-size="11.5" font-weight="700" fill="#4c1d95" text-anchor="middle">4. Logical Verify</text>
  <text x="679" y="119" font-size="9.5" fill="#6d28d9" text-anchor="middle">verify_start (bypass=0)</text>
  <text x="679" y="134" font-size="9.5" fill="#6d28d9" text-anchor="middle">March C− remaps via LUT</text>
  <text x="679" y="148" font-size="9" fill="#6d28d9" text-anchor="middle">sets post_repair_verified</text>

  <rect x="786" y="76" width="166" height="80" rx="8" fill="#dcfce7" stroke="#059669" stroke-width="1.4"/>
  <text x="869" y="101" font-size="11.5" font-weight="700" fill="#064e3b" text-anchor="middle">5. Transparent Host</text>
  <text x="869" y="119" font-size="9.5" fill="#065f46" text-anchor="middle">host R/W, RMW &amp; scrub</text>
  <text x="869" y="134" font-size="9.5" fill="#065f46" text-anchor="middle">hit healthy spare word</text>
  <text x="869" y="148" font-size="9" fill="#047857" text-anchor="middle">parity err disables entry</text>

  <line x1="192" y1="116" x2="214" y2="116" stroke="#334155" stroke-width="1.8" marker-end="url(#ba)"/>
  <line x1="382" y1="116" x2="404" y2="116" stroke="#334155" stroke-width="1.8" marker-end="url(#ba)"/>
  <line x1="572" y1="116" x2="594" y2="116" stroke="#334155" stroke-width="1.8" marker-end="url(#ba)"/>
  <line x1="762" y1="116" x2="784" y2="116" stroke="#334155" stroke-width="1.8" marker-end="url(#ba)"/>

  <!-- Concrete mapping example for 1,024-word PYNQ-Z2 array, NUM_SPARES=2 -->
  <rect x="26" y="182" width="926" height="148" rx="9" fill="#ffffff" stroke="#cbd5e1" stroke-width="1.3"/>
  <text x="46" y="206" font-size="12.5" font-weight="700" fill="#0f172a">Example Mapping — DEPTH = 1,024, NUM_SPARES = 2 (PHY_ADDR_W = 11, PHY_DEPTH = 1,026)</text>

  <rect x="46" y="224" width="150" height="44" rx="5" fill="#f1f5f9" stroke="#94a3b8"/>
  <text x="121" y="243" font-size="10.5" font-weight="700" fill="#0f172a" text-anchor="middle">Logical 0x008</text>
  <text x="121" y="259" font-size="9.5" fill="#64748b" text-anchor="middle">clean → miss LUT</text>
  <line x1="196" y1="246" x2="250" y2="246" stroke="#334155" stroke-width="1.5" marker-end="url(#ba)"/>
  <rect x="252" y="224" width="160" height="44" rx="5" fill="#e2e8f0" stroke="#64748b"/>
  <text x="332" y="243" font-size="10.5" font-weight="700" fill="#0f172a" text-anchor="middle">Physical 0x008</text>
  <text x="332" y="259" font-size="9.5" fill="#475569" text-anchor="middle">main array (unchanged)</text>

  <rect x="46" y="276" width="150" height="44" rx="5" fill="#fee2e2" stroke="#dc2626"/>
  <text x="121" y="295" font-size="10.5" font-weight="700" fill="#991b1b" text-anchor="middle">Logical 0x009</text>
  <text x="121" y="311" font-size="9.5" fill="#b91c1c" text-anchor="middle">SA1@bit35 → LUT[0] hit</text>
  <line x1="196" y1="298" x2="250" y2="298" stroke="#dc2626" stroke-width="1.8" marker-end="url(#ba)"/>
  <rect x="252" y="276" width="160" height="44" rx="5" fill="#dcfce7" stroke="#059669"/>
  <text x="332" y="295" font-size="10.5" font-weight="700" fill="#064e3b" text-anchor="middle">Physical 0x400 (1024)</text>
  <text x="332" y="311" font-size="9.5" fill="#065f46" text-anchor="middle">spare #0 (bypassed bad 9)</text>

  <rect x="448" y="224" width="484" height="96" rx="7" fill="#f8fafc" stroke="#94a3b8" stroke-width="1"/>
  <text x="466" y="246" font-size="10.5" font-weight="700" fill="#1e293b">Repair Table Entry CSR Layout (CSR_BISR_ENTRY = 0x1088)</text>
  <text x="466" y="266" font-size="10" font-family="Consolas, monospace" fill="#0f172a">[15:0]  bad_log_addr = 0x0009   [20:16] spare_idx = 0</text>
  <text x="466" y="284" font-size="10" font-family="Consolas, monospace" fill="#0f172a">[21]    valid=1  [22] spare_ok=1  [23] even_parity=^{{1,sp,addr}}</text>
  <text x="466" y="302" font-size="10" font-family="Consolas, monospace" fill="#059669">[24]    multi_hit=1 (duplicate M1/M3/M5 hits → 1 spare consumed)</text>

  <text x="26" y="{h - 12}" font-size="10" fill="#64748b">Source: rtl/memshield_bisr.sv · formal/bisr_bmc.ys (BMC depth 10 + unbounded k=1 induction + 6/6 covers) · tb/memshield_bisr_tb.sv (12/12 checks, 10 scenarios).</text>
</svg>
'''


def main() -> None:
    ASSETS.mkdir(parents=True, exist_ok=True)
    (ASSETS / "architecture.svg").write_text(render_architecture(), encoding="utf-8")
    (ASSETS / "secded_matrix.svg").write_text(render_secded_matrix(), encoding="utf-8")
    (ASSETS / "bisr_flow.svg").write_text(render_bisr_flow(), encoding="utf-8")
    print("Wrote docs/assets/architecture.svg, secded_matrix.svg, and bisr_flow.svg")

    if not VCD_PATH.is_file():
        print(f"Skipping VCD waveforms ({VCD_PATH} not found)")
        return

    base = "memshield_sys_tb.u_dut."
    ctrl = base + "u_ctrl."
    mbist = ctrl + "u_mbist."
    wanted = [
        base + "clk",
        base + "rst_n",
        base + "req_valid",
        base + "req_ready",
        base + "req_we",
        base + "req_is_csr",
        base + "req_addr",
        base + "rsp_valid",
        base + "rsp_err",
        base + "rsp_rdata",
        base + "irq_ce",
        base + "irq_ue",
        base + "mbist_busy",
        base + "mbist_done",
        base + "mbist_fail",
        ctrl + "state_q",
        ctrl + "dec_syndrome_o",
        mbist + "elem_q",
        mbist + "addr_q",
    ]
    traces, max_t = parse_vcd(VCD_PATH, wanted)

    # Locate demand scrub CE event (first time rsp_err == 01)
    ce_t = next((t for t, v in traces[base + "rsp_err"] if v == "01"), 600000)
    win1_start = max(0, ce_t - 60000)
    win1_end = min(max_t, ce_t + 100000)
    # Find when ST_DEMAND_WB (state=010) happens right after ce_t
    wb_t = next((t for t, v in traces[ctrl + "state_q"] if t >= ce_t - 20000 and v == "010"), ce_t + 10000)
    clean_t = next((t for t, v in traces[base + "rsp_valid"] if t > wb_t + 15000 and v == "1"), ce_t + 60000)

    sigs_ecc = [
        (base + "clk", "clk", 1, "#38bdf8"),
        (base + "req_valid", "req_valid", 1, "#a78bfa"),
        (base + "req_ready", "req_ready", 1, "#34d399"),
        (base + "req_we", "req_we", 1, "#fbbf24"),
        (base + "req_addr", "req_addr[3:0]", 4, "#94a3b8"),
        (ctrl + "state_q", "fsm_state", 3, "#c084fc"),
        (ctrl + "dec_syndrome_o", "syndrome[6:0]", 7, "#fb923c"),
        (base + "rsp_valid", "rsp_valid", 1, "#2dd4bf"),
        (base + "rsp_err", "rsp_err[1:0]", 2, "#f87171"),
        (base + "rsp_rdata", "rsp_rdata[31:0]", 32, "#60a5fa"),
        (base + "irq_ce", "irq_ce", 1, "#fbbf24"),
    ]
    (ASSETS / "waveform_ecc_scrub.svg").write_text(
        render_waveform_svg(
            "Waveform — Single-Bit Fault Correction & Demand Scrub Healing",
            "Live 1-bit flip on data bit 11 (addr 0x5, 0xCAFEBABE): corrected on read (rsp_err=1), atomically rewritten in ST_DEMAND_WB (state=2), next read clean (rsp_err=0).",
            traces,
            sigs_ecc,
            win1_start,
            win1_end,
            markers=[
                (ce_t, "CE + irq_ce", "#fbbf24"),
                (wb_t, "ST_DEMAND_WB", "#c084fc"),
                (clean_t, "Healed (err=0)", "#34d399"),
            ],
        ),
        encoding="utf-8",
    )

    # Locate first mbist_fail rising edge (stuck-at-1 on ECC bit 36 at addr 11)
    mf_t = next((t for t, v in traces[base + "mbist_fail"] if v == "1"), max_t // 2)
    win2_start = max(0, mf_t - 90000)
    win2_end = min(max_t, mf_t + 90000)
    sigs_mbist = [
        (base + "clk", "clk", 1, "#38bdf8"),
        (ctrl + "state_q", "fsm_state", 3, "#c084fc"),
        (base + "mbist_busy", "mbist_busy", 1, "#34d399"),
        (mbist + "elem_q", "march_elem", 3, "#fbbf24"),
        (mbist + "addr_q", "mbist_addr", 4, "#60a5fa"),
        (base + "mbist_fail", "mbist_fail", 1, "#f87171"),
        (base + "mbist_done", "mbist_done", 1, "#2dd4bf"),
    ]
    (ASSETS / "waveform_mbist_saf.svg").write_text(
        render_waveform_svg(
            "Waveform — March C− MBIST Detecting Persistent Stuck-At Fault on ECC Bit 36",
            "Mode 2'b11 injects stuck-at-1 on (addr=0xB, bit=36). March C− sweeps M0..M5 directly over 39-bit raw codewords and latches mbist_fail with exact failing address & bitmask.",
            traces,
            sigs_mbist,
            win2_start,
            win2_end,
            markers=[(mf_t, "SAF1 caught @ 0xB", "#f87171")],
        ),
        encoding="utf-8",
    )
    print(f"Wrote waveform SVGs from {VCD_PATH} (ce_t={ce_t}, mbist_fail_t={mf_t})")


if __name__ == "__main__":
    main()
