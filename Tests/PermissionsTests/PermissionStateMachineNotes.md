# Permission state machines (working notes for PR description)

## App/Permissions/PermissionCenter.swift
- Row states: `.checking` before the first read, then `PermissionResolver.state(for:snapshot:requirements:)`.
- Center states: unloaded (`hasLoaded == false`) → loaded; `refresh()` performs one read pass, `apply` rebuilds rows.
- Seams: `source` (a `PermissionSource`, live `SystemPermissionSource`), `requirements` (live `currentRequirements()`) and `accessibilityPrompt` (live `AccessibilityAuthority.requestPrompt()`) are parameters with live defaults, so the read pass and one row action run in tests without TCC, `SMAppService` or the Helper. The activation observer is only installed for the live source.
- Transitions: `request(id)` acts per permission; `.openAtLogin` toggles (`.granted` → `setOpenAtLogin(false)`, else → `true`).
- Transition: `watch()` starts one shared poller while guidance screens are visible; the last watcher leaving cancels it.
- Invariant: `items` is rebuilt from a single snapshot and ordered by `PermissionOrder.sorted` (required+missing first).
- Invariant: overlapping `refresh()` calls share one in-flight pass through `inFlightRefresh`.
- Invariant: `lastActionError` is cleared at the start of every action and set only on a failed action.
- Invariant: at most one Accessibility fresh-process probe per 2 s; non-interactive runs never probe.
- Invariant: `apply` never mutates state partially — rows change only as a whole set after a read.

## App/Permissions/PermissionFlow.swift
- State per row: `PermissionState` → one `PermissionPrimaryAction` (or none).
- `.checking` → no action; `requiresRelaunch` → `.relaunch` regardless of state.
- Helper: `.granted` → none, `.needsApproval` → `.openSettings`, `.denied` → `.repairHelper`, `.notRequested`/`.notApplicable` → `.installHelper`.
- Open at login: `.granted` → `.turnOffAtLogin`, `.needsApproval` → `.openSettings`, otherwise → `.turnOnAtLogin`.
- Accessibility/Automation/Notifications: `.granted` → none, `.notRequested`/`.notApplicable` → `.allow`, `.denied`/`.needsApproval` → `.openSettings`.
- Full disk access/Finder extension: `.granted` → none, else `.openSettings`.
- Background agents: `.needsApproval` → `.openSettings`, `.notRequested`/`.denied` → `.setUpAgent` when required else `.checkAgain`, `.granted`/`.notApplicable` → none.
- Transition: `trigger` shows the pre-prompt for `.installHelper`/`.allow`, otherwise performs the action.
- Transition: `start`/`confirmPrePrompt` re-read the state before choosing the action.
- Invariant: an action is derived only from the live state, never remembered across reads.
- Invariant: `agentError` is set only when a re-registration did not reach `.granted`/`.needsApproval`.
- Invariant: `followHelperApproval` only probes (never repairs/registers) and stops on cancellation.

## App/Permissions/PermissionInfo.swift
- Static data, no runtime state machine: one `PermissionInfo` per `PermissionID`.
- `grantMethod` values: `.systemToggle`, `.addAppManually`, `.systemPrompt`, `.loginItemsApproval`.
- Transition: `grantMethod` decides which path a row takes (`openSettings` vs `.allow` vs Helper registration).
- Invariant: `info(for:)` is total over `PermissionID.allCases` — no permission is missing.
- Invariant: `PermissionInfo.all` is exactly the `PermissionID.allCases` set (same count, same order).
- Invariant: every entry names a `settingsPane` that can be opened, and `.loginItems` is used for Helper approvals.
- `PermissionState.label`: `.granted` → On, `.needsApproval` → Needs approval, `.denied` → Denied, `.notRequested` → Not granted, `.notApplicable` → Not needed, `.checking` → Checking…
- Invariant: one label per `PermissionState` case — no state is described twice.
