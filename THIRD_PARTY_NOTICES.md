# Third-Party Notices

The project is licensed under the MIT License (see [LICENSE](LICENSE)). The files below are not covered by it; each keeps its own license and copyright, as stated in the file or by its owner.

## Apache License 2.0

| Path | Copyright | Source |
|---|---|---|
| `tech/ihp-sg13g2/sg13g2_stdcell_typ_1p20V_25C.lib` | 2024 IHP PDK Authors | IHP SG13G2 open PDK (header in the file) |
| `tinytapeout/test/ihp_sram/RM_IHPSG13_1P_256x64_c2_bm_bist.v`, `tinytapeout/test/ihp_sram/RM_IHPSG13_1P_core_behavioral_bm_bist.v` | 2023 IHP PDK Authors | IHP SG13G2 open PDK SRAM models (header in the file) |
| `docs/references/tinytapeout-ihp/ttihp-sram-test-project.v` | 2024 Uri Shkaed | Tiny Tapeout IHP SRAM test project (header in the file) |
| `docs/references/tinytapeout-ihp/ttihp-sram-test-README.md` | Uri Shaked and Tiny Tapeout contributors | [ttihp-sram-test](https://github.com/urish/ttihp-sram-test) |
| `docs/references/tinytapeout-ihp/ttihp-verilog-template-README.md`, `docs/references/tinytapeout-ihp/info.yaml.example` | Tiny Tapeout contributors | [ttihp-verilog-template](https://github.com/TinyTapeout/ttihp-verilog-template) |
| `tinytapeout/test/test.py` | 2026 John Fabienke | Based on the Tiny Tapeout IHP Verilog template; keeps its `SPDX-License-Identifier: Apache-2.0` header |
| `tinytapeout/odb_stripes.py`, `tinytapeout/odb_sram_diodes.py` | kdp1965 (author kpettit-kii) | [ihp-um-janestreet-prism](https://github.com/kdp1965/ihp-um-janestreet-prism), commit `98bb6d8`. Code unmodified, with a source note added at the top |
| `tinytapeout/librelane_plugin_proto_emu.py` | kdp1965 (author kpettit-kii), with changes by John Fabienke | Adapted from `librelane_plugin_prism_pdn.py` in the same project and commit |
| `tinytapeout/src/pdn_cfg.tcl` | 2025 LibreLane Contributors | LibreLane 3.1.0.dev3, without its per-macro grid (header in the file) |
| `hardware/tt-proto-wing/TT_Pmod.pretty/PinHeader_2x06_P2.54mm_PMODPeriph2B.kicad_mod` | Tiny Tapeout contributors | [Peripheral footprint library](https://github.com/TinyTapeout/kicad-tinytapeout-pmod-lib/tree/9ee6345a6153ca20004fca47eec910166af836d7), with board-edge silkscreen and STEP path edits. [License](hardware/tt-proto-wing/TT_Pmod.pretty/LICENSE) |

## MIT License (Jane Street)

| Path | Copyright | Source |
|---|---|---|
| `docs/references/hardcaml/hardcaml-README.md`, `docs/references/hardcaml/hardcaml-manual-index.md` | 2018–2026 Jane Street Group, LLC | [hardcaml](https://github.com/janestreet/hardcaml), under its [MIT License](https://github.com/janestreet/hardcaml/blob/master/LICENSE.md) |
| `docs/references/hardcaml/hardcaml_circuits-README.md` | 2020–2026 Jane Street Group, LLC | [hardcaml_circuits](https://github.com/janestreet/hardcaml_circuits), under its [MIT License](https://github.com/janestreet/hardcaml_circuits/blob/master/LICENSE.md) |

## JLCEDA/EasyEDA connector model

The HR911105A STEP file comes from the JLCEDA/EasyEDA Official Library, component C12074. JLCEDA/EasyEDA retains the rights to the library model. [Original notice](hardware/tt-proto-wing/models/HR911105A-notice.txt) · [Component record](https://easyeda.com/component/98f7ca62f47e0043e9aec7981d9b59d0) · [JLCEDA](https://lceda.cn/) · [EasyEDA](https://easyeda.com/)

## Vendor reference documents

Vendor manuals and slide decks are not included in this repository. [`docs/references/README.md`](docs/references/README.md) links to the publishers' own copies.
