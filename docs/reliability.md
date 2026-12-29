# MemShield Reliability & Scrubber-Sizing Analysis

Reproduced by [`scripts/reliability_calc.py`](../scripts/reliability_calc.py) (exact `math.expm1` precision, no floating-point underflow).

## Analytical Model

For a `DEPTH`-word Hsiao SECDED `(39,32)` SRAM array exposed to a per-bit soft-error rate `SER` ($\lambda_{\text{bit}} = \text{FIT/Mb} \times 10^{-15}\ \text{failures/h}$):

- **Unprotected `32`-bit array (SDC on any 1-bit flip):**
  $$\lambda_{\text{unprot}} = N \cdot 32 \cdot \lambda_{\text{bit}}, \qquad P_{\text{fail}}(T) = 1 - e^{-\lambda_{\text{unprot}} T}$$
- **SECDED `(39,32)` without scrubbing (2nd hit in same 39-bit word causes UE):**
  $$P_{\text{UE,no-scrub}}(T) \approx 1 - \exp\!\left(-\tfrac{1}{2} N \binom{39}{2} \lambda_{\text{bit}}^2 T^2\right), \qquad \binom{39}{2} = 741$$
- **SECDED `(39,32)` with periodic MemShield scrubbing (sweep period $T_{\text{sweep}} = N \cdot (\text{interval}+2)/f_{\text{clk}}$):**
  $$\lambda_{\text{UE,scrub}} \approx N \cdot 741 \cdot \lambda_{\text{bit}}^2 \cdot T_{\text{sweep}}, \qquad P_{\text{UE,scrub}}(T) = 1 - e^{-\lambda_{\text{UE,scrub}} T}$$
- **Triple-bit silent miscorrection rate** (using exact measured fraction `9,136 / 9,139 = 99.967%` from `scripts/secded_ref.py`):
  $$\lambda_{\text{SDC3}} \approx N \binom{39}{3} \lambda_{\text{bit}}^3 T_{\text{sweep}}^2 \cdot \frac{9136}{9139}, \qquad \binom{39}{3} = 9{,}139$$

## PYNQ-Z2 4 KiB Array (`DEPTH = 1,024`, `f = 100 MHz`, `SCRUB_INTERVAL = 1,000`)

- **Full-array sweep period:** `10.260 ms`
- **Idle memory bandwidth overhead:** **`0.200%`** (`2` cycles per `1,002` idle cycles; host always has strict priority)
- **Mission horizon:** `10` years (`87,600` hours)

| Environment | `FIT/Mbit` | Unprotected `MTTF` | ECC-only `P(UE, 10 yr)` | ECC + Scrub `P(UE, 10 yr)` | UE Risk Reduction |
| --- | ---: | ---: | ---: | ---: | ---: |
| Terrestrial SRAM (typ) | `1,000` | `3,484 yr` | `2.911 × 10⁻⁹` | **`1.894 × 10⁻¹⁹`** | **`1.54 × 10¹⁰×`** |
| High-alt / Automotive | `10,000` | `348 yr` | `2.911 × 10⁻⁷` | **`1.894 × 10⁻¹⁷`** | **`1.54 × 10¹⁰×`** |
| Harsh LEO Radiation | `1,000,000` | **`3.48 yr`** | `2.907 × 10⁻³` | **`1.894 × 10⁻¹³`** | **`1.53 × 10¹⁰×`** |

Even in a harsh LEO environment (`10⁶ FIT/Mbit`), an unprotected 4 KiB array has a **`94.3%`** chance of silent corruption over 10 years, ECC-only lowers it to `0.29%` UE, and MemShield background scrubbing (at only **`0.2%`** idle bandwidth) pushes 10-year UE probability down to **`1.89 × 10⁻¹³`** (`MTTF ≈ 5.28 × 10¹³ yr`, triple-bit SDC rate `7.60 × 10⁻³² /h`).

## ASIC 64 B Macro (`DEPTH = 16`, `f = 50 MHz`, `SCRUB_INTERVAL = 16`)

- **Full-array sweep period:** `0.006 ms` (`5.76 µs`)
- **Idle memory bandwidth overhead:** `11.111%` (default reset setting; raise `SCRUB_INTERVAL` to `1,000` for `0.200%` overhead)
- **Harsh LEO 10-yr `P(UE)`:** `4.549 × 10⁻⁵` (ECC-only) → **`1.662 × 10⁻¹⁸`** (scrubbed, **`2.74 × 10¹³×`** reduction)

> **Model assumptions:** Assumes independent single-event upsets (SEUs) without multi-bit physical cell upsets (MCUs) caused by a single particle strike across adjacent columns; physical interleaving or BCH/RS coding is required to mitigate correlated MCUs.
