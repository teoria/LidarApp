# LidarApp

Levantamento de interiores com LiDAR. Esta é a fase 1: um cômodo, do scan à planta cotada em PDF. O que ela faz e o que fica fora está em [docs/spec-fase-1.md](docs/spec-fase-1.md).

- `App/`: telas e captura (RoomPlan e ARKit).
- `LidarKit/`: modelo, gravação, geometria e PDF. Não depende do ARKit e roda no Mac.

## No Mac, sem aparelho

```sh
scripts/test.sh        # testes do pacote
scripts/typecheck.sh   # confere os tipos do app sem Xcode
```

Replay de uma sessão gravada, com métricas em JSON:

```sh
cd LidarKit && swift run -c release lidar-replay <pasta.lidarsession> --pdf planta.pdf
```

As sessões ficam em `Projetos/<id>.lidarproj/sessions`, visíveis no Finder com o aparelho ligado ao Mac. Elas mostram o interior de imóveis reais, então não entram no git.

## No aparelho

1. Abra `LidarApp.xcodeproj` e escolha seu time em Signing & Capabilities.
2. Rode num iPhone Pro (12 Pro ou mais novo) ou iPad Pro (2020 ou mais novo).
3. Escaneie um cômodo e, na revisão, digite a medida de trena de cada parede. O critério da fase é erro médio de até 2 cm.
4. Confira em `events.jsonl` se profundidade e malha chegaram (`configuracao`, `quadros`, `malha`).
