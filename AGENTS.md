# SaneScan Agent Instructions

Use plain English. Keep it short and direct.

## Read First

1. `README.md`
2. `DEVELOPMENT.md`
3. `ARCHITECTURE.md`
4. `SESSION_HANDOFF.md`

## Project Rules

- SaneScan is an iPhone/iPad-only App Store app.
- Keep customer scan data local by default.
- Do not add analytics, tracking, cloud sync, or account requirements without an explicit product decision.
- Camera and Photos permissions are feature-scoped: request them only when the user starts scanning or importing.
- After the GitHub route exits 75, use `./scripts/SaneMaster.rb verify` as the Mini fallback when the wrapper supports the app.
- Builds and tests follow SaneProcess `docs/AI_RESOURCES.md`. From this checkout run `./scripts/SaneMaster.rb github_mac --app SaneScan --commit SHA` before a Mini build. Do not prefix ruby. Do not build on the Air.

## Product Direction

The wedge is a private scanner for old photos and documents:

- Photo import and cleanup for family archive scans.
- VisionKit document scanning for receipts, forms, and papers.
- Vision OCR for searchable text.
- PDF export with images and recognized text.
- Free MIT app. Keep setup. Donate replaces purchase.
