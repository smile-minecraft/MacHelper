MacHelper가 디스크 분석, 중복 파일 검색, 실시간 지표, 기록 조회 및 CLI 명령의 속도를 높이고, 메인 창·메뉴 막대 팝오버·모든 기능 페이지의 애니메이션을 공유 **Motion** 토큰으로 통일했습니다. 또한 정리 규칙을 확장하고 실행 중인 앱 소유 폴더 보호를 추가했으며, Homebrew로 설치한 앱을 `brew`로 제거하고 핵심 상태 머신에 시드 기반 속성 테스트를 도입했습니다.

### 성능 개선
- **디스크 분석(`DiskScanner`, `ScanCache`)**: `getattrlistbulk` 열거에서 `ATTR_CMNEXT_PRIVATESIZE`를 제외해 `cloneRefCount > 1`인 공유 파일만 `getattrlistat`으로 클론 크기를 조회하고, 저장된 스캔을 중첩 JSON 대신 평면 전위 배열 형식의 `ScanCache` v2로 전환했습니다.
- **중복 파일 검색(`DuplicateFinder`)**: 크기 버킷 → inode 통합 → 4 KB 접두사 → 앞뒤 64 KB → 전체 SHA-256 단계로 좁혀가며, 스레드별 재사용 버퍼와 클라우드 전용 파일 차단을 갖춘 병렬 `open`/`pread` 읽기로 처리합니다.
- **시스템 지표(`Metrics`)**: PID와 커널 시작 시각으로 키를 삼는 `ProcessIdentity` 캐시(`exec()` 대응 10초 만료)를 추가하고, CPU/디스크 샘플러를 경량 `RUSAGE_INFO_V1`/`RUSAGE_INFO_V2`로 전환했으며, 샘플러 테이블·sysctl 버퍼·앱 표시 이름·HID/GPU 이름·IOReport 채널 메타데이터를 재사용/메모화했습니다.
- **기록 저장소(`MetricsHistory`)**: `series_sample`에 `(series, time)` 인덱스를 추가(migration v9)하고, `processUsage` 분당 집계를 SQL로 이동했으며, 다중 행 일괄 삽입과 단일 트랜잭션 `settings()` 읽기를 적용했습니다.
- **정리 스캔 및 실행(`CleanScanner`, `ProjectArtifacts`, `AppDelegate`)**: `ClaimedPaths` 인덱스로 중복 경로 확인을 최적화하고 저장소당 `git ls-files`를 한 번만 실행합니다. `machelper status`와 `report`에서는 속도 측정 대기 중 SMC 키 탐색과 제거 가능 공간 조회를 겹쳐 실행하며, 비세션 실행 플래그에서는 `UpdaterController`와 `FinderMenuChannel`을 건너뜁니다.

### 정리 및 제거
- **Homebrew Cask 제거**: **제거** 화면과 `machelper uninstall`이 `Caskroom`의 Homebrew `.app`을 감지해 `--zap` 없이 `brew uninstall --cask`로 본체와 등록 정보를 제거하며, 선택한 잔여 파일은 기존처럼 MacHelper가 휴지통으로 옮깁니다(`--no-homebrew` 폴백 유지).
- **규칙 확장 및 정밀 정리**: Apple 시스템 서비스, 주요 브라우저(Zen, Vivaldi, Opera, Opera GX, Chromium, DuckDuckGo, Yandex, Firefox Developer Edition/Nightly), 오피스·메신저·생산성 앱 및 개발자 도구(Antigravity, Cursor, Windsurf, Docker Desktop, JetBrains 전 IDE 및 EAP/RustRover/Toolbox, rustup) 캐시 규칙, `_prebuilds`를 포함하도록 확장한 npm 규칙과 순환 진단 로그·아카이브 전원 로그용 정밀 정리 대상을 추가했습니다.
- **데이터베이스·오프라인 미디어·실행 중 앱 보호**: 사용 중인 시스템 SQLite DB(`-wal`/`-shm` 포함)와 `.timesync` 표식을 보호하고, Spotify 오프라인 재생 목록(`Data`, `Storage`)을 `app.spotify-caches`와 `user.caches` 모두에서 제외했습니다. 와일드카드 규칙(`app-support.caches`, `user.caches`, `user.logs`)은 일반 접미사를 거른 뒤 실행 중인 앱이 소유한 폴더를 스캔과 실행 단계에서 모두 건너뜁니다.

### 인터페이스 및 애니메이션
- 페이지 전환 시 빈 프레임이 번쩍이던 문제를 수정해 `Motion.pageIn` 진입 시 불투명 상태를 유지하고 컨테이너를 클리핑하며, ‘동작 줄이기’가 켜져 있으면 페이지 전환 애니메이션과 `FinderHUD` 페이드를 생략하고 즉시 `orderOut`합니다.
- 모든 기능 페이지와 `HelperRecoveryBanner`를 공유 `Motion` 토큰으로 통합하고, 조건부 뷰에 트랜지션을 배치해 이중 애니메이션을 제거했으며, `TreemapChart` 손쉬운 사용 레이블과 `DiskChartLayoutTicket`을 통한 이전 백그라운드 레이아웃 폐기를 적용했습니다.

### 케이블 및 CLI
- **케이블** 화면에서 USB 장치 트리를 물리 포트별로 분리하고 전체 너비 카드 레이아웃과 필요한 경우에만 표시되는 e-marker 경고를 적용했습니다.
- `machelper updates`는 기본적으로 백그라운드 `brew update`를 실행하지 않고 로컬 카탈로그를 즉시 읽으며 텍스트 출력에 `--refresh` 안내를 표시합니다. `machelper report` 역시 불필요한 업데이트 대기를 중단했습니다.

### 안정성 및 테스트
- 모니터, 알림, 케이블, 상태 점검, 설정 내보내기/가져오기, 정리 실행, 팬 제어, 권한 상승 작업, 권한 흐름, Tweaks, Helper XPC 연결에 명시적 값 타입 상태 머신과 시드 기반 속성 테스트를 추가했고, `SecurityAudit.tool()` 시간 초과, `FinderMenuRequest` 대소문자/심볼릭 링크 경로 검사, `QuitGuard` 이벤트 복사 실패 시 통과 처리를 수정했습니다.
