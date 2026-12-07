## Terminal tabs, a Transcripts panel and an optional modularOS agent board

### Added
- **Terminal tabs** at the bottom of the panel. A tab takes its name from the terminal title (up to 15 characters) and can be renamed.
- **TRANSCRIPTS** section under SKILLS, shown when the vault has a transcript backlog: lists the new transcripts in it. ⟳ only checks GitHub and writes nothing; a file is downloaded when you select or open it. **Settings → Transcripts: sources** limits the list to transcripts whose `**Source:**` line matches.
- **Optional terminal host for [modularOS](https://github.com/klemensgc/modular-os)**, the macOS app that shows your coding agents. Off by default. When you turn it on, the app sees your terminal tabs, can open an agent's terminal in Obsidian, start an agent in a project folder and stop a turn (Esc).

### Changed
- SKILLS shows your top 3 skills.
- Plugin settings live in one store (`data.json`), so they are no longer lost between restarts.
- Google Workspace: accounts are kept per vault, and an empty OAuth client never overwrites stored client data.
- Smaller download: `main.js` and `mcp-server.js` are now minified and have no inline source maps. `mcp-server.js` is about 13 MB (it was about 105 MB).

### Upgrading
BRAT updates the plugin automatically. Reloading the plugin ends the running terminal sessions, so finish or pause your agents first. Claude sessions can be resumed from the restore picker.

Starting with 2.5.0 the plugin is built from the modularOS monorepo; this repository keeps the source up to 2.4.1.
