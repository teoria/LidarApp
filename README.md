# LidarApp

Levantamento de interiores com LiDAR. Do scan à planta cotada: cômodos, andares, elétrica, forro, corte, elevações, relatório, DXF, planilha e IFC. O escopo está em [docs/spec-fase-1.md](docs/spec-fase-1.md), e o das fases seguintes em [docs/spec-fases-2-a-4.md](docs/spec-fases-2-a-4.md), [docs/spec-fase-5.md](docs/spec-fase-5.md) e [docs/spec-fases-6-e-7.md](docs/spec-fases-6-e-7.md).

- `App/`: telas e captura (RoomPlan e ARKit).
- `LidarKit/`: modelo, gravação, geometria e PDF. Não depende do ARKit e roda no Mac.
- `servidor/`: site em Node.js com contas, exportação e link para o cliente. Veja [servidor/README.md](servidor/README.md).

Como usar o app, boas práticas e como refazer uma parte: [docs/guia-de-uso.md](docs/guia-de-uso.md). O porquê de cada escolha: [docs/decisoes.md](docs/decisoes.md).

## No Mac, sem aparelho

```sh
scripts/test.sh        # testes do pacote
scripts/typecheck.sh   # confere os tipos do app sem Xcode
scripts/testar_envio.sh  # envia um projeto do app para o servidor, os dois no Mac
scripts/simulador.sh   # compila, instala e abre no Simulador
TIME=<time Apple> scripts/iphone.sh <UDID>   # compila, assina e instala no iPhone ligado ao Mac
```

Replay de uma sessão gravada, com métricas em JSON:

```sh
cd LidarKit && swift run -c release lidar-replay <pasta.lidarsession> --pdf planta.pdf
```

Comparação com a versão anterior, sobre uma pasta de sessões:

```sh
swift run -c release lidar-replay --suite <pasta> --saida atual.json --base base.json
```

As sessões ficam em `Projetos/<id>.lidarproj/sessions`, visíveis no Finder com o aparelho ligado ao Mac. Elas mostram o interior de imóveis reais, então não entram no git.

Para juntar uma continuação: `lidar-replay <primeira.lidarsession> --continuar <segunda.lidarsession> --pdf planta.pdf`.

A cada envio, o GitHub roda os testes, compila o app e abre o IFC e o DXF de uma casa de exemplo com `ifcopenshell` e `ezdxf`.

## No aparelho

1. Abra `LidarApp.xcodeproj` e escolha seu time em Signing & Capabilities.
2. Rode num iPhone Pro (12 Pro ou mais novo) ou iPad Pro (2020 ou mais novo).
3. Escaneie um cômodo e, na revisão, digite a medida de trena de cada parede. O critério da fase é erro médio de até 2 cm.
4. Confira em `events.jsonl` se profundidade e malha chegaram (`configuracao`, `quadros`, `malha`).
