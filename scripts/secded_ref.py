#!/usr/bin/env python3
"""Golden Python reference model for OpenTitan prim_secded_39_32 (Hsiao 39,32).

Exhaustively verifies:
  - 0-bit errors (clean codeword)
  - All 39 single-bit fault positions (data bits 0..31 and check bits 32..38)
  - All 741 double-bit fault pairs C(39, 2)
  - Triple-bit fault characterization C(39, 3) = 9,139 (exact detected vs miscorrected)
"""
from __future__ import annotations

import argparse
import itertools
import json
from pathlib import Path

# Parity masks copied directly from OpenTitan prim_secded_39_32_{enc,dec}.sv
ENC_MASKS = [
    0x2606BD25,
    0xDEBA8050,
    0x413D89AA,
    0x31234ED1,
    0xC2C1323B,
    0x2DCC624C,
    0x98505586,
]

DEC_MASKS = [ENC_MASKS[i] | (1 << (32 + i)) for i in range(7)]

# Column syndrome for each data bit 0..31 (matches prim_secded_39_32_dec.sv)
DATA_SYNDROMES = [
    0x19, 0x54, 0x61, 0x34, 0x1A, 0x15, 0x2A, 0x4C,
    0x45, 0x38, 0x49, 0x0D, 0x51, 0x31, 0x68, 0x07,
    0x1C, 0x0B, 0x25, 0x26, 0x46, 0x0E, 0x70, 0x32,
    0x2C, 0x13, 0x23, 0x62, 0x4A, 0x29, 0x16, 0x52,
]


def parity(val: int) -> int:
    return val.bit_count() & 1


def encode(data: int) -> int:
    data &= 0xFFFFFFFF
    cw = data
    for i, m in enumerate(ENC_MASKS):
        cw |= parity(data & m) << (32 + i)
    return cw


def decode(cw: int) -> tuple[int, int, int]:
    """Returns (corrected_data, syndrome, err) where err: 0=none, 1=CE, 2=UE."""
    cw &= (1 << 39) - 1
    syn = 0
    for i, m in enumerate(DEC_MASKS):
        syn |= parity(cw & m) << i
    data = cw & 0xFFFFFFFF
    for bit, col in enumerate(DATA_SYNDROMES):
        if syn == col:
            data ^= 1 << bit
    err0 = parity(syn)
    err1 = int(syn != 0 and err0 == 0)
    err = err0 | (err1 << 1)
    return data, syn, err


def verify_all(data_patterns: list[int]) -> dict:
    # Check matrix consistency: every data column equals DATA_SYNDROMES[b]
    for b in range(32):
        col = sum(((ENC_MASKS[r] >> b) & 1) << r for r in range(7))
        assert col == DATA_SYNDROMES[b], f"Column mismatch at bit {b}: {col:#x} vs {DATA_SYNDROMES[b]:#x}"

    col_weights = [DATA_SYNDROMES[b].bit_count() for b in range(32)] + [1] * 7
    row_weights = [m.bit_count() for m in ENC_MASKS]

    clean_ok = 0
    single_ok = 0
    double_ok = 0
    for d in data_patterns:
        cw = encode(d)
        dec_d, syn, err = decode(cw)
        assert dec_d == d and syn == 0 and err == 0
        clean_ok += 1

        for i in range(39):
            dec_d, syn, err = decode(cw ^ (1 << i))
            assert dec_d == d and err == 1 and syn != 0, f"Single fail d={d:#x} bit={i}"
            single_ok += 1

        for i, j in itertools.combinations(range(39), 2):
            dec_d, syn, err = decode(cw ^ (1 << i) ^ (1 << j))
            assert err == 2 and syn != 0, f"Double fail d={d:#x} pair=({i},{j})"
            double_ok += 1

    # Exact linear characterization of all C(39, 3) = 9,139 triple-bit errors (independent of d)
    base_cw = encode(0)
    triple_total = 0
    triple_flagged_ce = 0
    triple_flagged_ue = 0
    triple_silent = 0
    triple_miscorrect = 0
    for i, j, k in itertools.combinations(range(39), 3):
        dec_d, syn, err = decode(base_cw ^ (1 << i) ^ (1 << j) ^ (1 << k))
        triple_total += 1
        if err == 0:
            triple_silent += 1
        elif err == 1:
            triple_flagged_ce += 1
            if dec_d != 0:
                triple_miscorrect += 1
        elif err == 2:
            triple_flagged_ue += 1

    return {
        "patterns": len(data_patterns),
        "code_n": 39,
        "code_k": 32,
        "check_bits": 7,
        "single_positions": 39,
        "double_pairs": 741,
        "clean_passed": clean_ok,
        "single_passed": single_ok,
        "double_passed": double_ok,
        "data_col_weights": sorted(set(col_weights[:32])),
        "check_col_weights": sorted(set(col_weights[32:])),
        "enc_row_weights": row_weights,
        "triple_total": triple_total,
        "triple_flagged_ue": triple_flagged_ue,
        "triple_flagged_ce_miscorrect": triple_miscorrect,
        "triple_flagged_ce_exact_or_check": triple_flagged_ce - triple_miscorrect,
        "triple_silent": triple_silent,
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--json-out", type=Path, default=None)
    args = parser.parse_args()

    patterns = [
        0x00000000, 0xFFFFFFFF, 0xAAAAAAAA, 0x55555555,
        0xDEADBEEF, 0xCAFEBABE, 0x12345678, 0x87654321,
        0x00000001, 0x80000000, 0x0000FFFF, 0xFFFF0000,
    ]
    res = verify_all(patterns)
    print(f"PASS: SECDED(39,32) clean={res['clean_passed']}/{len(patterns)} "
          f"single={res['single_passed']}/{len(patterns)*39} "
          f"double={res['double_passed']}/{len(patterns)*741}")
    print(f"INFO: column weights data={res['data_col_weights']} check={res['check_col_weights']} "
          f"enc_row_weights={res['enc_row_weights']}")
    print(f"INFO: 3-bit errors (n={res['triple_total']}): "
          f"flagged_CE_miscorrect={res['triple_flagged_ce_miscorrect']} "
          f"flagged_UE={res['triple_flagged_ue']} silent={res['triple_silent']}")
    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(json.dumps(res, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
