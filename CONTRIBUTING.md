# Maintainer Guide (source repo only — not part of the published bundle)

Development and release workflow for this skill. This file intentionally lives
outside the published artifact: the bundle should contain only the research
workflow itself.

## Test suite

```bash
./tests/run_tests.sh
```

36 assertions: end-to-end flows against mock LDR servers for both API
generations (classic Flask-era and v2 FastAPI), API style detection,
explicit `LDR_API_STYLE` override, network/input guards, and curl
config-file isolation. The mocks bind only to `127.0.0.1` on ports 5197/5198
and are killed on exit.

## Publishing to ClawHub

Publish from an ephemeral staging directory built straight from git so
nothing untracked (including this file and `tests/`) ships:

```bash
STAGE=$(mktemp -d)
git archive HEAD README.md SKILL.md LICENSE env.example references scripts | tar -x -C "$STAGE"
```

Verify, then publish. **Pin the CLI version** — `@latest` can fetch and run
changed code with your publisher credentials:

```bash
npx -y clawhub@0.28.0 publish "$STAGE" --slug local-deep-research --name "Local Deep Research" --version <x.y.z> --tags latest --dry-run --json
npx -y clawhub@0.28.0 publish "$STAGE" --slug local-deep-research --name "Local Deep Research" --version <x.y.z> --tags latest
```

Notes from past audits:

- `clawhub publish` (verified on v0.28.0) bundles every file in the source
  folder regardless of `.clawignore` — hence the `git archive` staging.
- ClawHub's scanners flag maintainer-only workflows inside the bundle
  (publishing commands, deletion helpers, unpinned `npx` usage) as risky
  behavior attributed to the skill. Keep such content in this file.
- After publishing, download the security-audit export and review it; store
  exports outside the skill tree (e.g. `../ldr-security-audits/`).

## GitHub

```bash
git push origin main
```

Ensure `.gitignore` keeps secrets and audit exports out of commits.
