# Phase 1 최종 보고서: 블루프린트 라이브러리 구축 (+ Phase 2 첫 단계)

작성일 2026-11-27 · 기준 데이터 Factorio **2.0.77** (base + Space Age 덤프) · 실제 검증 환경 **Factorio 2.1.25 (Steam, 기본 게임만 설치)**

## 요약

| 지표 | 공개(재배포 가능) | 전체(로컬 전용 포함) |
|---|---:|---:|
| 수집한 원본 문자열 | 1,227 | 5,287 |
| 문자열 안의 블루프린트 (중복 제거 전) | 1,189 | 8,316 |
| 정규화 기준 고유 블루프린트 | 1,168 | 5,476 |
| 정적 검증 통과 (STATIC_VALID 이상) | 915 | 4,392 |
| **실제 게임 불러오기 통과 (GAME_IMPORT_VERIFIED 이상)** | **914** | 948 |
| **실제 생산 확인 (SIMULATION_VERIFIED)** | 19 | 53 |

* 최소 목표(100개)는 달성했습니다. 기본 목표(1,000개)는 전체 기준으로 달성했지만(4,392개), **공개분만 보면 915개로 85개 모자랍니다.**
* **성공 조건 달성:** `exports/books`의 카테고리·마스터 북 16개를 Factorio 2.1.25에서 실제로 불러왔고, 들어 있는 블루프린트 수도 맞았습니다(마스터 북 699 + 214 = 913).
* 공개 데이터는 사실상 전부 Factorio 1.1 형식입니다. 재배포가 허용된 2.0/Space Age 설계는 찾지 못했습니다. 2.0 네이티브 북은 로컬 전용 데이터로 사용자가 직접 만듭니다(기본 1,856개, Space Age 986개).

## 1. 조사한 오픈소스 프로젝트

| 프로젝트 | 내용 | 라이선스 (코드 / 데이터) | 유지보수 (최종 커밋) | 게임 버전 | 활용 |
|---|---|---|---|---|---|
| redruin1/factorio-draftsman | Python 블루프린트 라이브러리 v4.0.1, 2.0 데이터 내장 | MIT / 예제 출력 MIT | 활발 (2026-10) | 1.x–2.x | **조사만.** 의존성(cattrs, lupa, thefuzz)을 설치할 수 없었습니다(PyPI 차단). 내장 데이터는 pickle이라 신뢰할 수 없는 코드를 실행하게 되므로 로드하지 않았습니다. 예제 출력 2건만 수집 |
| storkme/spaghettio | Rust 자동 설계기 (솔버→버스 배치→블루프린트→23종 검증) | **라이선스 파일 없음** | 활발 (2026-08) | 2.0 | 어댑터 인터페이스만 작성. crates.io 차단으로 빌드 불가 |
| Factorio-Resources/FactorioBlueprintsWarehouse | 중국 커뮤니티 블루프린트 창고 (폴더=북) | CC BY-NC-SA 4.0 / 동일(작성자 별도 지정 시 예외) | 원 관리자 이탈, PR 수용 (2026-08) | 1.1 | **주요 공개 출처** (734개) |
| DerEnderKeks/factorio-blueprints | 개인 북 11개 | 없음 | 2017 | 0.15 | 로컬 전용 |
| nagkumar91/factorio-command-center | 2.0/SA 설계·몰 생성 스크립트·큐레이션 | 없음 (Nilaus 등 제3자 크레딧) | 활발 (2026-11) | 2.0–2.1 | 로컬 전용 (2,515개 유효) |
| pierre-dejoue/factorio-blueprints | 문자열 파서 CLI | MIT / 픽스처 일부 제3자 | 활발 (2026-11) | 1.x–2.0 | 로컬 전용 픽스처 |
| Buildasaurus/Factorio-Blueprint-Generator | 웹 생성기 (서버+UI) | MIT | 2025-01 | — | 블루프린트 코퍼스 없음 |
| adelaett/automated-factorio | ILP 기반 설계 실험 | 없음 | 2025-12 | 2.0 | 로컬 전용. `data.raw` 덤프에서 기술 트리와 정확한 제작 카테고리만 추출 |
| JackHopkins/factorio-learning-environment | LLM 에이전트용 Factorio 환경 | MIT | 2026-09 | 1.1/2.0 | 블루프린트 코퍼스 없음. 헤드리스 서버 활용 방식만 참고 |
| FactoryGameFan/factorio-blueprint-editor | 웹 에디터 + 프로토타입 익스포터 | MIT / test-blueprints는 제3자 | 활발 (2026-11) | 2.0.77 | **프로토타입 덤프 재사용** (`gamedata-2.0.json`의 기반). 테스트 북은 로컬 전용 |
| factorio.school / factorioprints.com | 최대 공유 사이트 (Factorio Prints) | 사이트 코드 Apache-2.0 / 업로드물 무라이선스 | 운영 중 | 전체 | **수집하지 않음.** robots.txt가 ClaudeBot을 차단하고 `Content-Signal: ai-train=no, use=reference`를 선언함. 셸에서 접속도 불가 |
| *추가* Preladon/brians-blueprints | Brian's 북 (부트스트랩·기차·셀프빌딩) | **CC0 1.0** | 2023 | 1.1 | 공개 출처. 저장소의 JSON은 편집용 형식(fatul)이라 게임이 그대로는 거부합니다. 형식을 직접 구현해 게임 문자열로 복원했고, 그 결과 187개가 게임 검증을 통과했습니다. 나머지는 LTN/SE/Angel·Bob 모드가 필요합니다 |
| *추가* nil/factorio-blueprints, christopher-besch/factorio_blueprints | 개인 모음 | MIT | 2021 | 1.1 / 0.17 | 공개 출처 (nil 6개, christopher-besch 8개는 0.17이라 전부 FAILED) |
| *추가* raynquist/balancer | 유명 밸런서 북 | 없음 | 2025-11 | 2.0 | 로컬 전용 (174개) |
| *추가* tactictalisman/…, RobinLinde/… | 개인 모음 | 없음 | 2018–2021 | 0.16–1.1 | 로컬 전용 |
| *추가* R-O-C-K-E-T/Factorio-SAT | SAT 기반 밸런서 생성기 | GPL-3.0 | 2026-08 | — | 미사용 (pysat 설치 불가). Phase 2 후보 |

## 2. 실제 재사용한 코드와 데이터

* **FBE 익스포터의 2.0.77 프로토타입 덤프**(MIT 저장소): 엔티티 크기·충돌 박스·제작 속도·모듈·비콘 프로파일·아이템·레시피를 `scripts/build_gamedata.py`로 0.36 MB로 축약했습니다.
* **adelaett `data.raw` 덤프**: 기술 275개, FBE 덤프에 빠진 레시피 9개(molten-iron 등), 그리고 **정확한 crafting_categories**를 가져왔습니다. FBE 덤프는 AM2 카테고리를 13개 중 3개만 담고 있었습니다.
* **Draftsman 소스 확인**: 투입기 방향 규칙(방향 = 집어오는 쪽)을 코드에서 확인해 생성기에 적용했습니다.
* **블루프린트 형식**: 표준 형식(버전 바이트 + base64 + zlib + JSON)입니다. 외부 패키지를 쓸 수 없어 codec, 북 파서, 버전 처리는 표준 라이브러리로 직접 구현했습니다(약 150줄).
* **fatul 형식**(Brian's의 편집용 JSON): 서드파티 코드를 프로젝트에서 실행하는 대신, 형식을 읽고 `parsers/fatul_format.py`로 직접 다시 구현했습니다.
* 결과적으로 런타임 의존성은 0개입니다(Python 3.11+ 표준 라이브러리만 사용).

## 3. 출처별 수집량 (전체 DB 기준)

| 출처 | 재배포 | 원본 문자열 | 블루프린트(북 내부 포함) | 정규화 고유 | 정적 통과 | 게임 통과 |
|---|---|---:|---:|---:|---:|---:|
| fbw (Warehouse) | ✅ CC BY-NC-SA | 784 | 753 | 737 | 719 | 719 |
| brians-blueprints | ✅ CC0 | 429 | 417 | 412 | 187 | 187 |
| nil-blueprints | ✅ MIT | 1 | 6 | 6 | 6 | 6 |
| christopher-besch | ✅ MIT | 8 | 8 | 8 | 0 (0.17) | 0 |
| draftsman-examples | 일부 (예제 3개 문자열만 MIT) | 4 | 571 | 521 | 447 | 1 |
| generated-poc | ✅ 자체 생성 | 2 | 2 | 2 | 2 | 1 (맵 시뮬레이션) |
| nagkumar-command-center | ❌ | 4,004 | 5,804 | 3,080 | 2,495 | 32 (벤치) |
| fbe-test-blueprints | ❌ | 16 | 372 | 368 | 337 | 0 |
| raynquist-balancer | ❌ | 1 | 184 | 174 | 174 | 0 |
| derenderkeks | ❌ | 11 | 154 | 123 | 0 (0.15) | 0 |
| adelaett / pierre-dejoue / robinlinde / tactic | ❌ | 27 | 45 | 45 | 25 | 2 |
| factorio-prints (2개 도메인) | ❌ 정책상 거부 | 0 | 0 | 0 | 0 | 0 |

"게임 통과"는 그 출처의 설계를 실제 게임에 넣어 본 경우만 셉니다. 로컬 전용 출처는 벤치 후보로 일부만 넣어 봤습니다. 업그레이드/해체 플래너는 카탈로그에서 제외했습니다.

## 4. 중복 제거 (전체)

| 단계 | 방법 | 결과 |
|---|---|---|
| 중복 제거 전 | 문자열 안의 블루프린트 출현 | 8,316 |
| L1 | 원본 문자열 해시 | 출처 안의 같은 문자열은 수집 단계에서 건너뜀 |
| L2 | 정규화 JSON 해시 (entity_number 재매핑, 정렬, 메타데이터 제외, **기능 필드 전부 포함**) | 반복 출현 병합 → **5,476** |
| L3 | 평행이동 불변 해시 | 실데이터에서 병합 0건 (병합 동작은 테스트로 확인) |
| L4 | 회전·반사 8가지 변환 | 후보로만 표시 514개. 병합하지 않음 |
| L5 | 엔티티·레시피·전선 히스토그램 코사인 유사도 | 후보 쌍 105,435개. 병합하지 않음 |

기능이 다른 설계(회로 연결, 레시피, 벨트 방향, 필터, 열차 일정)는 병합되지 않습니다. 1.x와 2.x도 서로 병합되지 않습니다. 각 출현의 출처는 `occurrences`에 그대로 남아 있습니다.

## 5. 유효 블루프린트: 게임 버전·에디션별 (정적 통과, 전체)

1.1: 1,377 · 2.0: 2,788 · 2.1: 227 (기준 데이터보다 새 버전이라 경고만 표시) · 0.15~0.17: 0 (형식 미지원).
에디션별로는 기본 게임 2.x 2,013 · Space Age 2.x 1,002 · 1.1 1,377입니다. 공개분은 1.1이 913개, 2.0이 2개(생성 설계)입니다.

## 6. 카테고리별 수량 (공개 유효 915개, 다중 라벨)

railway 366 · rail-junction 186 · robot-logistics 142 · modular 139 · train-station 134 · intermediates 108 · loading-station 108 · circuits 100 · belt-balancer 96 · power 84 (증기 55, 태양광 44, 원자력 19) · oil-processing 83 · smelting 82 · misc 65 · science-packs 46 · main-bus 43 · mall 39 · mining 36 · modules 31 · circuit-network-art 28 · defense 24 · starter-base 24 · rocket 19 · staged-build 10 · megabase 8 · city-block 7.

품목별 커버리지는 `reports/coverage.json`에 있습니다. 철판·구리판처럼 용광로가 만드는 품목은 "생산 품목" 기준으로 0개로 나옵니다. 블루프린트에는 **용광로 레시피가 저장되지 않기** 때문입니다. 그래서 제련 설계는 용광로 비중과 라벨로 분류했습니다.

## 7. 라이선스 확인 결과

코드 라이선스와 데이터 라이선스를 따로 확인했습니다(`docs/licensing.md`).
* 재배포: Warehouse(CC BY-NC-SA 4.0), Brian's(CC0), nil·christopher-besch(MIT), Draftsman 예제 출력(MIT), 자체 생성 설계(MIT).
* 로컬 전용: 라이선스 파일이 없는 저장소 전부, 그리고 MIT 저장소 안에 든 제3자 픽스처.
* **공개 북에는 CC BY-NC-SA 자료가 들어 있으므로 비상업, 저작자 표시, 동일조건으로만 재배포할 수 있습니다.**
* Factorio Prints는 AI 학습 용도를 거부한다고 명시해 두었으므로 수집하지 않았습니다. 어떤 접근 제한도 우회하지 않았습니다.

## 8. 정적 검증 결과

검사 항목은 이름(엔티티, 레시피, 아이템, 타일, **신호·필터 안의 이름**), 기계-레시피 카테고리 호환, 좌표와 그리드, 방향 범위, 충돌, 버전, DLC(space-age/quality/elevated-rails), 모드 의존성입니다.

전체 FAILED 1,042개의 원인은 다음과 같습니다. 모드 필요 834 (LTN, Space Exploration, Bob's/Angel's, AAI, Dectorio 등을 접두어로 식별), 1.0 이전 형식 164, **2.x에서 삭제된 레시피 32**, 충돌 12.

**실제 게임 결과로 보정한 규칙 (모두 게임에서 직접 확인):**
1. 1.1 설계가 2.x에서 삭제된 레시피(rocket-control-unit, filter-inserter, satellite 등)를 쓰면 **게임이 불러오기 자체를 거부**합니다. 처음에는 "게임이 레시피만 비운다"고 가정해 경고로 두었는데, 14/14건이 거부됐고 그런 레시피가 없는 728건은 모두 통과했습니다. 그래서 오류로 바꿨습니다.
2. 신호와 필터 안의 모드 아이템(LTN의 `logistic-train-stop` 등)도 거부 사유입니다. 검사 범위를 넓혔습니다.
3. `used-up-uranium-fuel-cell`은 2.0에서 이름만 바뀌었고 게임이 알아서 변환합니다. 이름 변환표에 추가했습니다.
4. 이전에 고친 오탐(1.1 이름 변경, `parameter-N` 레시피, FBE 덤프의 잘린 제작 카테고리)도 유지됩니다.

보정 후에는 게임에서 시험한 941개 중 **940개에서 정적 판정과 게임 판정이 일치**합니다. 남은 1개는 Quality DLC가 필요한 설계인데, 이 PC에는 DLC가 없어서 게임이 거부했습니다.

## 9. 실제 게임 검증 결과 (Factorio 2.1.25, 기본 게임)

하니스 구조: Lua 모드(`validators/lua_harness/fda-import-check`)가 블루프린트를 `import_stack`으로 불러오고, 랩 타일 서피스에 강제 배치해 고스트 수를 셉니다. Windows 실행 파일(`run_verify.bat`)은 별도 write-data 폴더를 쓰므로 사용자의 세이브와 모드는 건드리지 않습니다.

| 회차 | 대상 | 결과 |
|---|---|---|
| 1 | 965 | 하니스 버그: 2.1에서는 `require`를 파일 최상단에서만 쓸 수 있음 → 수정 |
| 2 | 947개 + 북 18개 | 741 통과(그중 675개는 고스트 전부 배치), 실패 206: Brian's의 fatul 형식 147, 삭제된 레시피 14, 기타 |
| 3 | Brian's 다시 수집분 182 | 174 통과, 8 실패(신호 안의 모드 아이템) |
| 4 | 최종 북 17개 | **17/17 불러오기 성공**, 블루프린트 수 일치 |

고스트가 일부만 놓인 설계(90개)는 대부분 펌프잭이나 해양 펌프처럼 자원이나 물 위에만 놓이는 엔티티를 포함합니다.

## 10. 생성된 블루프린트 북 목록

`exports/books/` (게임 검증 통과분만): starter-base 24 · smelting 82 · circuits 98 · oil-processing 83 · science-packs 46 · belt-balancers 96 · railway 369 · power 84 · defense 24 · city-blocks 7 · megabase 8 · intermediates 113 · mining 36 · logistics-and-malls 195 · vanilla-master-book(+-2) 913 · generated 1.
위 16개 파일은 게임에서 시험한 문자열과 바이트 단위로 같습니다. 정적 검증만 통과한 설계는 `unverified/`에 분리했습니다. 재배포 가능한 Space Age 설계는 0개라 `space-age-master-book.txt`는 공개분으로 만들 수 없었습니다.

## 11. Phase 2 첫 단계

**① 무작위 맵 자동 배치 (`sim/planner.py`, `sim/fda-sim`)**
과정은 맵 스캔(광맥, 물, 절벽) → 채굴 열과 제련 열 배치 → A* 벨트 경로 → 회로 블록 → 부하 기반 태양광·축전지(변전소 셀) → 전력망 연결 → 고스트 배치와 건설 → 36,000틱 시뮬레이션입니다.
* 회로 블록 v0.1은 분당 160개로 이론값의 89%였습니다. 원인은 전선 투입기 처리량이었고, 이것은 분석기가 계산하지 않는 항목입니다.
* v0.2(투입기 추가)는 **무작위 시드 5개 모두에서 분당 180개, 이론값의 100%**가 나왔습니다. 건설 실패 0, 전선 실패 0이었고, 밤에도 전력 부족은 없었습니다(`reports/sim/`).
* 실험 중 계획기 약점이 하나 드러나 고쳤습니다. 철 설비가 구리 자리를 전부 막는 경우인데, 지금은 배치 순서와 후보를 바꿔 다시 시도합니다.

**② 입출력 자동 추출 + 실측 벤치 (`analyzers/interfaces.py`, `sim/fda-bench`)**
* 벨트 그래프(지하 벨트 쌍, 분배기 포함), 투입기 집기·놓기 위치, 레인 추론(투입기는 반대편 레인에 놓음)을 씁니다. 상자 포트와 파이프 포트도 찾습니다.
* 생산 설계 699개 중 **95%에서 입출력이 모두 추출**됐습니다.
* 벤치는 설계마다 랩 서피스 하나를 쓰고, 포트에 재료를 넣고 빼면서 2분 예열 후 3분을 측정합니다. **107개 중 53개가 이론값의 80% 이상**(그중 41개는 95% 이상)이었습니다(`reports/bench/BENCH_RESULT.md`).
* 회차별로 고친 점: 1차는 연구가 안 된 상태(버그), 2차는 레인 처리가 없었고, 3차에서 생산 레인 비우기와 배수구를 넣었습니다. 우리 회로 블록은 2차 0% → 3차 100%가 됐습니다.

두 실험 모두 다음을 단순화했습니다. 스크립트로 즉시 건설(연구, 제작, 자원 비용 무시), 평화 모드, 배치 자리의 나무·바위 제거, 벤치에서는 무한 전원과 연료 자동 보충입니다.

## 12. 실행 명령어

```bash
./factorio-design collect --all && ./factorio-design analyze --all && ./factorio-design validate --all
./factorio-design deduplicate && ./factorio-design export --master-book
./factorio-design search --item electronic-circuit ; ./factorio-design stats ; ./factorio-design pipeline
python3 scripts/make_game_verify_package.py && python3 scripts/ingest_game_results.py <결과 폴더> --game-version 2.1.25
python3 scripts/make_sim_package.py package --random 4 ; python3 scripts/make_sim_package.py plan --results <폴더> --out <폴더>/plans
python3 scripts/make_bench_package.py package ; python3 scripts/analyze_bench.py <결과 폴더> <manifest> --write-db
python3 -m pytest
```

## 13. 테스트 결과

`python3 -m pytest` → **41 passed** (`reports/test_results.txt`). 다룬 항목은 다음과 같습니다.
* 인코딩과 디코딩, 중첩 북과 깊이 제한, 잘못된 데이터 7종, 압축 폭탄과 크기 제한
* 버전 처리, 중복 탐지 5단계(기능이 다르면 병합하지 않음), 좌표 정규화, 분류
* SQLite 저장과 FTS 검색, 북 생성과 다시 디코딩, 수집 재실행, 네트워크 재시도·캐시·정책 거부
* fatul 변환, 삭제된 레시피 거부 규칙, 신호 안의 품질 감지
* 실데이터 통합 테스트: 공개 카탈로그 ≥100개, 비재배포 데이터 누출 없음, 모든 북의 재디코딩과 수량 일치, 형식 혼합 없음, **상위 북에는 게임 검증 설계만**

## 14. 발견한 한계와 실패 사례

1. **재배포 가능한 2.0 데이터 부족.** 공개 북이 1.1 위주인 근본 원인입니다.
2. **기준 데이터.** Space Age가 켜진 상태의 덤프라, 바닐라 레시피와 다른 것이 있습니다. 예를 들어 모듈 재료에 텅스텐이 나옵니다. 2.1 설계는 2.0.77 기준으로 검사합니다.
3. **이론값 vs 실측.** 투입기와 벨트 처리량은 분석기에 들어 있지 않습니다. v0.1 회로 블록(89%)이 그 예입니다. 용광로 레시피, 채굴 자원, 유체 포트별 유체는 블루프린트만으로는 알 수 없습니다.
4. **벤치에서 거의 0인 27개.** 원인 후보는 벨트가 합쳐질 때 품목이 다른 포트로 배정되는 경우, 레인마다 다른 품목을 기대하는 설계, 추출기가 아직 다루지 않는 입력 구조입니다.
5. **시뮬레이션 단순화.** 즉시 건설, 평화 모드, 무한 전원(벤치)입니다. 실제 플레이에서 연구와 자원 조달까지 하는 과정은 다루지 않았습니다.
6. **Space Age 미검증.** 이 PC에는 Space Age와 Quality DLC가 없어서 해당 설계는 게임에서 시험하지 못했습니다.
7. **Spaghettio 미연결.** crates.io에 접근할 수 없어 빌드하지 못했습니다(`docs/spaghettio.md`).
8. **실패 사례와 수정.**
   * 추출 정규식이 `0eJ` 문자열 안의 `0eN`을 블루프린트로 오인했습니다.
   * FTS 갱신이 O(n²)였습니다.
   * 게임 하니스의 `require` 위치가 틀렸습니다.
   * 벤치에서 연구가 안 된 상태로 돌렸습니다.
   * 맵 실측 기록을 벤치 결과가 덮어썼습니다. 지금은 더 강한 근거의 결과를 덮어쓰지 않도록 막았습니다.
   * 서드파티 도구를 프로젝트에 넣어 실행하는 것이 차단돼서, 그 형식을 직접 구현했습니다.

## 15. 다음 방향

1. **③ 검증된 설계를 계획기에 연결.** SIMULATION_VERIFIED 53개 설계와 추출한 포트로, 회로 외 품목(과학팩 등)도 무작위 맵에 자동 배치하고 실측합니다.
2. **벤치 실패 27개 분석.** 레인 패턴과 합류 벨트를 처리해 80% 이상 비율을 높입니다.
3. **현실성 높이기.** 투입기 처리량을 분석기에 넣고, 연구·자원 비용을 반영한 건설 순서(부트스트랩)를 다룹니다.
4. **2.1 기준 데이터 추가와 Space Age 검증 환경 확보.**
5. **자연어 요청 연결.** "분당 60 과학팩, 면적 최소" 같은 요청을 계획기와 연결합니다. 프로젝트의 최종 목표입니다.
