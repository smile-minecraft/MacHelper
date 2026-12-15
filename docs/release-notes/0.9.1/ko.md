MacHelper에 Finder 잘라내기 배지, 새 폴더 생성, 재구성된 Tweaks 옵션 레이아웃을 추가하고, 팬 안전 제어, 시스템 메트릭, 디스크 스캔, 정리 엔진, 권한 헬퍼, SwiftUI 인터페이스 및 CLI 전반의 안정성·보안·성능을 대폭 개선했습니다.

### Tweaks 및 Finder
- **Finder 잘라내기 배지 및 취소 힌트**: Finder에서 잘라낸 파일에 가위 배지와 간단한 `Esc` 취소 힌트를 표시하며, 앱 시작 또는 앱 전환 시 오래된 배지를 자동으로 정리합니다.
- **Finder에서 새 폴더 만들기**: Finder 컨텍스트 메뉴 또는 사용자 지정 단축키로 현재 활성 Finder 창에 새 폴더를 바로 생성할 수 있습니다.
- **Tweaks 옵션 레이아웃 개편**: 각 토글 아래에 세부 옵션을 분리 배치하고 조건부 표시, 확장 애니메이션 및 단일 활성 단축키 레코더를 적용했습니다.
- **채널 및 이벤트 탭 강화**: Finder 배지 알림의 비정상적인 리비전 점프(`Int64.max` 등)와 시스템 경로를 차단하고, 보안 입력 시 `tapDisabledByUserInput`에 지수 백오프를 적용하며, `TweakStore`를 수정 시간/크기로 캐싱하고 `GlobalHotKey` 해제를 스레드 안전하게 수정했습니다.

### 하드웨어, 메트릭 및 팬 안전
- **Fail-Closed 팬 제어**: 팬별 하드웨어 RPM 상하한을 캐싱하고, 읽기 실패나 잘못된 범위 시 0 RPM으로 클램핑하지 않고 쓰기를 거부합니다. SMC 데이터 크기(`1...32`), 안전한 정수 변환 및 `fanCount` 범위(`0...16`)를 검증합니다.
- **신뢰할 수 있는 해제 및 절전 비차단**: `setAutomatic` 실패 시 추적을 유지해 백오프 재시도하고, 모드 쓰기 대기 시간을 락 밖으로 이동했으며, 자동 유휴 폴링을 10초로 완화하고 `willSleep` 해제를 비동기화해 `IOAllowPowerChange` 지연을 제거했습니다.
- **Mach 포트 누수 및 락 경합 해소**: `CPUSampler`와 `MemorySampler`에서 `mach_host_self()`를 캐싱해 초당 누수를 제거하고, `system_profiler`를 전용 백그라운드 큐와 15초 하드 타임아웃으로 이전했으며, HID 속성 캐싱 및 `ProcessSampler`/`NetworkDetailsSampler` 락 외부 읽기 등 샘플러 핫패스를 최적화했습니다.

### 디스크 분석, 저장소 및 정리
- **디스크 차트 경쟁 상태 수정 및 캐싱**: 메인 액터에서 불변 스냅샷을 생성한 뒤 백그라운드에서 Sunburst/Treemap을 계산해 `detachFromTree()`와의 데이터 경쟁을 제거하고, 저장된 스캔 복원 시 로딩 상태를 표시하며, 필터 미적용 `largestFiles` 캐싱 및 top-k min-heap을 도입했습니다.
- **결정적 스캔 및 용량 회수**: 하드 링크/APFS 클론 귀속을 결정적으로 통일하고, 핫 루프에서 `MHDirEntry` 포인터 접근을 사용하며, 비 APFS 긴 파일명에 `ENAMETOOLONG`을 반환하고, `tmutil` 파이프 동시 읽기(15초 제한) 및 `HistoryStore.clear()`의 `VACUUM` 실행으로 실제 파일 크기를 줄입니다.
- **정리 엔진 및 권한 작업 강화**: `OperationLog`를 `O_APPEND` + `flock` 원자적 추가, 2 MB 로테이션 및 끝부분 역읽기로 교체하고, 사용자 규칙 검증과 손상 파일 격리, `CleanExecutor` `(dev, ino)` 검증 및 프로세스 캐시, 공통 타임아웃 실행기, `SystemLeftovers` 배타적 `renameatx_np(RENAME_EXCL)`, `VSCodeTheme` include 경계 강화 및 HTTPS 전용 텔레메트리를 적용했습니다.

### 인터페이스 및 앱 안정성
- **재렌더링 및 메인 스레드 I/O 절감**: 링 버퍼 시닝을 공통화하고 고빈도 메트릭 카드를 분리하며, 건강 점수를 캐싱하고, 기록 DB 열기와 백그라운드 녹화 I/O를 메인 스레드 밖으로 이동했으며, `ThemeStore` 저장 디바운스 및 외관/Dock 아이콘 캐싱을 적용했습니다.
- **상태 가드 및 백업 무결성**: 고아 파일 삭제, 휴지통 이동, 최적화, 자동 정리, 시작 항목, 팬, 케이블에 단일 실행 및 세대 가드를 추가하고, 작업 기록과 설정 가져오기를 백그라운드로 이동(4 MB 제한)하며, 설정 백업의 `try?` 오류 무시 문제를 수정했습니다.

### 명령줄 및 인프라
- **CLI 검증 및 테스트 추가**: 음수/오버플로 숫자 인자 크래시를 방지하고, 나머지 5개 하위 명령에 `--json`을 추가하며, 오류 형식과 `ByteSize`를 통일하고, 단일 `status` 대기 단축, `report` 잘림 표시, 동시 설정 병합 저장 및 `CLITests` 스위트를 추가했습니다.
- **CI, 스크립트 및 Launchd**: CI 권한 최소화, `.stringsdata` 누락 시 `l10n/check.py` 실패 처리, `release.sh`/`install.sh` 정리 개선 및 Helper/MonitorAgent `KeepAlive` 정책을 최적화했습니다.
