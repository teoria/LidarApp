"""Abre o IFC e o DXF de exemplo com bibliotecas de fora e confere as medidas da casa de teste."""
import sys
from pathlib import Path

import ezdxf
import ifcopenshell
import ifcopenshell.geom
import ifcopenshell.util.shape
import ifcopenshell.validate

folder = Path(sys.argv[1])

logger = ifcopenshell.validate.json_logger()
model = ifcopenshell.open(folder / "casa.ifc")
ifcopenshell.validate.validate(model, logger, express_rules=True)
for s in logger.statements:
    print(s)
assert not logger.statements, "o IFC não segue o esquema"
assert model.schema == "IFC4"
assert {s.Name for s in model.by_type("IfcSpace")} == {"Sala", "Quarto", "Suíte"}
assert [round(s.Elevation, 2) for s in model.by_type("IfcBuildingStorey")] == [0, 2.9]

settings = ifcopenshell.geom.settings()
volume = {s.Name: ifcopenshell.util.shape.get_volume(ifcopenshell.geom.create_shape(settings, s).geometry) for s in model.by_type("IfcSpace")}
assert abs(volume["Sala"] - 4 * 3 * 2.7) < 1e-3 and abs(volume["Quarto"] - 3 * 3 * 2.7) < 1e-3, volume
# A parede com a porta tem de sair furada: 4 x 2,7 menos 0,8 x 2,1, com 7,5 cm de espessura.
wall = next(w for w in model.by_type("IfcWall") if w.Name == "Sala A")
solid = ifcopenshell.util.shape.get_volume(ifcopenshell.geom.create_shape(settings, wall).geometry)
assert abs(solid - (4 * 2.7 - 0.8 * 2.1) * 0.075) < 1e-3, solid

drawing = ezdxf.readfile(folder / "terreo.dxf")
errors = drawing.audit().errors
assert not errors, [e.message for e in errors]
assert any("Quarto" in t.dxf.text for t in drawing.modelspace().query("TEXT"))
print("IFC e DXF conferidos")
