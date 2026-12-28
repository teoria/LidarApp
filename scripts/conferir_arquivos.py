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
# A parede com a porta tem de sair furada. O quarto fica atrás de 2,15 m dela, com 15 cm de vazio: ali a sala leva metade.
# No resto são 15 cm, e as duas pontas crescem em esquadria até a parede do lado.
wall = next(w for w in model.by_type("IfcWall") if w.Name == "Sala A")
solid = ifcopenshell.util.shape.get_volume(ifcopenshell.geom.create_shape(settings, wall).geometry)
base = 2.15 * 0.075 + 0.15 * 0.075 / 2 + 1.85 * 0.15 + 0.15 * 0.15 / 2
assert abs(solid - (base * 2.7 - 0.8 * 2.1 * 0.075)) < 1e-3, solid

beam = model.by_type("IfcBeam")
assert len(beam) == 3, beam
vertices = ifcopenshell.util.shape.get_shape_vertices(ifcopenshell.geom.create_shape(settings, beam[0]), ifcopenshell.geom.create_shape(settings, beam[0]).geometry)
assert abs(vertices[:, 2].min() - 2.4) < 1e-3 and abs(vertices[:, 2].max() - 2.7) < 1e-3, vertices

# Em U: 6 + 6 pisos de 25 x 80 cm e o patamar de 80 x 160. O último piso fica a 13 espelhos do chão, e o 14º é o andar de cima.
stair, = model.by_type("IfcStair")
vertices = ifcopenshell.util.shape.get_shape_vertices(ifcopenshell.geom.create_shape(settings, stair), ifcopenshell.geom.create_shape(settings, stair).geometry)
assert abs(vertices[:, 2].min()) < 1e-3 and abs(vertices[:, 2].max() - 13 * 0.18) < 1e-3, vertices

for name in ["terreo.dxf", "l-planta.dxf"]:
    drawing = ezdxf.readfile(folder / name)
    errors = drawing.audit().errors
    assert not errors, [e.message for e in errors]
    for layer in ["PAREDES-EXTERNA", "VIGAS"]:
        assert drawing.modelspace().query(f'LINE[layer=="{layer}"]'), f"falta a camada {layer}"
    assert len(drawing.modelspace().query('ARC[layer=="PORTAS"]')) == 1, "falta o arco da porta"
drawing = ezdxf.readfile(folder / "terreo.dxf")
assert any("Quarto" in t.dxf.text for t in drawing.modelspace().query("TEXT"))
drawing = ezdxf.readfile(folder / "l-elevacoes.dxf")
assert not drawing.audit().errors
walls = drawing.modelspace().query('LINE[layer=="PAREDES" | layer=="PAREDES-DEDUZIDAS"]')
assert len(walls) == 6 * 4, "são seis paredes, uma delas deduzida, com quatro lados cada"
assert drawing.modelspace().query('LINE[layer=="VIGAS"]') and drawing.modelspace().query('LINE[layer=="PORTAS"]')
print("IFC e DXF conferidos")
