# Security Policy

Skyflare is a high-privilege desktop automation agent: it reads the Accessibility tree, can inject keyboard and mouse events, and sends window context to a model endpoint that you configure. It is alpha software provided without warranty (see [LICENSE](LICENSE)). Do not use it for unattended operation, transactions, credentials, or sensitive documents.

## Reporting a vulnerability

Please report vulnerabilities privately through the hosting platform's security advisory feature (for example, GitHub Security Advisories) or by email to onwardsight@outlook.com. Do not open a public issue containing API keys, tokens, private window screenshots, or other personal data. Include the affected version/commit, macOS version, reproduction steps, and the expected security boundary that was bypassed.

## Supported versions

Only the latest commit on the main branch and the current 1.0-alpha line receive security fixes. The earlier Skydive Lite 0.1/0.2 snapshots are historical records and are not supported.

## Known trust-boundary notes

- Skyflare is not sandboxed and has no independent policy engine. Its regex-based secret and risk filters are heuristics and will both miss and over-block.
- App control uses a blocklist, not an allowlist. Any installed app outside the blocklist can be operated.
- With vision enabled, a compressed JPEG of the frontmost window is sent to the configured model endpoint when the window is not classified as sensitive.
- The model endpoint receives the goal, app/window titles, control summaries and positions, and recent tool results. Only use shareable windows with cloud models.
- System-level input events already delivered cannot be reliably rolled back.
