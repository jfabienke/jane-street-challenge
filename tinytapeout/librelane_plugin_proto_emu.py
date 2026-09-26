"""
LibreLane project steps for tt_um_proto_emu (IHP SG13CMOS5L, 6x4 tile with one
RM_IHPSG13_1P_256x64_c2_bm_bist SRAM macro).

Adapted from kdp1965/ihp-um-janestreet-prism (librelane_plugin_prism_pdn.py,
commit 98bb6d8, Apache-2.0), which closed DRC + LVS + the Tiny Tapeout precheck
with IHP 1P SRAM macros on the same tile template.  The CFGMEM-specific
placement keep-out step of the original is not used here.

LibreLane imports every module on the Python path whose name starts with
``librelane_plugin_`` (librelane/plugins.py).  ``python -m librelane`` puts the
working directory on that path, and both the Tiny Tapeout GDS action and
``tt_tool.py --harden`` run it from the repository root, so this file (and the
two odb_*.py scripts next to it) must stay at the repository root.
src/config.json inserts the steps through ``meta.substituting_steps``:

    "+OpenROAD.GeneratePDN":          "Project.ExtendPowerStripes"
    "+OpenROAD.ResizerTimingPostCTS": "Project.DiodesOnSramPins"

It also patches one LibreLane/netgen interaction (see the bottom of the file).
"""
import os
from typing import List

from librelane.steps import Step
from librelane.steps.odb import OdbpyStep
from librelane.steps.step import CompositeStep
from librelane.steps.openroad import DetailedPlacement

HERE = os.path.dirname(os.path.abspath(__file__))


# --- Power: the tile PDN is a single layer of Metal4 stripes (no horizontal
# straps), so the SRAM's Metal4 VDD!/VDDARRAY!/VSS! columns can only be fed by
# stripes running straight over them.  pdngen trims its stripes around the
# macro; this step replaces the stripes crossing the macro by full-height
# stripes on the macro's own columns and tidies the power pins so every
# VPWR/VGND port rect reaches both tile edges (Tiny Tapeout pin check).
@Step.factory.register()
class ExtendPowerStripes(OdbpyStep):
    id = "Project.ExtendPowerStripes"
    name = "Extend Power Stripes Over Macros"

    def get_script_path(self):
        return os.path.join(HERE, "odb_stripes.py")


# --- Antenna: the IHP SRAM LEF carries no antenna data, so the rule-based
# antenna check cannot see the nets driving the macro inputs.  One diode per
# SRAM signal input pin, then a detailed placement to legalise them, just
# before the first global routing.
@Step.factory.register()
class SramPinDiodePlacement(OdbpyStep):
    id = "Project.SramPinDiodePlacement"
    name = "Diodes on SRAM Input Pins"

    def get_script_path(self):
        return os.path.join(HERE, "odb_sram_diodes.py")

    def get_command(self) -> List[str]:
        cell, pin = self.config["DIODE_CELL"].split("/")
        return super().get_command() + [
            "--diode-cell", cell,
            "--diode-pin", pin,
            "--macro-prefix", "RM_IHPSG13",
        ]


@Step.factory.register()
class DiodesOnSramPins(CompositeStep):
    id = "Project.DiodesOnSramPins"
    name = "Diodes on SRAM Pins"
    Steps = [SramPinDiodePlacement, DetailedPlacement]


# --- LVS: netgen writes the SRAM's power pin names (VDD!, VSS!, VDDARRAY!)
# into its LVS JSON with a stray backslash ("\VDD!"), which is not a valid JSON
# escape, and librelane.steps.netgen.LVS dies in json.loads before the LVS
# checker runs.  Give that module a json namespace whose loads() doubles such
# backslashes on a parse error (the metrics only count entries).
import json as _json  # noqa: E402
import re as _re  # noqa: E402
import types as _types  # noqa: E402

import librelane.steps.netgen as _netgen  # noqa: E402

_BAD_ESCAPE = _re.compile(r'\\(\\|[^"\\/bfnrtu])')


def _repair_escapes(s):
    return _BAD_ESCAPE.sub(
        lambda m: "\\\\" if m.group(1) == "\\" else "\\\\" + m.group(1), s
    )


def _loads_repairing_escapes(s, *args, **kwargs):
    try:
        return _json.loads(s, *args, **kwargs)
    except _json.JSONDecodeError:
        return _json.loads(_repair_escapes(s), *args, **kwargs)


_netgen.json = _types.SimpleNamespace(
    loads=_loads_repairing_escapes,
    load=_json.load,
    dumps=_json.dumps,
    dump=_json.dump,
    JSONDecodeError=_json.JSONDecodeError,
)
