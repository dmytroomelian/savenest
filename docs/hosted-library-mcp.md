# Hosted library MCP — design

Status: draft for review · Owner: Dima Omelian · Date: 2026-12-01

## 1. Summary

Add a **hosted (remote) MCP endpoint** that exposes the *saved-library* half of SaveNest to AI clients anywhere — Hermes, ChatGPT, Claude, Codex on another machine — while the *browser* half stays in the existing local adapter.

This is not a rewrite of the local MCP. It is a second surface over data Pro already syncs to the account database, with the same tool names and semantics where they overlap.

## 2. Why

Today the MCP adapter is stdio + a Unix socket on the user's Mac (`mcp.md`). It works only for an AI client running on that same Mac. Users with cloud agents (Hermes on a server, ChatGPT connectors, Claude web) have no way to reach their saved knowledge.

A hosted library MCP turns SaveNest into "your saved knowledge, available to every AI agent," which is a strong Pro differentiator and reuses the library the Pro plan already stores server-side.

## 3. Scope — what moves, what stays

Split the current ten tools by whether they need the live Mac.

| Tool | Hosted (cloud) | Local (Mac) | Note |
| --- | --- | --- | --- |
| `get_status` | ✅ (library + Pro status) | ✅ (browser availability) | Hosted reports library/Pro; local adds browser state |
| `search_links` | ✅ (saved links only) | ✅ (saved + tabs + history) | Hosted must reject `tabs`/`history` scopes |
| `get_links` | ✅ | ✅ | |
| `add_links` | ✅ | ✅ | |
| `update_links` | ✅ | ✅ | |
| `remove_links` | ✅ | ✅ | |
| `undo_change` | ✅ (latest library mutation) | ✅ | Server-side operation log |
| `open_links` | ❌ | ✅ | Requires the user's browser |
| `save_tabs` | ❌ | ✅ | Requires live tabs |
| `close_tabs` | ❌ | ✅ | Requires live tabs |

**Hosted = 7 library tools.** The three browser tools and the tab/history portions of search stay local.

### Non-goals (v1)

- No browser control from the cloud. Tabs, history, live page text, Obsidian files never leave the Mac and are not served remotely.
- No multi-Mac merge. Each Mac's library remains separate (as today); the hosted endpoint serves the account's current-library record.
- No teams/multi-user sharing.

## 4. Architecture

```
AI client (anywhere)
      │  MCP over Streamable HTTP (JSON-RPC)
      ▼
Hosted SaveNest MCP  ──reads/writes──▶  Account library DB (Postgres, AWS, existing)
 (new service)                          │
      │  authn/authz                    └─ Pro entitlement check (existing)
      ▼
  Account service (OAuth/bearer, existing session infra)
```

Reuse the existing account backend and Postgres library tables. The new piece is a stateless HTTP MCP handler plus auth middleware; no new data store in v1.

## 5. Transport

- **Streamable HTTP MCP** at `https://mcp.savenest.app/` (single endpoint): JSON-RPC over `POST`, optional SSE for server→client messages, `Mcp-Session-Id` for sessions.
- Stateless-friendly: each request carries auth; we do not depend on sticky sessions.
- Return the server's protected-resource metadata so MCP clients can discover auth.

## 6. Auth & scopes

Two client classes:

1. **OAuth 2.1 + PKCE** (MCP authorization spec) — target for third-party/cloud clients (ChatGPT connectors, Claude, Hermes). Per-client grant, user consent screen, revocation, short-lived access tokens + refresh.
2. **Account API keys** (bearer) — pragmatic fast path for CLI/agent clients that can send a header, mirroring how Senumo does it. Created in SaveNest account settings, scoped, revocable.

Scopes (least privilege, default read-only):

- `library.read` — `get_status`, `search_links`, `get_links`
- `library.write` — `add_links`, `update_links`, `remove_links`, `undo_change`
- (browser scopes are never granted to the hosted endpoint)

A new grant defaults to `library.read` only. Write scopes are opt-in per client, exactly like the local permissions model.

## 7. Data & protocol semantics

Mirror the local contract in `mcp.md` so clients behave identically:

- Search: defaults to saved links; **hosted rejects `tabs`/`history`**, page size 50 default / 100 max.
- Mutations: max 20 targets; return `completed` / `skipped` / `failed` per target.
- Optimistic concurrency: edits/removals require the record's current `revision`; stale revision → conflict the client must re-read.
- Idempotency: a repeated mutation `request_id` returns the prior result. Local scopes this to the app session; the hosted service should persist results for a short TTL (e.g. 15 min) so retries across serverless instances are safe.
- Undo: keep the latest eligible mutation per user with a token; expire on the next mutation or after N minutes.
- Records expose: title, URL, tags, collections, favorite/archive, importance, quick note, created/updated. No article body, no live page text, no Obsidian.

## 8. Permissions & entitlements

- Every call re-checks Pro entitlement server-side (reuse the existing subscription check).
- Per-client permission grants stored server-side, revocable from account settings (and from the app's "AI connections" for parity).
- New connection = read-only; write requires explicit enable, matching the local UX.
- All state-changing calls write an audit row (client, tool, target count, result) for user-visible history.

## 9. Privacy & consent changes

This is the one real posture change: library data already lives server-side for Pro, but serving it to MCP clients broadens *outbound* paths and must be explicit.

- Hosted access is **off by default**, enabled with a clear consent screen ("Allow cloud AI access to your saved library").
- Privacy policy update: add the hosted endpoint, what it exposes (library only), what it never exposes (browser, history, article text, Obsidian), retention of audit + idempotency records, and revocation behavior.
- Keep local-only selling point intact: browser data still never leaves the Mac; only the already-synced library is served.
- Reuse TLS + AWS at-rest encryption; no new store in v1 means no new retention surface beyond audit/idempotency TTLs.

## 10. Phasing

1. **Read-only hosted MCP** (`get_status`, `search_links`, `get_links`) behind bearer account keys. Smallest surface, proves transport + auth + Pro check. Unblocks Hermes/ChatGPT read use immediately.
2. **Write tools** (`add_links`, `update_links`, `remove_links`, `undo_change`) with revision + idempotency + audit.
3. **OAuth 2.1 + PKCE** and a consent/connections UI for broad clients.
4. **Optional hybrid relay** (only if demand): cloud MCP → local companion to trigger browser actions. Out of scope until validated.

## 11. Risks & open questions

- **Two code paths** — the local adapter and hosted service can drift. Mitigation: shared tool schema + contract tests; hosted is a strict subset.
- **Privacy perception** — "data stays on your Mac" becomes "browser data stays on your Mac; library is available to AI." Copy must be precise.
- **Revocation vs. already-fetched data** — same caveat as local: revoking does not recall data already returned to the client.
- **Multi-Mac** — which Mac's library does a hosted call see? Open question: serve the account's "current library" (latest synced) and document it, or expose a device selector. Recommend latest-synced in v1, labeled clearly.
- **Abuse/cost** — per-token rate limits and a per-account request budget to protect the DB.
- **Auth provider** — reuse existing account sessions or add an OAuth server; decide in phase 3.

## 12. Success criteria

- A Hermes/ChatGPT/Claude client can `search_links`/`get_links` against a real account with a bearer key in < 5 minutes of setup.
- `open_links`/`save_tabs`/`close_tabs` and any `tabs`/`history` scope are cleanly rejected by the hosted endpoint.
- Every write is revision-checked, idempotent across retries, and audited.
- Turning cloud access off immediately blocks new calls; nothing about browser data is ever served.
