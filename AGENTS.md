# Musenken Finance App — Agent Instructions

Root instructions that every agent runtime loads automatically (Claude Code,
Codex, Antigravity, and other CLIs that read `AGENTS.md`). This file belongs
to the project; template updates never rewrite it. Template policy lives
under `.claude/` and is listed in Orchestra References.

## Project

The club's finance application, built with Next.js and Supabase. Members submit expense and subsidy applications with receipts; the treasurer (会計) and administrators approve them and keep the per-group and club-wide ledgers, budgets, and wallet balances. Frontend on Vercel; database migrations deploy through GitHub Actions. Design: `.claude/docs/DESIGN.md`; Japanese manuals: `docs/manual/`.

Layout:

- `app/` - Next.js App Router pages and Server Actions (`app/(authenticated)/` holds the signed-in screens)
- `components/` - UI components (`components/ui/` is shadcn/ui)
- `lib/` - authorization, schemas, data access, and aggregation logic
- `utils/supabase/` - Supabase client factories
- `supabase/` - local config, `migrations/`, `seed.sql`, `functions/`
- `tests/` - Vitest suite; `e2e/` - Playwright specs
- `scripts/` - CI helpers and maintenance scripts
- `docs/manual/` - Japanese manuals (specs, operations, status)

## Commands

- Install dependencies: `npm ci`
- Dev server: `npm run dev`
- Lint: `npm run lint`
- Type check: `npm run typecheck`
- Unit tests: `npm test`
- Unit tests with coverage: `npm run test:coverage`
- E2E tests: `npm run e2e`
- Production build: `npm run build`
- Start local Supabase: `npm run db:start`
- Stop local Supabase: `npm run db:stop`
- Show local Supabase endpoints and keys: `npm run db:status`
- Reapply migrations and seed locally: `npm run db:reset`
- Regenerate database types: `npm run db:types`

## Conventions

- Think and reason in English.
- Write code, identifiers, comments, commands, and technical documents in English.
- Communicate with the user in Japanese.
- Commit messages are one Japanese sentence describing the user-visible outcome, ending with the issue number, e.g. `…できるようにする（#72）`.
- Branch from `develop` as `<type>/issue-<N>-<slug>` (`feat`, `fix`, `perf`, `chore`) and open pull requests against `develop`; production releases merge `develop` into `main`.

## Agent Roles

- **Main agent**: the runtime named in `.claude/STATE.md` `## Main Agent`, in
  a user-facing session. It follows `.claude/rules/orchestration.md` and, when
  it calls another CLI, `.claude/rules/cli-contract.md`.
- **Delegated executor**: any run started through
  `.claude/skills/_shared/cli_consult.py` or `codex_consult.py`. The wrapper
  sets `ORCHESTRA_ROLE=executor` and places
  `.claude/skills/_shared/executor_contract.md` before the task; that contract
  takes precedence over main-agent routing. An executor does the delegated
  task, replies in the contract's structure, and does not delegate further:
  the wrappers refuse to run inside an executor.
- **Codex-started session**: an interactive `codex` the user started is the
  main agent. It routes with `.claude/rules/codex-main.md`, which replaces
  every route that names a Claude agent.
- Neither role runs Claude Code's built-in `/init` or creates a `CLAUDE.md`:
  it would stop Claude Code from loading this file.

## Orchestra References

| Need | Read |
|------|------|
| Main-agent operating contract | `.claude/rules/orchestration.md` |
| Calling another CLI, completion guardrails | `.claude/rules/cli-contract.md` |
| Executor contract (injected by the wrappers) | `.claude/skills/_shared/executor_contract.md` |
| Delegation policy and tiers | `.claude/rules/delegation.md`, `.claude/rules/tiers.md` |
| Shared standards | `.claude/rules/` |
| Codex as main agent, Codex model lanes | `.claude/rules/codex-main.md`, `.claude/rules/model-routing.md` |
| Japanese user-facing docs under `docs/manual/` | `.claude/rules/manual-docs.md` |
| Active main agent and working state | `.claude/STATE.md` |
| Macro requirements and design | `.claude/docs/DESIGN.md` |
| CLI plug-ins (Codex, Antigravity) | `.claude/skills/codex-system/SKILL.md`, `.claude/skills/antigravity-system/SKILL.md` |
| Registry, changing the main agent | `.claude/docs/INDEX.md`, `.claude/docs/change_main.md` |
