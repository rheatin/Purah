# GitHub PR Radar (`com.purah.market.github-pr-radar`)

Track 1 JS starter plugin tracking open GitHub Pull Requests on the edge rail with SecretStore-backed Personal Access Token storage.

## Showcased Phase 7.1 Capabilities
- `secretField` settings control stored strictly in Purah's `0600` `SecretStore` (never `UserDefaults`).
- Manifest `allowedDomains: ["api.github.com"]` gating `purah.http.fetch` with `Authorization: Bearer ...`.
- `textField`, `markdown`, `link`, `badge`, `buttonRow`, `contextMenu()`, `purah.openURL`, `purah.setAlert`, and `getAIContext()`.
