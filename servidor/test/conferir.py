"""Abre os arquivos do servidor com bibliotecas de fora e confere as medidas da casa de teste."""
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

import ezdxf
import ifcopenshell
import ifcopenshell.geom
import ifcopenshell.util.element
import ifcopenshell.util.shape
import ifcopenshell.validate

folder = Path(sys.argv[1])

logger = ifcopenshell.validate.json_logger()
model = ifcopenshell.open(folder / "ifc.ifc")
ifcopenshell.validate.validate(model, logger, express_rules=True)
for s in logger.statements:
    print(s)
assert not logger.statements, "o IFC não segue o esquema"
assert model.schema == "IFC4"
assert [round(s.Elevation, 2) for s in model.by_type("IfcBuildingStorey")] == [0, 2.9]

settings = ifcopenshell.geom.settings()


def volume(item):
    return ifcopenshell.util.shape.get_volume(ifcopenshell.geom.create_shape(settings, item).geometry)


def near(got, want, what):
    assert abs(got - want) < 1e-3, f"{what}: {got}, esperado {want}"


spaces = {s.Name: volume(s) for s in model.by_type("IfcSpace")}
assert set(spaces) == {"Sala", "Quarto", "Suíte"}
near(spaces["Sala"], 4 * 3 * 2.7, "Sala")
near(spaces["Quarto"], 3 * 3 * 2.7, "Quarto")
walls = {w.Name: w for w in model.by_type("IfcWall")}
# O quarto fica atrás de 2,15 m da parede da porta, com 15 cm de vazio: ali a sala leva metade. No resto são 15 cm,
# as pontas crescem em esquadria até as paredes do lado, de 15 e 20 cm, e a porta sai furada.
base = 2.15 * 0.075 + 0.15 * 0.075 / 2 + 1.85 * 0.15 + 0.2 * 0.15 / 2
near(volume(walls["Sala A"]), base * 2.7 - 0.8 * 2.1 * 0.075, "parede com porta")
near(volume(walls["Suíte B"]), 0.15 * (3 + 3.3) / 2 * 1.1, "parede baixa")
assert ifcopenshell.util.element.get_psets(walls["Sala B"])["Levantamento LiDAR"]["Espessura da parede (m)"] == "0,20"
beam, = model.by_type("IfcBeam")
near(volume(beam), 0.2 * 0.3 * 3, "viga")
doors = {ifcopenshell.util.element.get_container(d).Name + str(i): d.OperationType for i, d in enumerate(model.by_type("IfcDoor"))}
assert sorted(doors.values()) == ["NOTDEFINED", "NOTDEFINED", "SINGLE_SWING_LEFT"], doors

for i, floor in enumerate(["Térreo", "Superior"]):
    drawing = ezdxf.readfile(folder / f"dxf{i}.dxf")
    errors = drawing.audit().errors
    assert not errors, [e.message for e in errors]
    space = drawing.modelspace()
    assert any(floor in t.dxf.text for t in space.query("TEXT"))
    # Todo texto deduzido sai em laranja, pela cor própria ou pela da camada. A nota de rodapé explica o asterisco.
    for t in space.query("TEXT"):
        if "*" in t.dxf.text and "Cotas da face" not in t.dxf.text:
            colour = t.dxf.color if t.dxf.color != 256 else drawing.layers.get(t.dxf.layer).dxf.color
            assert colour == 30, t.dxf.text
    assert len(space.query('LINE[layer=="VIGAS"]')) == (2 if i == 0 else 0)
    assert space.query('LINE[layer=="PAREDES-EXTERNA"]')
    assert len(space.query("ARC")) == (1 if i == 0 else 0)
    for name in ("svg", "svg-eletrica"):
        root = ET.parse(folder / f"{name}{i}.svg").getroot()
        assert root.get("width").endswith("mm") and "NaN" not in ET.tostring(root, "unicode")
print("IFC, DXF e SVG do servidor conferidos")
