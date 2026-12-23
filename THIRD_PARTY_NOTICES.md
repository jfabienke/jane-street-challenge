# Third-Party Notices

The project is licensed under the MIT License (see [LICENSE](LICENSE)). The files below are not covered by it; each keeps its own license and copyright, as stated in the file or by its owner.

## Apache License 2.0

| Path | Copyright | Source |
|---|---|---|
| `tech/ihp-sg13g2/sg13g2_stdcell_typ_1p20V_25C.lib` | 2024 IHP PDK Authors | IHP SG13G2 open PDK (header in the file) |
| `tinytapeout/test/ihp_sram/RM_IHPSG13_1P_256x64_c2_bm_bist.v`, `tinytapeout/test/ihp_sram/RM_IHPSG13_1P_core_behavioral_bm_bist.v` | 2023 IHP PDK Authors | IHP SG13G2 open PDK SRAM models (header in the file) |
| `docs/references/tinytapeout-ihp/ttihp-sram-test-project.v` | 2024 Uri Shkaed | Tiny Tapeout IHP SRAM test project (header in the file) |
| `tinytapeout/test/test.py` | 2026 John Fabienke | Based on the Tiny Tapeout IHP Verilog template; keeps its `SPDX-License-Identifier: Apache-2.0` header |
| `tinytapeout/odb_stripes.py`, `tinytapeout/odb_sram_diodes.py` | kdp1965 (author kpettit-kii) | [ihp-um-janestreet-prism](https://github.com/kdp1965/ihp-um-janestreet-prism), commit `98bb6d8`. Code unmodified, with a source note added at the top |
| `tinytapeout/librelane_plugin_proto_emu.py` | kdp1965 (author kpettit-kii), with changes by John Fabienke | Adapted from `librelane_plugin_prism_pdn.py` in the same project and commit |
| `tinytapeout/src/pdn_cfg.tcl` | 2025 LibreLane Contributors | LibreLane 3.1.0.dev3, without its per-macro grid (header in the file) |
| `hardware/tt-proto-wing/TT_Pmod.pretty/PinHeader_2x06_P2.54mm_PMODPeriph2B.kicad_mod` | Tiny Tapeout contributors | [Peripheral footprint library](https://github.com/TinyTapeout/kicad-tinytapeout-pmod-lib/tree/9ee6345a6153ca20004fca47eec910166af836d7), with board-edge silkscreen and STEP path edits. [License](hardware/tt-proto-wing/TT_Pmod.pretty/LICENSE) |

## JLCEDA/EasyEDA connector model

The HR911105A STEP file comes from the JLCEDA/EasyEDA Official Library, component C12074. JLCEDA/EasyEDA retains the rights to the library model. [Original notice](hardware/tt-proto-wing/models/HR911105A-notice.txt) · [Component record](https://easyeda.com/component/98f7ca62f47e0043e9aec7981d9b59d0) · [JLCEDA](https://lceda.cn/) · [EasyEDA](https://easyeda.com/)

## Third-party reference documents

The plain-text study extracts in `docs/references/` (`.txt` files derived from vendor manuals and Hot Chips decks) belong to their respective publishers (AMD, NVIDIA, NXP, Raspberry Pi, Texas Instruments). Original vendor PDFs are linked upstream in [`docs/references/README.md`](docs/references/README.md) rather than redistributed in this repository; the local `.txt` extracts are kept for offline study only and are not covered by the MIT License.
