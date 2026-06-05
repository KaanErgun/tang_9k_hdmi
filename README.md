# Tang Nano 9K — HDMI Rainbow

A 720p60 HDMI/DVI **rainbow screen** for the Sipeed Tang Nano 9K
(Gowin GW1NR-9C). Plug the board into a monitor over HDMI and you get a smooth
full-spectrum rainbow gradient that slowly scrolls across the screen.

## How it works

```
27 MHz xtal ──rPLL──► 371.25 MHz  (TMDS serial clock, 5× pixel)
                         │
                         └─CLKDIV ÷5─► 74.25 MHz (pixel clock)

pixel clock ─► video timing (1280×720) ─► rainbow color ─► TMDS 8b/10b encode
            ─► OSER10 10:1 DDR serialize ─► ELVDS_OBUF ─► HDMI TMDS pairs
```

- **Timing** — standard CEA-861 720p60: 1280×720 active, 1650×750 total,
  positive H/V sync.
- **Rainbow** — the horizontal position is mapped onto a 1536-step
  (6 × 256) HSV color wheel that spans exactly the 1280 active pixels. A
  per-frame offset scrolls it (~6 s per full cycle).
- **DVI output** — each of R/G/B is 8b/10b encoded ([`tmds_encoder.vhdl`](src/vhdl/tmds_encoder.vhdl),
  DVI 1.0 algorithm), serialized 10:1 with `OSER10` (DDR, so 5× pixel clock),
  and driven as a pseudo-differential pair with `ELVDS_OBUF`. The blue channel
  carries HSYNC/VSYNC during blanking. No audio / HDMI data islands — it is
  plain DVI, which every HDMI monitor accepts.

This is DVI-over-HDMI (video only); it works with any HDMI display.

## Files

| File | Purpose |
|------|---------|
| [src/vhdl/tang_9k_hdmi.vhdl](src/vhdl/tang_9k_hdmi.vhdl) | Top level: PLL, timing, rainbow, serializers, output buffers |
| [src/vhdl/tmds_encoder.vhdl](src/vhdl/tmds_encoder.vhdl) | DVI TMDS 8b/10b encoder |
| [src/const/tang-nano-9k.cst](src/const/tang-nano-9k.cst) | Pin constraints |

## Pin map

| Signal | Pins (P,N) |
|--------|-----------|
| `clk` (27 MHz) | 52 |
| `resetn` (button S1) | 4 |
| `tmds_clk_p/n` | 69, 68 |
| `tmds_d_p/n[0]` (blue) | 71, 70 |
| `tmds_d_p/n[1]` (green) | 73, 72 |
| `tmds_d_p/n[2]` (red) | 75, 74 |

`led[0]` (active-low) lights when the PLL is locked — a quick "alive" check.

## Build

Use the **SynthesisDeck** extension: click **Build & Program** (or run
*SynthesisDeck: Build & Program* from the Command Palette). It reads
`fpga-project.toml` and runs the whole flow in its Docker image.

Verified: synthesis → place & route → bitstream all pass,
`pixel_clk` Fmax ≈ **142 MHz** (720p needs 74.25 MHz),
`build/tang_9k_hdmi.fs` generated.

## Toolchain notes (things that bite on this flow)
- **ASCII only in HDL** — the Yosys GHDL front-end rejects non-ASCII bytes even
  inside comments.
- **No `-noiopads`** — `synth_gowin` must insert the I/O buffers. The diff path
  has to be `ELVDS_OBUF → OBUF → top port`; that is exactly what the automatic
  `iopadmap` produces, and what `nextpnr`'s `pack_diff_iobs` expects.
- **Scalar `_p`/`_n` port names** — the `.cst` comma syntax (`IO_LOC "x_p" P,N;`)
  constrains the negative pad by replacing a trailing `_p` with `_n`, so the
  ports must end in `_p`/`_n` (a bus like `tmds_d_p[0]` would not match).

## Quick VHDL syntax check (no synthesis)
```sh
ghdl -a --std=93c src/vhdl/tmds_encoder.vhdl src/vhdl/tang_9k_hdmi.vhdl
```
