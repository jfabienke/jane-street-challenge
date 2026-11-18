"""Generate the Rev A four-pole terminal preview from the METZ 310591 drawing.
Run with: uv run --python 3.12 --with cadquery-ocp-novtk==8.0.1.1.0 generate_terminal.py OUTPUT.step
"""

import argparse
from math import radians

from OCP.BRepAlgoAPI import BRepAlgoAPI_Cut
from OCP.BRepBuilderAPI import (
    BRepBuilderAPI_MakeFace,
    BRepBuilderAPI_MakePolygon,
    BRepBuilderAPI_Transform,
)
from OCP.BRepCheck import BRepCheck_Analyzer
from OCP.BRepPrimAPI import BRepPrimAPI_MakeBox, BRepPrimAPI_MakeCylinder, BRepPrimAPI_MakePrism
from OCP.gp import gp_Ax1, gp_Ax2, gp_Dir, gp_Pnt, gp_Trsf, gp_Vec
from OCP.IFSelect import IFSelect_RetDone
from OCP.Quantity import Quantity_Color, Quantity_TOC_RGB
from OCP.STEPCAFControl import STEPCAFControl_Writer
from OCP.STEPControl import STEPControl_AsIs
from OCP.TCollection import TCollection_ExtendedString
from OCP.TDataStd import TDataStd_Name
from OCP.TDocStd import TDocStd_Document
from OCP.TopLoc import TopLoc_Location
from OCP.XCAFDoc import XCAFDoc_ColorType, XCAFDoc_DocumentTool


def box(x, y, z, width, depth, height):
    return BRepPrimAPI_MakeBox(gp_Pnt(x, y, z), width, depth, height).Shape()


def cylinder(x, y, z, radius, length, axis=(0, 0, 1)):
    centerline = gp_Ax2(gp_Pnt(x, y, z), gp_Dir(*axis))
    return BRepPrimAPI_MakeCylinder(centerline, radius, length).Shape()


def cut(solid, tool):
    return BRepAlgoAPI_Cut(solid, tool).Shape()


def write_terminal(output):
    document = TDocStd_Document(TCollection_ExtendedString("wing"))
    shapes = XCAFDoc_DocumentTool.ShapeTool_s(document.Main())
    colors = XCAFDoc_DocumentTool.ColorTool_s(document.Main())
    assembly = shapes.NewShape()
    TDataStd_Name.Set_s(assembly, TCollection_ExtendedString("RT06304HBWC"))

    def add_part(solid, name, rgb):
        if not BRepCheck_Analyzer(solid).IsValid():
            raise ValueError(f"Invalid solid: {name}")
        label = shapes.AddShape(solid, False)
        TDataStd_Name.Set_s(label, TCollection_ExtendedString(name))
        colors.SetColor(label, Quantity_Color(*rgb, Quantity_TOC_RGB), XCAFDoc_ColorType.XCAFDoc_ColorGen)
        shapes.AddComponent(assembly, label, TopLoc_Location())

    # Pad 1 is the origin. The body extends toward the wire entry along -Y.
    outline = BRepBuilderAPI_MakePolygon()
    for y, z in [(-3.7, 0), (2.8, 0), (2.8, 8.2), (-2.05, 8.2), (-3.7, 5.22)]:
        outline.Add(gp_Pnt(-1.75, y, z))
    outline.Close()
    face = BRepBuilderAPI_MakeFace(outline.Wire()).Face()
    housing = BRepPrimAPI_MakePrism(face, gp_Vec(14, 0, 0)).Shape()
    silver = (0.65, 0.68, 0.70)

    for index, slot_angle in enumerate([39, 52, 44, 61]):
        x = 3.5 * index
        pole = index + 1
        housing = cut(housing, cylinder(x, 0, 4.05, 1.36, 4.4))
        housing = cut(housing, box(x - 1.4, -3.72, 0.38, 2.8, 4.88, 4.79))
        housing = cut(housing, cylinder(x, 0, -0.1, 0.46, 0.6))

        clamp = box(x - 1.1, -2.65, 1.02, 2.2, 3.7, 2.85)
        clamp = cut(clamp, cylinder(x, -2.8, 2.2, 0.84, 4.1, (0, 1, 0)))
        add_part(clamp, f"Wire clamp {pole}", silver)
        add_part(cylinder(x, 0, -3.4, 0.45, 4.42), f"Solder pin {pole}", silver)

        head = cylinder(x, 0, 5.66, 1.16, 0.73)
        slot = box(x - 1.6, -0.16, 6, 3.2, 0.32, 0.65)
        turn = gp_Trsf()
        turn.SetRotation(gp_Ax1(gp_Pnt(x, 0, 0), gp_Dir(0, 0, 1)), radians(slot_angle))
        head = cut(head, BRepBuilderAPI_Transform(slot, turn, True).Shape())
        add_part(head, f"Slotted screw {pole}", (0.74, 0.76, 0.78))
        add_part(cylinder(x, 0, 3.87, 0.8, 1.79), f"Screw shaft {pole}", silver)

    add_part(housing, "Black PA66 housing", (0.032, 0.036, 0.042))
    shapes.UpdateAssemblies()
    writer = STEPCAFControl_Writer()
    writer.SetColorMode(True)
    writer.SetNameMode(True)
    if not writer.Transfer(document, STEPControl_AsIs) or writer.Write(output) != IFSelect_RetDone:
        raise RuntimeError(f"STEP export failed: {output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", help="destination STEP file")
    write_terminal(parser.parse_args().output)
