# TokenBar

Codex, Claude Code, Antigravity (agy)가 이 Mac에서 쓴 토큰 양과 계정별 남은 한도를 보여 주는 macOS 메뉴바 앱입니다.

![TokenBar](Assets/TokenBar.png)

## 기능

- **로컬 토큰 집계**: 각 CLI가 남긴 세션 로그를 읽어 토큰 수를 합산합니다. 네트워크 요청은 하지 않습니다.
  | 도구 | 읽는 위치 |
  |---|---|
  | Codex | `~/.codex/sessions/**/*.jsonl` |
  | Claude Code | `~/.claude/projects/**/*.jsonl` |
  | Antigravity (agy) | `~/.gemini/antigravity-cli/conversations/*.db` |
- **기간 선택**: 오늘 / 최근 7일 / 최근 30일. 도구별 비율과 일별 기록 차트를 함께 보여 줍니다.
- **잔여 한도 조회**(선택): 계정별 남은 한도(5시간·주간 등)와 재설정 시각을 보여 줍니다.
  - Codex: 설치된 `codex app-server`에 로컬 JSON-RPC로 `account/rateLimits/read`를 요청합니다. 인증 파일은 직접 읽지 않습니다.
  - Antigravity는 `agy usage --json`을 우선 사용합니다. 로컬 집계는 agy 1.6의 SQLite steps.metadata에 기록된 입력·출력·캐시 쓰기·읽기 토큰을 합산합니다. 이전 Gemini CLI 기록은 제외합니다.
  - Claude 또는 Codex·Antigravity 조회 실패 시: [CodexBar](https://github.com/steipete/CodexBar) CLI(`codexbar usage`)를 사용합니다.
  - 둘 다 없으면 Codex 로그에 남은 최근 1시간 이내 한도 기록으로 대신합니다.
- 5분마다 자동 갱신하며, 메뉴바에 합계 토큰 수(또는 아이콘만)를 표시합니다. 앱은 갱신당 로컬 로그를 한 번만 집계하고, 그 결과를 먼저 표시한 뒤 계정 한도를 별도로 조회합니다.
- 설정: 로그인 시 자동 실행, 계정 한도 자동 조회 켜기/끄기, 메뉴바에 아이콘만 표시.

## 요구 사항

- macOS 13 이상 (`SMAppService` 사용)
- Xcode Command Line Tools (`swiftc`, `/usr/bin/python3`)
- 선택: `codex` CLI, `agy` CLI, CodexBar

## 빌드와 실행

```sh
./script/build_and_run.sh          # TokenBar.app 빌드 후 실행
./script/build_and_run.sh --build  # 빌드만
```

스크립트가 하는 일:
1. `Assets/TokenBar.png`가 더 새로우면 `script/make_icon.sh`로 `.icns`를 다시 만듭니다.
2. `Info.plist`, 아이콘, `meter.py`를 `TokenBar.app`에 복사하고 `meter.py`를 한 번 실행해 동작을 확인합니다.
3. `main.swift`를 컴파일하고 ad-hoc 서명합니다.

## 집계 스크립트 단독 사용

`meter.py`는 앱 없이도 실행할 수 있으며 결과를 JSON으로 출력합니다.

```sh
python3 meter.py                  # 오늘, 로컬 집계만
python3 meter.py --7 --online     # 최근 7일 + 잔여 한도 조회
python3 meter.py --30 --charts    # 최근 30일, 일별 데이터 포함
```

출력 순서는 `[codex, claude, antigravity]`입니다. 기존 명령과 JSON 형식은 유지됩니다.

앱이 사용하는 분리 조회 모드도 단독으로 실행할 수 있습니다.

```sh
python3 meter.py --7 --local-snapshot  # 로컬 스냅샷만 출력
python3 meter.py --7 --local-snapshot | python3 meter.py --quota-only --snapshot-stdin
python3 meter.py --quota-only  # 로컬 로그를 읽지 않고 계정 한도만 조회
```

- `--local-snapshot`: 네트워크 호출 없이 로컬 집계 결과(`samples`)와 Codex의 최근 한도 기록(`codex_snapshot`, 없으면 `null`)을 객체로 출력합니다.
- `--quota-only`: 로컬 로그를 순회하지 않고 공급자별 한도 문자열 배열만 출력합니다. `--snapshot-stdin`을 함께 지정하면 앞 단계의 JSON을 stdin으로 받아 온라인 조회 실패 시 유효한 Codex 한도 기록을 사용합니다. 온라인 결과는 로컬 토큰 합계나 일별 차트를 변경하지 않습니다.

## 테스트

```sh
python3 -m unittest test_meter.py
TokenBar.app/Contents/MacOS/TokenBar --test-panel    # 패널 위치 계산 검사
python3 meter.py --7 --charts | TokenBar.app/Contents/MacOS/TokenBar --test-charts  # 한도 문자열 파싱 검사
TokenBar.app/Contents/MacOS/TokenBar --test-refresh  # 분리된 갱신 흐름과 실패 처리 검사
```

## 파일 구성

| 파일 | 설명 |
|---|---|
| `main.swift` | 메뉴바 아이템, 패널, SwiftUI 대시보드 |
| `meter.py` | 로그 집계와 한도 조회 |
| `test_meter.py` | `meter.py` 단위 테스트 |
| `Info.plist` | 번들 설정 (`LSUIElement`: Dock 아이콘 없음) |
| `script/` | 빌드·아이콘 생성 스크립트 |
| `Assets/` | 앱 아이콘 |
