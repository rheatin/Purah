# Pomodoro Timer (`com.purah.market.pomodoro-timer`)

Ambient Pomodoro focus/break timer for Project Purah with live rail gauge, edge attention alerts, and AI Bridge actions.

## Showcased Phase 7.1 Capabilities
- `metricRing`, `slider`, `toggle`, `buttonRow` declarative primitives.
- `purah.setAlert(title, severity)` / `purah.clearAlert()` wired into `PurahAlertStore`.
- Off-`@MainActor` 1 Hz `onPollingTick` countdown.
- `contextMenu()`, `getAIContext()`, `getAIActions()`, and `executeAIAction()`.
