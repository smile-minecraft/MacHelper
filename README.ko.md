<p align="center">
  <img src="docs/images/mascot.gif" width="200" alt="숨 쉬고, 손 흔들고, 뛰고, 축하하는 움직이는 MacHelper 픽셀 슬라임 마스코트">
</p>

<h1 align="center">MacHelper</h1>

<p align="center">
  <b>macOS 14+용 네이티브 Swift 메뉴 막대 모니터, 팬 제어, 정리, 디스크 분석 및 AI 지원 CLI(Apple Silicon 주 지원, Intel은 실험적).</b>
</p>

<p align="center">
  <a href="https://github.com/smile-minecraft/MacHelper/releases/latest"><img src="https://img.shields.io/github/v/release/smile-minecraft/MacHelper?label=Release&color=5b8def" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-1f2430" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Platform-Apple%20Silicon%20%7C%20Intel%20(experimental)-1f2430" alt="Apple Silicon 주 지원, Intel은 실험적(실기기 미테스트)">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-4cc38a" alt="MIT license"></a>
  <a href="https://smile-minecraft.github.io/MacHelper/"><img src="https://img.shields.io/badge/Website-Docs-5b8def" alt="웹사이트 및 문서"></a>
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="README.zh-Hant.md">繁體中文</a> ·
  <a href="README.zh-Hans.md">简体中文</a> ·
  <a href="README.ja.md">日本語</a> ·
  <b>한국어</b> ·
  <a href="README.es.md">Español</a>
</p>

<p align="center">
  <a href="#왜-machelper인가요">왜 MacHelper인가요</a> ·
  <a href="#설치">설치</a> ·
  <a href="#제거">제거</a> ·
  <a href="#기능">기능</a> ·
  <a href="#개인정보-보호">개인정보</a> ·
  <a href="#처음-실행">처음 실행</a> ·
  <a href="#명령줄">CLI</a> ·
  <a href="#ai-에이전트와-함께-쓰기">AI 에이전트</a> ·
  <a href="#호환성">호환성</a> ·
  <a href="#자주-묻는-질문">FAQ</a> ·
  <a href="#소스에서-빌드">빌드</a>
</p>

---

MacHelper는 macOS 14 이상 Mac용 네이티브 Swift로 작성된 무료·MIT 라이선스 메뉴 막대 앱이자 CLI입니다. 주요 지원 및 테스트 대상은 Apple Silicon이며, 릴리스는 유니버설 바이너리로 배포되어 Intel Mac에도 설치할 수 있지만 개발자에게 Intel Mac이 없어 실기기 테스트를 거치지 않았으므로 Intel 지원은 실험적입니다. 시스템 모니터, 팬 제어, 캐시 및 정크 정리, 디스크 공간 분석, 앱 제거, 시동 항목 관리, Homebrew 업데이트, 알림, 시스템 조정, USB-C 케이블 진단, 반응형 슬라임 마스코트를 하나로 모았습니다.

함께 제공되는 `machelper` CLI는 `--json` 출력을 지원하고, 비식별화된 단일 진단 리포트(`machelper report --json`)를 생성하며, Claude Code나 Codex 같은 AI 코딩 어시스턴트용 내장 스킬을 설치합니다. 파일을 수정하는 모든 명령은 먼저 미리 보기를 수행하며 `--yes`를 전달하기 전까지는 아무것도 바꾸지 않습니다.

## 왜 MacHelper인가요

MacHelper는 여러 개의 유료 유틸리티를 로컬 우선 앱 하나로 대체합니다:

| 핵심 기능 | 대체하는 앱 | MacHelper의 방식 |
|---|---|---|
| **시스템 및 메뉴 막대 모니터** | iStat Menus | 네이티브 SwiftUI/AppKit 센서, P/E 코어 분리, 1시간/24시간/7일 기록, 8가지 메뉴 막대 스타일 |
| **팬 속도 및 곡선 제어** | Macs Fan Control | 고정 RPM 또는 사용자 지정 온도 곡선, ‘올리기만’ 모드, 앱 및 전원 프로필 |
| **정리 및 유지 관리** | CleanMyMac | 선언적 규칙, 기본 미리 보기, 중·고위험 항목 휴지통 이동, 보호 경로 차단 |
| **디스크 공간 분석** | DaisyDisk | 초고속 `getattrlistbulk` 선버스트 및 트리맵, APFS 클론 인식 중복 탐지, 증가 추적 |
| **앱 제거** | AppCleaner | 번들 ID, 도우미, 컨테이너, `launchd`, Homebrew zap 매칭 + 고아 파일 정리 |
| **AI 에이전트 자동화** | *MacHelper 고유* | `machelper report --json` 비식별화 진단, `--yes` 안전 장치, 에이전트 스킬 |

## 설치

```sh
brew install --cask smile-minecraft/tap/machelper
```

또는 [Releases](https://github.com/smile-minecraft/MacHelper/releases/latest)에서 `MacHelper-<버전>.dmg`를 내려받아 **MacHelper**를 응용 프로그램 폴더로 드래그하세요. 모든 릴리스는 Developer ID로 서명되고 Apple 공증을 거쳤으며 체크섬이 `SHA256SUMS.txt`에 게시됩니다. [MacHelper 웹사이트](https://smile-minecraft.github.io/MacHelper/)에서도 개요와 릴리스 주요 내용을 볼 수 있습니다.

**자동 업데이트:** MacHelper는 백그라운드에서 업데이트를 확인하고 사이드바, 메뉴 막대 패널, 설정에 **x.y.z(으)로 업데이트** 버튼을 표시합니다. 클릭하기 전에는 아무것도 다운로드하거나 설치하지 않으며, 릴리스 노트는 선택한 앱 언어로 표시됩니다.

### 제거

- **Homebrew:** `brew uninstall --cask machelper`를 실행합니다. 설정, 캐시, 로그, 기록까지 함께 삭제하려면 `--zap`을 추가하세요(`brew uninstall --cask --zap machelper`).
- **수동 설치:** **MacHelper**를 휴지통으로 드래그합니다.

root Helper가 켜져 있다면 먼저 **설정 → Helper → Helper 끄기**에서 끌 수 있습니다. 앱이 제거되면 Helper는 몇 분 안에 팬을 시스템 자동 제어로 되돌리고 자체 설정을 지운 뒤 스스로 종료합니다.

## 기능

### 인터페이스 둘러보기

메뉴 막대에서는 각 지표를 텍스트, 꺾은선, 세로 막대, 막대, 링, 블록, 히트 필 또는 이중선으로 표시할 수 있습니다. 항목을 클릭하면 팝오버가 열리고, 메인 윈도우를 열면 ‘개요’에서 시작합니다.

<p align="center">
  <img src="docs/images/menubar.png" width="320" alt="꺾은선 그래프가 있는 CPU 18%, 메모리 54%, 온도 46°를 표시하는 MacHelper 메뉴 막대 항목">
</p>

<p align="center">
  <img src="docs/images/overview.png" width="860" alt="픽셀 슬라임 마스코트, 건강 점수 96, 8개의 실시간 지표 타일, 가장 바쁜 앱을 보여 주는 MacHelper 개요 윈도우">
</p>

메뉴 막대 팝오버는 측정 데이터를 CPU, GPU, 메모리, SSD, 네트워크, 전력 탭(해당 기능이 있는 Mac에서는 배터리 및 연결된 액세서리 포함)으로 나누어 보여 주며, 하단에는 팬 제어와 앱 도구 바로 가기가 배치되어 있습니다:

<table>
  <tr>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/panel-cpu.png" width="300" alt="온도·사용량·부하 링, 사용 기록 차트, 코어별 막대, 세부 정보, 상위 프로세스, 도구 바로 가기를 보여 주는 메뉴 막대 팝오버 CPU 탭">
      <br>
      <sub><b>CPU 탭:</b> 링 게이지, P/E 코어별 활동, 상위 프로세스, 빠른 도구 링크.</sub>
    </td>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/panel-power.png" width="300" alt="CPU·GPU·메모리·시스템 기타로 나뉜 11.2 W 시스템 전체 전력, 전력 추이, 팬 RPM, 부품 온도, 팬 모드 프리셋을 보여 주는 메뉴 막대 팝오버 전력 탭">
      <br>
      <sub><b>전력 탭:</b> 시스템 전력 세부 내역, 팬 RPM, 센서 온도, 팬 모드 프리셋.</sub>
    </td>
  </tr>
</table>

전체 윈도우의 **모니터**, **상태 점검**, **디스크 분석**에서는 기록 수치, 시스템 점검, 저장 공간 사용량을 더 깊이 살펴볼 수 있습니다:

<table>
  <tr>
    <td width="50%" valign="top">
      <h4>시스템 모니터</h4>
      <img src="docs/images/monitor.png" alt="CPU, GPU, 경고 임계선이 있는 메모리, 경고 임계선이 있는 온도, 팬, 전력, 네트워크, 디스크의 실시간 및 기록 차트를 보여 주는 모니터 화면">
      <p>CPU(성능 코어 및 효율 코어), GPU, 메모리 압력, 온도, 팬, 전력, 배터리, 디스크, 네트워크 처리량에 대한 실시간 차트와 분 단위 기록(1시간, 24시간 또는 7일)을 제공하며, 메모리와 온도에는 경고선이 표시됩니다.</p>
    </td>
    <td width="50%" valign="top">
      <h4>상태 점검</h4>
      <img src="docs/images/health.png" alt="점수 96, 스왑 및 가동 시간 감점 내역, 24시간 통계, 시동 디스크 사용 가능 공간 차트, 보안 설정 점검을 보여 주는 상태 점검 화면">
      <p>최근 시스템 기록, 여유 디스크 공간, 백그라운드 항목을 점수로 평가하고 각 감점 사유를 설명합니다. Gatekeeper, FileVault, 방화벽, 시스템 무결성 보호(SIP), 자동 보안 업데이트, XProtect에 대한 읽기 전용 보안 점검도 포함됩니다.</p>
    </td>
  </tr>
  <tr>
    <td colspan="2" valign="top">
      <h4>디스크 분석</h4>
      <img src="docs/images/disk.png" alt="상위 폴더 및 수집함 드롭 영역 옆에 /Users/alex의 선버스트 다이어그램을 보여 주는 디스크 분석 화면">
      <p>인터랙티브 선버스트 및 트리맵(폴더를 클릭해 상세 탐색), 종류·기간 필터를 지원하는 대용량 파일 목록, APFS 클론과 하드 링크를 고려한 중복 파일 탐지, 스캔 간 증가 추적, 오래 안 쓴 큰 파일과 비대해진 폴더 정리 제안을 제공합니다. 항목을 수집함으로 끌어다 놓으면 한꺼번에 휴지통으로 옮길 수 있습니다.</p>
    </td>
  </tr>
</table>

**케이블 진단**은 모든 USB-C 및 Thunderbolt 포트, 케이블 자체의 e-marker 사양, 각 포트에 실제로 연결된 기기를 읽습니다. 기기는 포트별로 묶여 표시되며, 한 포트의 기기가 다른 포트 아래에 나타나지 않습니다:

<p align="center">
  <img src="docs/images/cable.png" alt="케이블 화면: 포트 2에는 USB4 독과 240 W e-marker 케이블, 포트 5에는 독의 USB 2 허브와 세 가지 기기, 포트 6의 키보드는 USB 장치 트리의 다른 가지에 표시되며, 그 밖에 Thunderbolt 기기와 5K 디스플레이가 있다">
</p>

### 그 밖의 기능

| 영역 | 세부 내용 |
|---|---|
| **팬 제어** | 자동, 고정 RPM 또는 온도 곡선(조용함, 균형, 성능, 사용자 지정), ‘올리기만’ 모드, 안전 상한선, 실행 중인 앱이나 전원에 따라 전환되는 프로필. |
| **캐시 및 정크 클리너** | 필수 미리 보기가 포함된 선언적 정리 규칙: 저위험 캐시는 바로 삭제하고 중·고위험 항목은 휴지통으로 이동합니다. 보호된 경로, 제외 목록, 작업 로그, 유지 관리 작업, 프로젝트 빌드 산출물 정리, 예약 자동 정리를 지원합니다. |
| **앱 제거** | 번들 ID, 내장 도우미, 권한, 컨테이너 메타데이터, `launchd` 소유권, Homebrew zap 목록, 앱별 규칙으로 잔여 파일을 추적합니다. 이름만으로 일치한 항목은 검토 대상으로 표시하며, 이미 삭제된 앱의 잔여물도 스캔할 수 있습니다. |
| **시동 항목** | 사용자 Launch Agent를 활성화·비활성화·제거하고, 전체 사용자 Agent와 시스템 Daemon을 소유 앱 및 손상 항목 표시와 함께 살펴볼 수 있습니다. |
| **Homebrew 업데이트** | MacHelper 안에서 직접 Homebrew Cask와 앱을 검토하고 업데이트합니다. |
| **알림** | 높은 CPU 온도, 위험한 메모리 압력, 부족한 디스크 공간에 대한 사용자 지정 알림. |
| **조정** | Finder(잘라내기/붙여넣기, 새 파일, 터미널 열기), Dock 클릭 동작, 윈도우 버튼 및 스위처 메뉴, ⌘Tab 복원, 종료 단축키 보호, Mission Control 버튼, 키보드/미디어 단축키를 세밀하게 조정합니다. |
| **케이블 진단** | 읽기 전용 USB-C 케이블 전력·속도 디코딩, 포트 활동, USB/Thunderbolt 장치 트리, 디스플레이 링크, 충전 제한 확인. |
| **선택적 기록** | 프로세스, 센서, 코어 기록은 기본적으로 꺼져 있습니다. 프로세스 기록은 이름, CPU, 메모리만 기록하며(경로, 인수, 사용자 이름 제외) 1~30일간 보관합니다. |
| **슬라임** | 마스코트는 Mac의 상태(파랑, 노랑, 빨강)를 반영하고 클릭, 마우스 오버, 드래그, 발열, 정리 완료에 반응하며 ‘동작 줄이기’와 VoiceOver를 존중합니다. |
| **테마 및 재질** | 라이트·다크·시스템 화면 모드, 솔리드·프로스트·Liquid Glass 표면 재질, Instrument 및 Pixel Retro 프리셋, VS Code 테마 가져오기, 표면 전반에 걸친 대비 검증 가독성. |
| **언어** | 영어, 번체 중국어, 간체 중국어, 일본어, 한국어, 스페인어 등 6개 UI 언어 지원. **설정 → 일반 → 언어**에서 macOS와 별도로 설정할 수 있습니다. |

## 개인정보 보호

- **로컬 우선.** MacHelper가 측정하고 스캔하고 저장하는 데이터는 사용자의 Mac 안에만 남습니다. 계정, 클라우드 동기화, 백그라운드 추적이 없습니다.
- **이 버전에는 텔레메트리가 없습니다.** 현재 텔레메트리 수신 서버가 없으며, 이 버전은 어떤 사용 통계나 진단 데이터도 보내지 않고 설정에도 텔레메트리 스위치가 없습니다. 소스 코드에는 익명 텔레메트리 모듈(`Sources/Telemetry`)이 있지만 비활성화되어 있습니다(`MHTelemetryEndpointURL`이 비어 있음). 향후 버전에 추가된다면 기본값은 꺼짐으로 두고 릴리스 노트에서 안내합니다.
- **네트워크 연결.** MacHelper는 기본적으로 4시간마다 Sparkle을 통해 GitHub Pages의 appcast(`https://smile-minecraft.github.io/MacHelper/appcast.xml`)를 확인하며, **설정 → 일반 → 자동으로 업데이트 확인**에서 끌 수 있습니다. 그 밖의 네트워크 연결은 사용자가 직접 실행할 때만 발생합니다: 업데이트와 릴리스 노트 다운로드, Homebrew 업데이트·업그레이드·제거 작업(`brew` 실행), 그리고 `brew.sh`나 **도움말 → Report a Problem…** 같은 링크 클릭 시입니다.

## 처음 실행

처음 실행할 때 MacHelper는 기본 설정, 선택적 **전체 디스크 접근 권한**, **Helper**, **AI 에이전트 스킬**을 다루는 6단계 **환영 가이드**(**도움말 → 환영 가이드…**에서 언제든 다시 재생 가능)를 엽니다. 선택적 권한을 부여하지 않아도 나머지 모든 기능은 정상 작동합니다:

1. **전체 디스크 접근 권한**을 켜면 디스크 분석과 정리가 ‘메일’ 다운로드나 다른 앱의 캐시 등 보호된 위치를 검사할 수 있습니다. **시스템 설정 → 개인정보 보호 및 보안 → 전체 디스크 접근 권한**에서 MacHelper를 활성화하면 가이드가 변경 사항을 자동으로 감지합니다. 시스템 무결성 보호(SIP)로 보호된 폴더는 계속 읽을 수 없으며 별도로 표시됩니다.
2. **Helper**는 팬 제어, 시스템 캐시 및 로그 정리, 시스템 백그라운드 항목, 시스템 프로세스 사용량에 사용되는 가벼운 root 데몬입니다. 가이드가 이를 설치하고 **시스템 설정 → 일반 → 로그인 항목 및 확장 프로그램**을 열어 승인을 안내한 뒤 응답 여부를 확인합니다. 모든 호출자의 코드 서명이 검증됩니다. 비활성화된 경우 사이드바 하단의 **Helper 설정…**을 클릭하면 Helper 설정을 다시 열 수 있습니다.
3. **AI 에이전트 스킬**은 감지된 에이전트(Claude Code, Codex 등)에 대해 기존의 사용자 지정 `SKILL.md` 파일을 덮어쓰지 않고 가이드에서 직접 설치할 수 있습니다.

## 명령줄

MacHelper에는 `machelper` CLI가 번들되어 있습니다(Homebrew 설치 시 자동 연결). 모든 명령은 `--json`을 지원하며, 변경을 가하는 명령은 기본으로 미리 보기를 수행합니다. 전체 개요는 `machelper guide`, 옵션은 `machelper <명령> --help`로 확인하세요.

```sh
machelper report --json                 # 비식별화된 전체 시스템 진단 리포트
machelper status --json                 # 실시간 하드웨어, 온도, 팬, 배터리 스냅샷
machelper cable --json                  # USB-C 케이블, 포트, 장치 트리, 디스플레이, 충전 정보
machelper cable charging                # 읽기 쉬운 충전 진단
machelper clean                         # 정리될 항목 미리 보기
machelper clean --max-risk low --yes    # 저위험 항목만 정리
```

`machelper cable`은 읽기 전용이며 관리자 권한이 필요하지 않습니다. SOP' e-marker VDO를 디코딩해 케이블 전력과 속도를 확인하고, USB-C 포트 활동과 USB/Thunderbolt 장치 트리를 나열하며, 디스플레이 링크를 보고하고 충전 제한을 설명합니다(데스크톱 Mac에서는 충전 진단을 해당 없음으로 보고합니다). VDO 비트 배치와 JSON 스키마 참고 사항은 [Sources/Cable/README.md](Sources/Cable/README.md)를 확인하세요.

## AI 에이전트와 함께 쓰기

Claude Code, Codex, OpenCode 같은 AI 어시스턴트에게 Mac이 느리거나 뜨거운 이유, 디스크를 채우고 있는 항목, 또는 `node_modules`와 Xcode 잔여물을 정리하는 방법을 물어볼 때 `machelper`는 구조화되고 안전한 인터페이스를 제공합니다.

- **단 한 번의 비식별화 진단(`machelper report`).** `machelper report --json`(또는 `machelper report --format markdown`)을 실행해 한 번의 호출로 하드웨어 정보, 실시간 지표, 건강 점수, 저장 공간 사용량, 보안 점검, 정리 미리 보기, 시동 항목을 수집할 수 있습니다. 사용자 이름, 홈 경로, 호스트 이름, IP, MAC 주소는 기본으로 삭제되며, JSON 출력에는 에이전트가 후속 명령을 이어 갈 수 있도록 `suggestedActions`와 `availableTools`가 포함됩니다.
- **미리 보기 우선 안전성.** 변경을 가하는 명령은 미리 보기만 수행하며 `--yes`를 전달하기 전에는 아무것도 바꾸지 않습니다. 제거된 항목은 `--permanent`를 지정하지 않는 한 휴지통으로 이동하며, 보호된 경로(키체인, 메일, 사진, `~/.ssh`, `~/Documents` 등)는 삭제할 수 없습니다.
- **예측 가능한 JSON.** `--json`은 `schemaVersion` 필드와 예측 가능한 종료 코드로 모든 명령에서 동작하며, `machelper --experimental-dump-help`로 전체 명령 트리를 확인할 수 있습니다.
- **내장 에이전트 스킬.** `machelper skill install claude` 또는 `machelper skill install codex`(설정에서도 가능)를 실행하면 에이전트가 먼저 조사 및 미리 보기를 수행하고 변경 전 사용자에게 확인하도록 지시하는 `SKILL.md`를 설치합니다.

```sh
brew install --cask smile-minecraft/tap/machelper
machelper guide                          # 에이전트가 가장 먼저 읽어야 할 가이드
machelper report --json                  # 비식별화 진단 리포트 + suggestedActions
machelper insights ~ --json              # 오래 안 쓴 큰 파일 및 비대해진 폴더
machelper clean --json                   # 정리 미리 보기. --yes 전에 사용자 확인 필요
```

언어 모델 친화적인 색인은 [llms.txt](llms.txt)에 있습니다.

## 호환성

MacHelper는 아직 `0.x` 단계이므로 CLI 출력 필드와 백업 형식이 마이너 버전 사이에 바뀔 수 있습니다.

`1.0`부터 다음을 약속합니다:

- **CLI JSON 출력:** 같은 `schemaVersion` 안에서는 필드만 추가되며, 기존 필드를 제거하거나 이름을 바꾸지 않습니다.
- **설정 백업:** 새 버전에서 이전 버전이 내보낸 설정 백업을 가져올 수 있습니다.

## 자주 묻는 질문

**CleanMyMac이나 iStat Menus를 대체할 무료 오픈 소스 앱이 있나요?**
네. MacHelper는 MIT 라이선스이며 정리, 메뉴 막대 시스템 모니터, 팬 제어, 디스크 분석, 앱 제거를 계정이나 구독 없이 네이티브 앱 하나로 통합해 제공합니다.

**Mac의 팬 속도는 어떻게 제어하나요?**
MacHelper를 설치하고 Helper(첫 실행 시 안내)를 설정하세요. 그런 다음 팬을 자동으로 실행하거나 고정 RPM 또는 사용자 지정 온도 곡선으로 작동시킬 수 있으며, 안전 상한선과 앱·전원별 자동 프로필도 사용할 수 있습니다.

**개인 정보를 유출하지 않고 AI 어시스턴트용 안전한 시스템 리포트를 얻으려면 어떻게 하나요?**
`machelper report --json`(또는 `--format markdown`)을 실행하세요. 하드웨어, 지표, 건강 점수, 저장 공간, 보안 점검, 정리 미리 보기, 시동 항목을 한 번에 수집하면서 사용자 이름, 경로, 호스트 이름, IP, MAC 주소를 자동으로 지워 줍니다.

**터미널에서 Mac 디스크 공간을 확보하려면 어떻게 하나요?**
`brew install --cask smile-minecraft/tap/machelper`로 설치한 뒤 `machelper clean`으로 미리 보고 `machelper clean --max-risk low --yes`로 저위험 캐시를 정리하세요. `machelper insights ~`로 오래 쓰지 않은 큰 파일이나 비대해진 폴더를 찾고, `machelper purge --path ~/Developer`로 `node_modules`, `target`, `.build` 같은 빌드 폴더를 삭제할 수 있습니다.

**Mac 앱과 잔여 파일을 완전히 제거하려면 어떻게 하나요?**
`machelper uninstall "앱 이름"`을 실행해 환경설정, 캐시, 컨테이너, 로그인 항목, Homebrew zap 일치 항목을 미리 본 뒤 `--yes`를 추가해 휴지통으로 옮기세요. `machelper uninstall --orphans`를 실행하면 이미 삭제된 앱의 잔여 파일을 찾을 수 있습니다.

**Intel Mac이나 구형 macOS에서도 동작하나요?**
MacHelper는 macOS 14 이상용 유니버설 빌드로 배포되어 Intel Mac에도 설치할 수 있지만, 개발자에게 Intel Mac이 없어 실기기에서 테스트한 적이 없습니다. Intel 지원은 실험적으로 봐야 하며, 주요 지원 및 테스트 대상은 Apple Silicon입니다. Intel Mac에서는 팬 제어가 기본적으로 꺼져 있으므로 팬 속도를 쓰려면 **팬** 창에서 **Experimental fan control**을 직접 켜야 합니다. Apple Silicon 전용 전력 세부 내역(CPU, GPU, 메모리 레일별)은 Intel에서 사용할 수 없습니다. macOS 13 이하는 지원하지 않습니다.

**MacHelper는 어떤 데이터를 수집하나요?**
수집하지 않습니다. 현재 텔레메트리 수신 서버가 없으며, 이 버전은 어떤 사용 통계도 보내지 않고 설정에도 텔레메트리 스위치가 없습니다. 소스 코드에 비활성화된 익명 텔레메트리 모듈이 있지만, 향후 활성화된다면 기본값 꺼짐으로 두고 릴리스 노트에서 안내합니다. 네트워크 연결은 Sparkle 업데이트 확인(**설정 → 일반**에서 끌 수 있음)과 업데이트 다운로드, Homebrew 명령 실행 등 사용자가 직접 트리거한 작업에만 쓰입니다.

## 소스에서 빌드

요구 사항: macOS 14 이상 Mac(Apple Silicon 테스트됨, Intel은 유니버설 빌드이나 실기기 미테스트), Xcode 26 이상, [XcodeGen](https://github.com/yonaskolb/XcodeGen)(`brew install xcodegen`). `make`를 실행하면 모든 타깃이 나열됩니다.

```sh
make setup      # 도구 확인, Sparkle 다운로드, MacHelper.xcodeproj 생성
make open       # Xcode에서 프로젝트 열기 후 ⌘R로 빌드 및 실행
make run        # 또는 build/ 아래에 Debug 복사본을 빌드해 열기
make test       # 패키지 테스트 실행 후 앱의 MacHelperTests 번들 실행
make install    # Release 빌드 -> /Applications/MacHelper.app 후 재실행
```

`make test`는 CI와 동일한 스크립트인 `scripts/ci/run-tests.sh`를 실행합니다. Swift 패키지용 `swift test`를 먼저 실행한 뒤, 창을 열지 않고 기본 설정도 건드리지 않는 비활성 앱 복사본 안에서 `MacHelperTests`(`Tests/AppTests`)용 `xcodebuild test`를 실행합니다. 실행 중 `com.machelper.MacHelper` 기본 설정이 바뀌면 스크립트는 실패하며, 사용자 본인의 MacHelper가 열려 있는 동안에는 경고를 띄우고 해당 검사를 건너뜁니다. 앱 테스트는 `build/`에 빌드됩니다. 시동 디스크 외부의 체크아웃에서는 빌드 산출물(실제로 실행되는 앱)만 `~/Library/Developer/MacHelper/TestProducts`에 저장되며, 더 이상 존재하지 않는 체크아웃의 폴더는 다음 테스트 실행 때 삭제됩니다.

일상적인 빌드는 `/Applications`를 수정하지 않고 `build/`를 대상으로 합니다. 두 복사본이 설정과 데이터를 공유하므로 `build/`에서 실행하기 전에는 설치된 MacHelper를 먼저 종료하세요. root Helper 변경 사항(팬 제어, 시스템 정리)을 테스트할 때는 `make install`이 가장 간편합니다. 소스 파일을 추가하거나 삭제한 뒤에는 `make project`를 실행하고, 데스크톱 Mac에서 배터리 수치를 시뮬레이션하려면 `make run ARGS=--demo-battery`를 실행하세요.

**성능 프로파일링:** MacHelper는 스캔, 샘플링, UI 핵심 경로 전반에 `OSSignposter` 계측을 포함합니다. 명령줄에서 Instruments 트레이스를 캡처하려면 `scripts/perf/xctrace-profile.sh`를 실행하세요.

<details>
<summary><b>개발자 참고: 로컬 Xcode 설정, 저장소 구조, 스크린샷, 릴리스 및 번역</b></summary>

### 로컬 오버라이드 및 서명

빌드는 `xcode-select`의 활성 Xcode를 사용합니다. 이 저장소에서만 특정 Xcode를 고정하려면 git에 무시되는 `Config/Local.env`를 생성하세요:

```sh
DEVELOPER_DIR=/Applications/Xcode-26.2.app/Contents/Developer
```

`Config/Signing.xcconfig`는 기본적으로 ad-hoc 서명을 사용합니다. 다시 빌드한 뒤에도 Helper 등록이 유지되도록 하려면 git에 무시되는 `Config/Local.xcconfig`에 팀을 설정하세요(무료 Apple ID Personal Team도 동작합니다):

```
DEVELOPMENT_TEAM = XXXXXXXXXX
CODE_SIGN_STYLE = Automatic
CODE_SIGN_IDENTITY = Apple Development
```

### 저장소 구조

| 경로 | 용도 |
|---|---|
| `App/` | SwiftUI/AppKit 메뉴 막대 앱 |
| `Helper/` | root Helper 데몬(팬 쓰기, root 전용 유지 관리) |
| `Sources/SMCKit`, `Metrics`, `FanControl` | 하드웨어 접근, 샘플링, 팬 곡선 및 정책 |
| `Sources/DiskScan` | 초고속 `getattrlistbulk` 스캐너, 차트 레이아웃, 중복 탐지, 스캔 스냅샷 |
| `Sources/CleanEngine` | 정리 규칙, 안전 검사, 제거 도구, 시동 항목, 자동 정리 |
| `Sources/Storage` | 지표 기록(GRDB) |
| `Sources/machelper` | CLI |
| `docs/release-notes/` | 업데이트 창에 표시되는 번역된 릴리스 노트 |
| `scripts/perf/` | `xctrace-profile.sh` 성능 추적 도우미 |

### README 이미지 다시 생성하기

`make screenshots`(또는 Debug 빌드에서 `MacHelper --snapshot-demo DIR`)를 실행하면 `overview`, `monitor`, `health`, `disk`, `cable`, `panel-cpu`, `panel-power`, `menubar.png`의 합성 스크린샷을 렌더링하며, `--export-mascot-gif FILE`로 슬라임 애니메이션을 내보냅니다.

### 릴리스

1. [CHANGELOG.md](CHANGELOG.md)의 **Unreleased** 항목을 새 `## [x.y.z]` 섹션으로 옮깁니다(GitHub 릴리스 노트와 영어 업데이트 창 노트에 사용).
2. 해당 섹션을 `zh-Hant`, `zh-Hans`, `ja`, `ko`, `es`용 `docs/release-notes/x.y.z/<lang>.md`로 번역합니다.
3. `scripts/release.sh build x.y.z` — 드라이 런: 테스트, 클린 Release 빌드, DMG 및 zip.
4. `SPARKLE_APPCAST=1 scripts/release.sh prepare x.y.z` — 테스트, Developer ID 빌드, 공증, 버전 커밋, `vx.y.z` 태그 및 Sparkle appcast 생성.
5. `scripts/release.sh publish x.y.z` — `main`과 태그를 푸시하고 GitHub 릴리스를 생성하며 [Homebrew tap](https://github.com/smile-minecraft/homebrew-tap)을 업데이트한 뒤 GitHub Pages에 appcast를 게시합니다.

CI(`.github/workflows/ci.yml`)는 모든 푸시와 풀 리퀘스트마다 단위 테스트와 ad-hoc 서명 빌드를 실행합니다.

### 번역

영어가 원본 언어입니다. 번역은 String Catalog(`App/Resources/Localizable.xcstrings`, `Sources/CleanEngine/Localizable.xcstrings`, `Sources/CleanEngine/Rules.xcstrings`의 `rule.<id>.title`)에 있습니다. Xcode나 `scripts/l10n/add.py --lang <code>`로 언어를 추가한 뒤, 빌드 후 `scripts/l10n/check.py`를 실행해 누락 여부를 검증하세요. 새 언어는 `AppLanguage.all`(`App/Main/AppLanguage.swift`)과 `NOTE_LANGS`(`scripts/sparkle/appcast.sh`)에도 등록하고 해당 언어 README를 추가합니다.

</details>

## 문제 보고

- **버그 및 기능 요청:** 앱에서 **도움말 → Report a Problem…**을 선택하면 버전 정보가 미리 채워진 GitHub 이슈가 열리며, [GitHub Issues](https://github.com/smile-minecraft/MacHelper/issues)에 직접 등록할 수도 있습니다.
- **보안 취약점:** 공개 이슈를 열지 말고 저장소의 **Security** 탭에서 GitHub private vulnerability reporting을 이용해 주세요. 자세한 내용은 [SECURITY.md](SECURITY.md)를 참고하세요.

## 라이선스

MIT — [LICENSE](LICENSE)를 참고하세요.

### 서드파티 라이선스 및 고지

MacHelper는 [GRDB.swift](https://github.com/groue/GRDB.swift), [Sparkle](https://github.com/sparkle-project/Sparkle), [swift-argument-parser](https://github.com/apple/swift-argument-parser), [Cubic 11](App/Resources/Fonts/Cubic_11-OFL.txt) 폰트(SIL Open Font License 1.1)를 사용합니다. 전체 라이선스 문구는 앱의 **도움말 → Acknowledgements**에서 확인할 수 있습니다.
