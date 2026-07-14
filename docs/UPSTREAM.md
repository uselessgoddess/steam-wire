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
- **Scope decision (from #5 review):** the fork **keeps prost** and **keeps the
  web-JWT feature**; no other divergence is planned. So the fork stays, and the
  job is to make syncing cheap — not to eliminate the fork.
- **Recommendation:** stop treating this as "track all of upstream". Only ~4 of
  the 30 pending upstream commits are runtime behaviour worth having; the rest
  are docs or crate-split refactors that fight this fork's layout. Sync
  *opportunistically* in small, reviewed batches (§5), keep the runtime crate
  textually close to upstream's `src/` so ports stay mechanical, and record each
  batch in `.upstream-base` + §4.
- **Reconciled through:** `d0a5df5` — the auth robustness batch (poll pacing +
  guard-code retry) is ported. See §4 for what remains and why.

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

### Ported — batch 1, auth robustness (reconciled through `d0a5df5`)

| Commit | Summary | Notes |
| --- | --- | --- |
| `84a4d75` / `858588f` (#13) | pace the token poll loop | **Was a real bug here.** `poll_until_info` only sleeps while *no* status field is set; once `had_remote_interaction` goes sticky, `wait_for_tokens` re-looped at network round-trip rate. Ported into `wait_for_tokens`. |
| `1582a67` / `4270840` / `d0a5df5` (#14) | in-session Steam Guard code retry, retry on `TwoFactorCodeMismatch` | Ported as `auth::perform_confirmation` + a retry loop in `login`. Required `AuthConfirmationHandler::handle_confirmation` to take `&mut self`, and adds `SteamGuardToken::new`. |

### Deferred — worth having, not yet ported

| Commit | Summary | Why deferred |
| --- | --- | --- |
| `cbaec0d` | add `ClientInfo` to login | Self-contained protocol enrichment, but pulls a new dependency and restructures `login`'s signature. Port as its own batch. |
| `a76139a` | cleanup refresh-token handling | **Collides with the fork's web-JWT `access()` path** — upstream drops the `access_token` argument from `session::login` that this fork relies on. Needs a deliberate merge, not a port. |
| `896287e` / `6f9f06c` / `be4a0f8` / `e2e2a3b` | `AuthConfirmationHandler` ergonomics (tuple instead of `or`, dyn-compatible, `&mut T`) | Pure API niceties, and `896287e` is a **breaking** change (removes `or`). The `&mut self` half — the part the retry actually needs — is already ported. |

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

Net: **~4 functional changes** matter. Two are now ported; two are deferred with
reasons above. Chasing the other 26 is wasted effort.

## 5. The sync process

Scope is settled: **prost stays, the web-JWT feature stays, nothing else is
planned.** So the fork is permanent, and the goal is to make each sync a short,
reviewed, repeatable chore instead of archaeology. (The earlier "upstream the
feature / wrapper crate so the fork can be retired" idea is moot under that
decision, and is dropped.)

### 5.1 The playbook

Run this whenever you want to pull upstream work — expect batches, not a
big-bang merge:

1. **List what's pending.** `tools/upstream-sync.sh` prints every upstream
   commit after `reconciled_upto`, oldest first. `--stat` shows the churn.
2. **Triage into three buckets:** *port* (runtime behaviour), *skip forever*
   (docs, crate splits, rust-protobuf-specific), *defer* (wanted, but collides
   with the fork's delta). Add rows to §4 as you go — the table is the log.
3. **Port one coherent batch at a time**, stopping at a commit boundary. Pick a
   boundary *before* upstream restructures the area (e.g. this batch stopped at
   `d0a5df5`, just before `cbaec0d`/`a76139a` rework `login`).
4. **Translate mechanically** using the §2 symbol map. Read upstream's *final*
   shape of the code, but port the shape at your chosen boundary.
5. **Verify:** `cargo build --workspace --locked --all-targets`, `cargo clippy
   --workspace --all-targets`, `cargo test --workspace`.
6. **Record:** bump `reconciled_upto` in [`.upstream-base`](../.upstream-base) to
   the batch boundary and commit with the upstream hashes in the message, so
   `git log --grep=<hash>` answers "did we ever port this?".

`reconciled_upto` means *everything up to here is ported or consciously
skipped*. Deferred commits are tracked in §4 rather than by moving the pointer
past them — so the pointer never lies.

### 5.2 Keep divergence structurally minimal

The prost backend is staying (build without `protoc`, nicer `Option<T>` API), so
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

### 5.3 What would make the *next* sync cheaper

Ranked by payoff per effort, if the manual translation still grates:

1. **Accessor shim (highest payoff).** Most ported hunks differ only by
   `res.client_id()` vs `res.client_id.unwrap_or(0)` and
   `EnumOrUnknown::new(x)` vs `x as i32`. Emitting upstream-shaped accessors
   from `steam-wire-proto-build` would make many upstream hunks apply
   near-verbatim. This is the single biggest lever.
2. **Keep `crates/steam-wire/src/` file-for-file with upstream's `src/`.** It
   already is; preserving that is free and makes `git diff` against an upstream
   checkout directly readable.
3. **Don't chase upstream's crate splits.** They fight this fork's layout and
   buy nothing here.

## 6. Tooling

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
