# @modular-context/mcp-google-workspace

> **Deprecated.** This bundled Google Workspace MCP server stays in modularOS 2.6.1, so accounts you already
> connected keep working, and will be removed in a future version. For new setups, use your own MCP server for
> Google Workspace.

MCP server exposing 25 Google Workspace tools to Claude Code — Gmail, Calendar, Drive, Docs, Sheets, Slides. Designed to work with the Modular Context Obsidian plugin from [modularOS](https://github.com/klemensgc/modular-os) (`core/packages/plugin`) — the plugin handles OAuth flow, token storage, and writes per-account credentials sidecars that this server reads on demand.

> **Status:** v1.3.0 stable — 25 tools across 6 Google Workspace products, multi-account support. Ships with modularOS 2.6.1 as `mcp-server.js`.

## Connect Google with your own OAuth client

modularOS ships without a shared Google OAuth client. Each person creates their own client once (about 5 minutes) and
pastes it into the plugin. The client and your tokens stay on your Mac; nobody else's app sits between you and Google.

1. **Project.** In [Google Cloud Console](https://console.cloud.google.com/), create a project (or pick one of yours).
2. **APIs.** In **APIs & Services › Library**, enable: Gmail API, Google Calendar API, Google Drive API, Google Docs
   API, Google Sheets API, Google Slides API.
3. **Consent screen.** Open **Google Auth Platform** (the OAuth consent screen) and click **Get started**: any app
   name, your email as support and contact email, audience **External** (or **Internal** if your account belongs to a
   Google Workspace organization and the app is only for its members).
4. **Test users.** With an External app in Testing, go to **Audience › Test users** and add every Google account you
   will connect.
5. **Client.** In **Clients**, click **Create client**, choose application type **Desktop app**, give it a name and
   create it. Copy the **Client ID** (ends with `.apps.googleusercontent.com`) and the **Client secret**.
6. **Paste.** In Obsidian, run **Google Workspace: Connect (or add account)** from the command palette (or click
   **Connect with Google** under **Accounts** in the plugin's About window, the info button in its sidebar). Paste
   the Client ID and Client secret into **Connect with your own Google OAuth client** and click **Connect with my
   OAuth client**.
7. **Sign in.** Your browser opens. Google warns that it hasn't verified the app: this is your own app, so choose
   **Continue** and approve the access listed below.

More accounts: **+ Add another account** in the same window offers the client you already pasted; add each new
account as a test user first. Every account keeps the client it signed in with, and the plugin refreshes its token
with that client.

Access the plugin asks for: `openid`, `email`, `profile`, `gmail.modify`, `calendar`, `drive.file`,
`drive.metadata.readonly`, `documents`, `spreadsheets`, `presentations`.

**Testing mode signs you out weekly.** Google expires refresh tokens of an External app in Testing after 7 days, so
the plugin will ask you to sign in again. To avoid it, set **Audience › Publishing status** to **In production** (your
app stays unverified: Google keeps showing the warning from step 7, which is fine for your own use), or use an
Internal app in a Google Workspace organization.

**"Error 403: access_denied"** means the Google account is not a test user of your client: add it in step 4 and try
again.

## Accounts

Multiple Google accounts can be connected simultaneously. Each tool accepts an optional `account` parameter (email, case-insensitive):

- Omit → primary account (first-connected or user-selected via plugin)
- Provide email → server resolves via `accounts-index.json`
- Unknown email → error `ACCOUNT_NOT_FOUND`

Plugin writes per-account credentials to `~/.modular-context/mcp-google/accounts/{filename}/credentials.json` with the index at `~/.modular-context/mcp-google/accounts-index.json`.

## Tools (25)

**Gmail (4):**
- `gmail_search` — query with Gmail syntax, optional body extraction
- `gmail_draft` — create draft (not sent)
- `gmail_send` — send immediately (skip draft)
- `gmail_modify_labels` — add/remove labels (system + custom). Archive = remove INBOX, mark-read = remove UNREAD, star = add STARRED.

**Calendar (6):**
- `calendar_list_calendars` — enumerate all calendars (primary + secondary + shared)
- `calendar_list_events` — events in date range
- `calendar_create_event` — create event, sendUpdates=none default
- `calendar_update_event` — patch existing event
- `calendar_delete_event` — delete event
- `calendar_freebusy` — query busy windows across calendars

**Drive (4):**
- `drive_list_files` — list with Drive query syntax filter, pagination, ordering
- `drive_search` — full-text search across content + names
- `drive_download_file` — fetch content (Google-native auto-exported as text; binary → base64)
- `drive_upload_file` — create with utf-8 or base64 content + optional parent folder

**Docs (3):**
- `docs_read_doc` — plain-text extraction walking body content (paragraphs + tables)
- `docs_create_doc` — new doc with title + optional initial content
- `docs_update_doc` — mode=append (at end) or mode=replace (wipe + insert)

**Sheets (5):**
- `sheets_list_sheets` — spreadsheet metadata + sheet tabs (titles, IDs, dimensions)
- `sheets_read_range` — read A1-notation range, 2D string array
- `sheets_write_range` — overwrite range, USER_ENTERED parses formulas/dates
- `sheets_append_row` — append rows to data region end
- `sheets_create_spreadsheet` — new spreadsheet with optional sheet tab titles

**Slides (3):**
- `slides_read_presentation` — metadata + plain-text per slide
- `slides_create_presentation` — new presentation with title
- `slides_add_slide` — insert slide with layout (BLANK / TITLE / TITLE_AND_BODY / SECTION_HEADER / TITLE_AND_TWO_COLUMNS / CAPTION_ONLY)

Each tool definition:

### `gmail_search`

Search Gmail messages using Gmail's native query syntax.

**Input:**
```ts
{
  query: string;           // "is:unread from:x@y.com after:2026-04-01"
  maxResults?: number;     // default 20, max 100
  includeBody?: boolean;   // default false — lighter responses
}
```

**Returns:** Array of `{ id, threadId, subject, from, to, snippet, date, body? }`

### `gmail_draft`

Create a Gmail draft (user sends manually from Gmail UI).

**Input:**
```ts
{
  to: string[];
  cc?: string[];
  subject: string;
  body: string;               // plain text
  replyToThreadId?: string;   // for replies
}
```

**Returns:** `{ draftId, webUrl }` — open `webUrl` to review/send.

### `calendar_list_events`

List calendar events in a date range.

**Input:**
```ts
{
  calendarId?: string;   // default "primary"
  timeMin: string;       // ISO 8601
  timeMax: string;       // ISO 8601
  maxResults?: number;   // default 50
}
```

**Returns:** Array of `{ id, summary, description?, start, end, attendees[], location?, meetingLink?, htmlLink }`

### `calendar_create_event`

Create a calendar event. Does NOT send invites by default.

**Input:**
```ts
{
  calendarId?: string;       // default "primary"
  summary: string;
  description?: string;
  start: string;             // ISO 8601
  end: string;               // ISO 8601
  attendees?: string[];
  location?: string;
  sendUpdates?: "all" | "externalOnly" | "none";  // default "none"
}
```

**Returns:** Created event object.

## Install

**Automatic (recommended):** Every modularOS release carries this server as `mcp-server.js`, next to the plugin's `main.js`. The plugin fetches it from its own release when it is missing (BRAT copies only `main.js`, `manifest.json` and `styles.css`), checks it against the SHA-256 built into `main.js`, and installs it on the first Google Workspace Connect. Install location: `~/.modular-context/mcp-google/`.

**From source:** `cd core && npm ci && npm run build:mcp-google` builds `core/packages/mcp-google/dist/index.js`; the plugin build copies it as `mcp-server.js`.

**Manual:** Not currently supported standalone. A future v2 may ship as publishable npm package for bring-your-own-integration use.

## Configuration

The MCP server reads environment variables set by the plugin via `.mcp.json`:

| Variable | Purpose |
|----------|---------|
| `MC_CREDENTIALS_PATH` | Path to credentials sidecar (plaintext JSON, 0600) |
| `MC_LOG_PATH` | Path to server log file (appended, rotated at 10MB) |
| `MC_LOG_LEVEL` | `ERROR` / `WARN` / `INFO` / `DEBUG` (default `INFO`) |

## Security notes

The credentials sidecar (`~/.modular-context/mcp-google/credentials.json`) contains:
- OAuth refresh token (long-lived)
- OAuth client ID + secret (public for desktop apps per RFC 8252)
- Account email
- Current access token (short-lived)

Stored as plaintext JSON with `0600` file permissions (user-readable only), in a user-scoped folder. Comparable security profile to `~/.aws/credentials`, `~/.config/gcloud/application_default_credentials.json`, and `~/.ssh/` keys.

**Recommended:** exclude `~/.modular-context/` from Time Machine / cloud backups. On macOS enable FileVault for disk-level encryption.

## Troubleshooting

**`TOKEN_MISSING` error:** Credentials sidecar not found. Connect Google Workspace via plugin UI first.

**`TOKEN_EXPIRED` error:** Refresh token invalidated by Google (revoked, 6mo idle, password change). Disconnect + Reconnect via plugin.

**Tool returns no results:** Check that the API is enabled in your Google Cloud project and the scope was granted at sign-in (see "Connect Google with your own OAuth client" above). If you approved only some of the requested access, use **Reconnect** in the plugin.

**Server logs:** `~/.modular-context/mcp-google/logs/server.log`. Plugin command `google-workspace:show-logs` opens this file.

## Contributing

This server ships with modularOS in `core/packages/mcp-google`. Report issues and send pull requests to [klemensgc/modular-os](https://github.com/klemensgc/modular-os) (see CONTRIBUTING.md in its root).

## License

MIT, like the rest of the repository (see `LICENSE` in the repository root). Versions released with the plugin up to 2.5.0 were MIT too.
