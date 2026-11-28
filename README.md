# factorio-design-ai: Phase 1 블루프린트 라이브러리 (+ Phase 2 첫 단계)

팩토리오 블루프린트를 **수집 → 분석 → 검증 → 5단계 중복 제거 → 분류 → 게임용 블루프린트 북 생성**까지 자동으로 처리하는 Python 도구와 그 결과물입니다. 검증은 정적 검사에서 그치지 않고 **실제 Factorio 2.1.25(기본 게임)**에서 불러오기 검증과 생산 시뮬레이션까지 했습니다. 의존성은 Python 3.11+ 표준 라이브러리뿐입니다. 배치도 그림을 그릴 때만 Pillow를 씁니다.

> **바로 쓰려면:** `exports/books/`의 `.txt` 파일을 열어 내용 전체를 복사한 뒤, 게임에서 블루프린트 라이브러리 → **Import string**(문자열 가져오기)에 붙여넣으세요.

## 블루프린트 북 (`exports/books/`)

저장소에는 **재배포가 허용된 데이터만** 들어 있습니다. 그 데이터가 거의 모두 Factorio 1.1 형식이라, 북도 1.1 형식으로 만들었습니다. Factorio 2.x가 불러올 때 직접 변환합니다. 아래 **모든 카테고리·마스터 북 16개는 Factorio 2.1.25에서 실제로 불러와지는 것을 확인했고**, 들어 있는 블루프린트 수도 일치했습니다.

| 파일 | 블루프린트 수 | 크기 |
|---|---:|---:|
| `starter-base.txt` | 24 | 0.2 MB |
| `smelting.txt` | 82 | 3.4 MB |
| `circuits.txt` | 98 | 2.5 MB |
| `oil-processing.txt` | 83 | 2.4 MB |
| `science-packs.txt` | 46 | 0.4 MB |
| `belt-balancers.txt` | 96 | 0.1 MB |
| `railway.txt` (기차역·교차로·적재/하역 포함) | 369 | 6.7 MB |
| `power.txt` (태양광·증기·원자력) | 84 | 4.0 MB |
| `defense.txt` | 24 | 0.6 MB |
| `city-blocks.txt` | 7 | 0.5 MB |
| `megabase.txt` | 8 | 3.2 MB |
| `intermediates.txt` (엔진·배터리·플라스틱·모듈·로켓 부품) | 113 | 2.9 MB |
| `mining.txt` | 36 | 0.1 MB |
| `logistics-and-malls.txt` (로봇 물류·몰·메인 버스) | 195 | 6.2 MB |
| `vanilla-master-book.txt` + `-2` (기본 게임 전체) | 913 | 10.7 MB |
| `generated/generated-designs.txt` | 1 | 본 프로젝트가 생성한 회로 블록 v0.2. 무작위 맵 5개에서 실측 180/분. 이 북 문자열 자체의 불러오기 테스트는 하지 않음 |

- **상위 폴더에는 게임 검증을 통과한 설계만** 들어 있습니다(GAME_IMPORT_VERIFIED 이상). 정적 검증만 통과한 설계는 `unverified/`에 분리됩니다. 현재는 생성 설계 1개뿐입니다.
- 1.1/2.x 형식, 기본 게임/Space Age, 모드 필요 설계, 생성 설계는 한 북에 섞지 않습니다.
- `space-age-master-book.txt`는 공개분으로 만들 수 없습니다. 재배포 가능한 Space Age 설계가 0개이기 때문입니다.
- 개별 문자열은 `exports/individual/<에디션>/<카테고리>/<이름>__<id>.txt`에 있습니다(915개).
- 8 MB를 넘는 북은 `이름-2.txt`처럼 나눕니다. 생성한 모든 파일은 다시 디코딩해서 확인합니다(`reports/export_manifest.json`).

### 2.0 네이티브 북 (개인용, 로컬 생성)

라이선스가 없는 출처(재배포 금지)에는 2.0/Space Age 설계가 많습니다. 저장소에는 넣지 않았지만, 다음 한 줄로 직접 받아서 북을 만들 수 있습니다.

```bash
./factorio-design pipeline --include-local --no-game   # 약 20분, 결과: .local/exports/books/ (git 무시)
```

## 검증 단계와 결과

| 단계 | 의미 | 공개 | 전체 |
|---|---|---:|---:|
| DECODED | 문자열 디코딩 | 100 % | 100 % |
| STATIC_VALID | 2.0.77 기준 데이터로 이름·레시피·좌표·방향·충돌·버전·DLC·모드 검사 | 915 | 4,392 |
| GAME_IMPORT_VERIFIED | **Factorio 2.1.25 실제 엔진**에서 `import_stack` 성공 + 랩 서피스에 배치 | 914 | 948 |
| SIMULATION_VERIFIED | **실제 생산 확인**: 맵 시뮬레이션 또는 벤치에서 이론값의 80% 이상 | 19 | 53 |

- 게임에서 직접 확인한 결과로 정적 검증기를 보정했습니다. 그 결과 게임에서 시험한 941개 중 940개에서 정적 검증과 실제 게임 판정이 일치합니다. 나머지 1개는 이 PC에 없는 Quality DLC가 필요한 설계입니다.
- 이론 생산량(`theoretical_output`)은 계산상의 상한이고, 실측값(`measured_output`)은 시뮬레이션으로 잰 값입니다. 둘은 구분해서 저장합니다.

## Phase 2 첫 단계 (실험)

**① 무작위 맵 자동 배치 (`src/factorio_design/sim/`)**
맵을 스캔해 광맥, 물, 절벽 정보를 얻습니다. 그다음 채굴 열, 제련 열, A* 벨트 경로, 회로 블록, 태양광·축전지 전력을 자동으로 배치하고 게임에서 건설해 10분간 돌립니다. 무작위 시드 5개에서 모두 오류 없이 건설됐고 **분당 180개(이론값의 100%)**가 나왔습니다(`reports/sim/MULTI_SEED_RESULT.md`).

**② 블루프린트 입출력 자동 추출 (`analyzers/interfaces.py`)**
벨트 그래프로 입력·출력 포트, 품목, 레인을 추출하고, 상자와 파이프 포트도 찾습니다. 생산 설계 699개 중 95%에서 입출력이 모두 잡혔습니다. 실측 벤치에서는 수집 설계 107개 중 **53개가 이론값의 80% 이상**으로 돌았습니다(`reports/bench/BENCH_RESULT.md`).

두 실험 모두 다음 조건을 단순화했습니다. 건설은 스크립트로 즉시 하고(연구, 제작, 자원 비용 무시), 맵은 평화 모드이며, 벤치는 무한 전원을 씁니다.

## Factorio 모드 (`mod/factorio-design-ai`)

계획기를 Lua로 옮긴 모드입니다. 게임 안에서 철·구리·석탄 근처에 서서 단축 버튼(또는 **Ctrl+Shift+F**)으로 창을 열고, 품목을 고른 뒤 **계획**을 누르면 주변 맵을 스캔해 공장 전체(채굴·제련·조립 블록·벨트·전력)를 계획하고 미리보기를 보여 줍니다. **배치**를 누르면 고스트로 깔립니다(치트·에디터에서는 즉시 건설 가능).

군사 과학팩은 탄창·관통탄·수류탄·벽·강철 블록을 벨트로 이어 만드는 첫 "여러 블록" 공장입니다. 건물은 **연구 상태에 맞춰** 고릅니다. 초반에는 조립기 1·일반 투입기·소형 전신주·돌 용광로(석탄)·증기 발전을 쓰고, 연구가 진행되면 조립기 2·강철/전기 용광로·태양광으로 바뀝니다.

| 품목 | 초반 | 중반 | 후반 | Factorio 2.1.25 실측 |
|---|---:|---:|---:|---|
| 전자 회로 | 분당 90 | 180 | 180 | 102.8~103.2 / 180 / 180 |
| 빨강 과학팩 | 60 | 90 | 90 | 60.0 / 90.0 / 90.0 |
| 초록 과학팩 | 30 | 45 | 45 | 30.0 / 45.2 / 45.0~45.4 |
| 군사 과학팩 | - | 18 | 18 | - / 17.6~18.4 / 17.6 |

설치: [Releases](https://github.com/hypocriticism1/factorio-design-ai/releases)의 zip을 `%APPDATA%\Factorio\mods`에 넣으세요. 자세한 내용은 [`mod/factorio-design-ai/README.md`](mod/factorio-design-ai/README.md), 시험 결과는 [`reports/mod/`](reports/mod/)에 있습니다.

## 설치와 실행

```bash
./factorio-design stats                 # 설치 없이 실행 (PYTHONPATH 래퍼)
pip install -e .  &&  factorio-design stats
```

| 명령 | 설명 |
|---|---|
| `collect --all` / `collect --source github` | `sources.toml`의 출처 수집. 재실행 시 변경 없는 파일은 건너뜀. `--refresh`로 upstream 갱신 |
| `collect --source factorio-prints` | robots.txt와 Content-Signal을 확인합니다. 사이트가 `ai-train=no`라 **거부하고 사유를 기록**합니다 |
| `add "<문자열>"`, `inbox/*.txt|*.json` + `collect --source local` | 직접 입력과 로컬 파일 |
| `analyze --all` | 디코딩, 북 재귀 해석(구조 보존), 메트릭, 분류 |
| `validate --all [--no-game]` | SCHEMA / STATIC / GAME 단계 (기존 실제 게임 결과는 보존) |
| `deduplicate` | 5단계 중복 탐지 |
| `search --item electronic-circuit`, `search --category belt-balancer` | 검색 (`--text`, `--edition`, `--public`, `--strings`) |
| `export --category circuits`, `export --master-book`, `export --include-local` | 북 생성 |
| `purge --source <id>` | 한 출처의 수집 데이터를 지우고 다시 수집 |
| `stats`, `pipeline` | 통계, 전체 일괄 실행 |

실제 게임 검증과 시뮬레이션은 Windows용 패키지를 만들어 Factorio가 설치된 PC에서 돌립니다.

```bash
python3 scripts/make_game_verify_package.py [--untested-only]   # -> run_verify.bat, 결과는 scripts/ingest_game_results.py로 반영
python3 scripts/make_sim_package.py package --random 4           # -> run_scan_all.bat / plan / run_build_all.bat
python3 scripts/make_bench_package.py package                    # -> run_bench.bat, 결과는 scripts/analyze_bench.py로 분석
```

## 저장소 구조

```text
sources.toml                출처 목록 + 라이선스/재배포 여부
src/factorio_design/
  collectors/ parsers/      수집(캐시·재시도·속도 제한·정책), codec·북·버전·정규화·fatul 변환
  analyzers/                메트릭·이론 생산량·DLC/모드, interfaces.py(입출력 추출)
  validators/               schema·static, lua_harness(실제 게임 불러오기)
  classifiers/ exporters/ storage/
  adapters/                 Phase 2 인터페이스, Spaghettio 어댑터, 내장 회로 생성기 v0.2
  sim/                      planner.py(무작위 맵 배치), fda-sim·fda-bench Lua 모드, render.py
data/catalog/catalog.json    공개 카탈로그 (raw·normalized·catalog.sqlite는 `factorio-design pipeline`으로 재생성, 저장소 미포함)
blueprints/<edition>/index.jsonl, exports/books, exports/individual
reports/                    phase1_report.md, game_verify/, sim/, bench/
mod/factorio-design-ai/      게임 안에서 맵을 스캔·계획·배치하는 Factorio 모드
mod/fda-modtest/             모드 자동 시험용 하네스 (scripts/make_modtest_package.py)
```

## 라이선스

- 코드: MIT
- 북과 데이터: 출처별 라이선스를 따릅니다. 공개 북에는 **CC BY-NC-SA 4.0** 데이터(FactorioBlueprintsWarehouse)가 들어 있으므로 **비상업, 저작자 표시, 동일조건**으로만 재배포할 수 있습니다. 블루프린트마다 출처와 작성자는 `data/catalog/catalog.json`에 있습니다. 자세한 내용은 [`docs/licensing.md`](docs/licensing.md)에 있습니다.
- 게임 데이터 수치는 © Wube Software입니다.

전체 결과, 한계, 다음 단계는 [`reports/phase1_report.md`](reports/phase1_report.md)에 있습니다.
