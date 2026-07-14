# Upstream relationship & sync strategy

`steam-wire` is a **hard fork** of [`steam-vent`](https://codeberg.org/steam-vent/steam-vent).
This document records where the fork came from, why it diverged, what upstream
has changed since, and how to keep it maintainable without perpetual manual
archaeology. It is the answer to issue #5.

## TL;DR

- **Fork base:** upstream `steam-vent` **v0.5.0** — tag/commit
  [`1325a4a`](https://codeberg.org/steam-vent/steam-vent/commit/1325a4a0235a22c3604ea943b4362148afc13276)
  (2026-04-03). Recorded machine-readably in [`.upstream-base`](../.upstream-base).
- **Why syncing hurts:** the fork's defining change is a full migration of the
  protobuf layer from **rust-protobuf** (`protobuf` crate) to **prost** plus a
  bespoke pure-Rust codegen pipeline (`protox` + `prost-build`, no `protoc`).
  That touches almost every type upstream uses, so upstream commits can no
  longer be `git merge`/`cherry-pick`ed — every port needs manual proto-API
  translation.
- **Recommendation:** stop treating this as "track all of upstream". Only ~4 of
  the 30 pending upstream commits are runtime behaviour you'd actually want;
  the rest are docs or refactors that are meaningless under the prost layout.
  Keep the fork thin and structurally close to upstream's `src/`, isolate the
  prost-specific glue, and — for the one feature that motivated the fork
  (web-JWT token on login) — prefer upstreaming it so the fork can eventually
  be retired. Use [`tools/upstream-sync.sh`](../tools/upstream-sync.sh) to see
  what is pending, reproducibly.

## 1. Provenance — when and from what

Method: the fork's first commit (`024ce5b`, "bump custom steam-vent") carries
`version = "0.5.0"`, `steam-vent-proto-common = "0.5.1"`, no `core/` crate, and
a `src/` tree that still uses `src/net.rs` for `JobId`/`NetMessageHeader`.
Matching those markers plus per-file content diffs against upstream history
points unambiguously at upstream **v0.5.0**:

| Marker | Value in fork base | Upstream match |
| --- | --- | --- |
| `Cargo.toml` version | `0.5.0` | only `9d556fc..1325a4a`, 2026-04-03 |
| proto deps | `proto-common = 0.5.1`, `proto-steam = 0.5.2` | v0.5.0 era |
| `core/` crate present | no | pre-`b672bff` (rename happened 2026-06-20) |
| closest `src/*.rs` content | — | `1325a4a` (tag `v0.5.0`) |

So the fork branched from **`1325a4a` (v0.5.0, 2026-04-03)** and then diverged
hard. Everything after that on upstream `main` (up to `b0e4010`, 2026-06-28) has
**not** been merged.

## 2. The divergence — why this is a *hard* fork

The fork is not "upstream + a patch". It re-architected two things:

1. **proto backend: rust-protobuf → prost.** Concretely, every generated type
   changes shape:
   - `MessageField<T>` → `Option<T>`, `EnumOrUnknown<E>` → plain `i32`.
   - enum variants `k_EAuthSessionGuardType_None` → `KEAuthSessionGuardTypeNone`.
   - module paths `steammessages_auth_steamclient::CAuthentication_..._Request`
     → flattened re-exports at the crate root, `CAuthentication...Request`.
   - accessor calls `res.client_id()` → field access `res.client_id.unwrap_or(0)`.
2. **codegen pipeline.** Upstream uses `protoc` + rust-protobuf (`mill-scale`);
   the fork uses a custom `steam-wire-proto-build` (`protox` parses `.proto`,
   `prost-build` emits structs, then a descriptor walk emits the
   `RpcService`/`RpcMethod`/`MsgKindEnum` glue). See
   `crates/steam-wire-proto-build/src/main.rs`.

Because of (1), a one-line upstream change to any auth/session/message code
lands on a completely different set of symbols here. That is the root cause of
"жёсткие ручные обновления" (hard manual updates) — not the fork per se, but the
proto-API mismatch on every single ported hunk.

Note the crate layout also drifted: upstream split `steam-vent-common` →
`steam-vent-core` and later split connection/message traits into separate
crates (`#17`); the fork instead **folded `common` into the main crate** and
keeps `JobId`/`NetMessageHeader` in `src/net.rs`. So upstream's structural
commits are not just hard to port — they are actively *undesirable* here.

## 3. What actually motivates the fork

Grepping the tree, the fork's real value-add over v0.5.0 is small and localized:

- **Web-JWT / web access token on login.** After login, the fork calls
  `CAuthentication_AccessTokenGenerateForApp` with the refresh token and stores
  the result on the session, exposed via
  `Connection::web_access_token()` (`src/connection/mod.rs`,
  `src/connection/unauthenticated.rs:200-213`, `src/session.rs:120-121`). This
  is the "сохранение web jwt токена при логине" the issue calls out.
- **`src/jwt.rs`** — a tiny helper to read the `exp` claim and check expiry of a
  JWT. Currently `pub` but otherwise unused elsewhere in-tree.
- The prost backend itself (a deliberate ergonomics/build choice: no `protoc`,
  plain `Option<T>` fields).

Everything else is a faithful port of steam-vent v0.5.0.

## 4. Upstream commits since the fork base

30 commits landed on upstream between the fork base and `b0e4010`
(2026-06-28). Regenerate this list any time with `tools/upstream-sync.sh`.
Triaged by relevance to *this* fork:

### Port candidates (runtime behaviour worth having)

| Commit | Summary | Notes |
| --- | --- | --- |
| `1582a67` / `4270840` / `d0a5df5` (#14) | in-session Steam Guard code retry (`login_with_retry`), retry on `TwoFactorCodeMismatch` | Real UX feature. Needs proto-API translation; `TwoFactorCodeMismatch = 88` already exists in `src/eresult.rs`. |
| `cbaec0d` | add `ClientInfo` to login | Protocol enrichment (machine name / OS etc. on logon). Small, self-contained. |
| `a76139a` | cleanup refresh-token handling | Touches the same area as the fork's token feature — review for correctness before/instead of porting. |
| `6f9f06c` / `be4a0f8` / `e2e2a3b` / `896287e` | `AuthConfirmationHandler` ergonomics (dyn-compatible, handler lists, `&mut T`, tuple-`or`) | Pure Rust API niceties, mostly proto-independent. Optional. |

### Already covered independently

| Commit | Why skip |
| --- | --- |
| `84a4d75` / `858588f` (#13) | poll-loop pacing — the fork already sleeps `interval` between polls in `auth/mod.rs::poll_until_info`. |

### Skip — architecture-specific or irrelevant to prost fork

| Commit(s) | Reason |
| --- | --- |
| `3957a17`, `62f2b06`, `47fa5ae`, `08935c7` (#17) | split connection/message/`ServiceMethodRequest` into crates — opposite of this fork's "fold into main crate" layout. |
| `b672bff` | rename `steam-vent-common` → `steam-vent-core` — the fork has no such crate. |
| `c118e37` | use `protobuf` re-export — rust-protobuf-specific, N/A under prost. |
| `392e902` | re-type session/auth availability — entangled with the crate splits above. |
| `1a4e2b9` | `0.6.0` version bump. |
| `38244e6`, `8ab4978`, `7d1ad43`, `815905d` | clippy/mill-scale/test-infra/example cleanups. |
| `c329d00`, `5726394`, `abb728a`, `8f0de36`, `61c0c91`, `fe7ac54`, `4edc4d7`, `b0e4010` | docs / meta / gc only. |

Net: **~4 functional changes** matter (guard-code retry, `ClientInfo`,
refresh-token cleanup, optional handler ergonomics). Chasing the other 26 is
wasted effort.

## 5. Recommendation — how to not depend on hard manual updates

The issue asks three things: how to pull changes, how to restructure to avoid
manual pain, and whether a personal fork is even worth it. In priority order:

### 5.1 Right-size the goal

Do **not** try to stay in lockstep with upstream. This is a personal fork whose
only durable delta is a ~30-line web-token feature plus a proto-backend choice.
Track upstream *opportunistically*: run `tools/upstream-sync.sh`, port only the
handful of runtime commits that matter, and bump `reconciled_upto` in
[`.upstream-base`](../.upstream-base). That converts "archaeology" into a short,
reproducible checklist.

### 5.2 Prefer upstreaming the feature over forking (best long-term)

The web-JWT feature is small and generally useful. Two lighter alternatives to a
full hard fork:

- **Upstream it.** A `Connection::web_access_token()` accessor + a
  `generate_web_token()` call is a plausible upstream PR. If accepted, the fork
  can be **retired** entirely and you depend on `steam-vent` directly.
- **Wrapper crate, no fork.** The web token is obtainable *on top of* a normal
  connection: after login, call the `CAuthentication_AccessTokenGenerateForApp`
  service method on the live `Connection` and keep the JWT in your own struct —
  no need to fork the session type at all. If upstream exposes enough of the
  service-method surface, this feature can live in a thin downstream crate that
  depends on unmodified `steam-vent`, eliminating the maintenance burden.

Either path answers "есть ли смысл поддерживать отдельный форк" with: probably
not, if prost is not itself a hard requirement.

### 5.3 If prost *is* a requirement, minimize divergence structurally

If the prost backend must stay (build without `protoc`, nicer `Option<T>` API),
keep the fork syncable by construction:

- **Isolate the two layers.** Keep the generated prost code and the
  `steam-wire-proto-*` glue completely separate from the runtime crate. The
  runtime (`crates/steam-wire/src/*.rs`) should stay as *textually close to
  upstream's `src/*.rs` as possible* so a future upstream diff applies with only
  mechanical symbol translation.
- **Add a proto-compat shim.** The recurring pain is `MessageField`/`Option`,
  `EnumOrUnknown`/`i32`, and enum-name casing. A small adapter layer (or codegen
  that mirrors upstream's accessor methods — `res.client_id()` instead of raw
  field access) shrinks each ported hunk to near-verbatim upstream code.
- **Don't adopt upstream's crate splits.** They fight this fork's "single
  runtime crate" choice; porting them has no payoff here.
- **Record every sync.** Each time you reconcile, update `.upstream-base` and add
  a row to §4 so the next sync starts from a known point instead of a git blame.

## 6. Tooling added by this change

- [`.upstream-base`](../.upstream-base) — machine-readable fork base +
  last-reconciled commit.
- [`tools/upstream-sync.sh`](../tools/upstream-sync.sh) — clones/updates upstream
  and prints the pending commits (`--from-base`, `--stat`). Read-only; never
  touches your tree.

```console
$ tools/upstream-sync.sh
...
30 upstream commit(s) pending review (oldest first):
  84a4d75  ...  fix(auth): pace token poll loop to avoid rate-limiting
  ...
```
