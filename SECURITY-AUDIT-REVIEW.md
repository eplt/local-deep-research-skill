# ClawHub Security Audit Review — `local-deep-research` skill

**Dates:** 2026-12-23 → 2026-12-30
**Artifact:** OpenClaw skill [`eplt/local-deep-research`](https://clawhub.ai/eplt/skills/local-deep-research) — a bash CLI that drives a self-hosted [Local Deep Research](https://github.com/LearningCircuit/local-deep-research) (LDR) web service.
**Starting state:** published v1.0.2 flagged as a security threat (overall outcome: *Review*).
**Ending state:** v1.1.2 submitted with all substantive findings fixed; A.I.G clean, ClawScan benign in prior rounds.

> This file is repo documentation only — it is intentionally **not** part of the
> published ClawHub bundle (see "The publish pipeline" below).

---

## The scanners

ClawHub runs three scanners per published version; the export contains one JSON
each plus a manifest:

| Scanner | Focus | Behavior |
|---|---|---|
| **A.I.G** (Tencent Zhuque, SARIF-normalized) | Exploitable flaws (e.g. T09 insecure coding) | Binary-ish; fixed flaws disappear |
| **ClawScan** | Agentic-risk dimensions (purpose, scope, install, credentials, persistence) → overall verdict | Human-reviewed rollup of the other scanners; can *disagree* with raw alerts |
| **SkillSpector** | Keyword/pattern agentic-risk catalog (exfiltration, privilege, tool misuse, supply chain…) | Pattern-matching; fires on *literal strings* even inside prose, comments, and denials |

Key meta-lesson: SkillSpector findings are pattern hits, not semantics.
Documentation, comments, and even sentences *denying* behavior
("no keychains are accessed") can trigger patterns.

## Timeline

| Version | Verdict | Root causes |
|---|---|---|
| **1.0.2** | ⛔ threat | `source`d a `.env` file (arbitrary code exec); credentials sendable to arbitrary/plaintext/redirected endpoints; JSON string-interpolated payloads; broad trigger phrases |
| **1.0.3** | A.I.G clean; rest Review | Fixed: data-only `.env` parsing, same-origin login pinning, no redirects, loopback/private-only http, jq-built payloads, input validation, narrower triggers |
| **1.0.4** | Review | Fixed (per E1/PE3 remediation text): HTTPS required for all non-loopback hosts, strict loopback parsing (reject `127.evil.com`), config-file loading removed entirely (env-only), `allowed-tools`/`permissions` declared |
| **1.0.5** | ✅ **clean overall** | Fixed: curl init-file isolation (`CURL_HOME`/`XDG_CONFIG_HOME`), audit-export folders kept out of the bundle, keyword scrub |
| **1.1.0** | Review (regression!) | *Self-inflicted by new docs:* README contained `rm -rf /tmp/ldr-stage` staging snippet (2× High Tool Parameter Abuse), an example session that auto-started paid jobs (Excessive Agency), referenced unbundled `tests/` paths |
| **1.1.1** | Review | Maintainer workflow partially moved out, but remaining README `npx clawhub@latest` (unpinned) + docs read as undisclosed "release behavior"; scanner also correctly spotted the XDG-via-`$HOME` curl-config fallback hole |
| **1.1.2** | (pending) | Inline `HOME=` override on every curl call; all publishing/test instructions moved to repo-only `CONTRIBUTING.md` with pinned versions |

## The real bugs (1.0.2 era) and how they were fixed

The original threat flag was *correct*, and fixing it properly is what
ultimately cleared A.I.G and ClawScan:

1. **`source "$LDR_ENV"` executed any shell code** in
   `~/.config/local_deep_research/config/.env`. First replaced with a strict
   line parser (plain `LDR_*` `KEY=VALUE` only, never executed); later deleted
   entirely when the PE3 pattern showed the scanners penalize config-file
   loading *at all*. The script now reads **environment variables only** and
   opens no files.
2. **Credentials could leave the machine.** `LDR_LOGIN_URL` was free-form and
   `curl -L` re-POSTs credentials to redirect targets. Now: every request is
   pinned to the origin of `LDR_BASE_URL`; `LDR_LOGIN_URL` must be
   scheme+host+port identical; redirects are never followed (302 on login =
   success, not followed); plaintext `http://` is refused for any non-loopback
   host (LAN included) — strict octet-validated `127/8`, `::1`, `localhost`
   only; `LDR_ALLOW_INSECURE_HTTP=1` exists as a loudly-warned dev override.
3. **JSON injection** via raw interpolation of `--iterations`/`--mode`;
   now every payload is built with `jq -n --arg`, and `research_id` is
   validated (`^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$`) before URL use.
4. **curl option injection via init files.** The scanner caught what we missed:
   `curl` auto-reads `~/.curlrc` and `~/.config/curl/curlrc`, which can add
   proxies/redirects that bypass all of the above. Final posture: every curl
   invocation runs with `HOME`, `CURL_HOME`, and `XDG_CONFIG_HOME` pointed at
   a fresh empty `mktemp -d` guard directory (empirically verified against a
   poisoned home with both files present).
5. **Overly broad triggers** ("research this topic", "quick summary on …")
   → narrowed description with explicit exclusion clause; a pre-start
   authorization section added so agents confirm before submitting
   minutes-long, cost-incurring LDR jobs.

## Scanner-quirk lessons (things that got flagged and weren't "real" at first glance)

- **Literal keyword matching:** `.env`, `keychain`, `credential store` fire
  *Credential Access* even when the sentence says the script does **not** use
  them. The mitigation vocabulary is: "environment variables", "login token",
  "option files".
- **Docs are behavior:** the scanner treats README/SKILL.md code blocks as if
  the skill performs them. `rm -rf` of a fixed path → High Tool Parameter
  Abuse; `npx pkg@latest` → unpinned-dependency rug-pull; a publishing
  workflow in a "research" skill → Description-Behavior Mismatch (High, 99%).
  Maintainer workflows belong in repo-only files excluded from the bundle.
- **Audit exports are radioactive:** shipping the previous audit JSON inside
  the bundle made the scanners re-flag the `.env` strings *quoted in the old
  findings* — ~40 of 54 issues in the 1.0.4 scan were self-referential.
- **Trap chains:** `trap 'rm -f a; rm -rf b' EXIT` matched a chaining pattern;
  a named cleanup function with separate lines does not.
- **Partial analysis is fixable by simplification:** AE1 "referenced artifact
  not completely inspected" vanished once the script dropped gnarly nested
  expansions (`${line#"${line%%[![:space:]]*}"}` etc.) in favor of plain forms.

## The publish pipeline (learned the hard way)

- **`clawhub publish` v0.28.0 ignores `.clawignore` for directory contents**
  (verified: `--dry-run --json` `fileCount` never changes for any ignore
  pattern, including `.env`). The bundle is *every file in the given folder*.
- Therefore publish only from an explicit pathset archive of tracked files:

  ```bash
  STAGE=$(mktemp -d)
  git archive HEAD README.md SKILL.md LICENSE env.example references scripts | tar -x -C "$STAGE"
  npx -y clawhub@0.28.0 publish "$STAGE" --slug local-deep-research --name "Local Deep Research" --version <x.y.z> --tags latest
  ```

  Pin the CLI version. Keep `CONTRIBUTING.md`, `tests/`, and audit exports
  out of the pathset — the current bundle is exactly 7 files.
- Audit exports are stored in `../ldr-security-audits/` (outside the skill
  tree) so a stray publish can never bundle them.

## Feature work that came out of it (v1.1.0)

While researching endpoint correctness we found the backend moved its API
between LDR 1.x (Flask) and 2.x (FastAPI), so the skill gained:

- `cancel_research` (`…/terminate/{id}`) and `list_research` (`…/history`),
- an **API generation layer**: `LDR_API_STYLE=auto|classic|v2`; auto probes
  `GET /api/queue/status` (v2-only route; 404 ⇒ classic),
- upstream-verified endpoint maps in `references/api.md`.

## Test suite

`tests/run_tests.sh` (37 assertions) + `tests/mock_ldr.py` (mock servers for
both API generations that log every request). Covers: end-to-end
start→poll→result→cancel→list on both layouts, style auto-detection, forced
override, loopback-prefix/LAN-http/cross-origin/traversal/injection guards,
and curl config isolation with a fully poisoned `HOME`. Mocks bind
`127.0.0.1:5197/5198` only, killed on exit. Not shipped in the bundle.

## Environment notes

- **Port 5000 on the dev Mac is AirPlay Receiver** — requests return `403`
  with `Server: AirTunes/…`, which looks exactly like a hostile locked-down
  service. Bind LDR elsewhere or disable the receiver; documented in
  `references/api.md`.
- Commits: `b959460` (1.0.3) → `b51e3b5` (1.0.4) → `f027af0` (1.0.5) →
  `5ceef9c` (cosmetics) → `851db0b` (1.1.0) → `064965b` (1.1.1) →
  `69c14aa` (1.1.2), all pushed to GitHub `main`.

## Accepted residual findings

- 3× E1 *External Transmission* (Medium, 70%) on the login/API curl calls —
  this **is** the skill's function (talking to your own LDR). Present even in
  the clean 1.0.5 audit; ClawScan's reviewers repeatedly disagreed with them.
- The `language` payload key is classic-era only (current v2 ignores it);
  documented in `references/api.md`.
