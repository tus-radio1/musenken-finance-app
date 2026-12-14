# Design Document — 要件定義書 (Requirements & Macro Design)

> **Role:** Macro-level requirements and design — *what* this project builds and *why*.
> Written at `/start-project`, kept current by `/design-tracker` (also invoked from `/checkpointing`).
>
> **Document map:** Shared rules → [rules/](../rules/) ·
> Project bootstrap → [AGENTS.md](../../AGENTS.md) · State → [STATE.md](../STATE.md) ·
> Main-agent contract → [rules/orchestration.md](../rules/orchestration.md) ·
> CLI contract → [rules/cli-contract.md](../rules/cli-contract.md) ·
> Micro work progress (latest 5 checkpoints) → [PROGRESS.md](../../PROGRESS.md)

## 背景・目的 (Background & Purpose)

<!-- Why does this project exist? What problem does it solve, for whom?
     State the business/technical context and the goal in a few sentences. -->

Musenken Finance App is the club's finance application, built with Next.js and Supabase. Members submit expense and subsidy applications with receipts; the treasurer (会計) and administrators approve them and keep the per-group and club-wide ledgers, budgets, and wallet balances. Access is governed by seven role tiers (Tier 1 Admin to Tier 7 provisional members and alumni).

Sources: `README.md`, `docs/manual/project-status/features.md`, `docs/manual/business-flows/`.

## スコープ (Scope)

### In Scope

<!-- What this project explicitly delivers. -->

- Login with student number and password; password change and theme settings
- Home: the user's latest applications and current fiscal-year totals
- Expense applications: list, create, edit, delete, approve or reject, receipt upload
- Subsidy applications and subsidy management, including status changes through the `set_subsidy_status` RPC
- Ledgers: per-group ledger, club-wide ledger, wallet balances, transfers between wallets
- Member information and member management (add, edit, leave, delete, password reset)
- Budget management per fiscal year, and the automatic fiscal-year rollover (`pg_cron`)
- Audit log for the treasurer and administrators

Feature status: `docs/manual/project-status/features.md`.

### Out of Scope

<!-- What is explicitly NOT covered, to prevent scope creep. -->

- 

## 機能要件 (Functional Requirements)

<!-- What the system must do. Each requirement gets a stable ID (FR-1, FR-2, ...). -->

| ID | Requirement | Priority | Notes |
|----|-------------|----------|-------|
| FR-1 | | | |

## 非機能要件 (Non-Functional Requirements)

<!-- Quality attributes: performance, availability, security, maintainability, etc.
     Prefer measurable targets in the Metric column. -->

| Category | Requirement | Metric / Target |
|----------|-------------|-----------------|
| Performance | | |
| Availability | | |
| Security | | |
| Maintainability | | |

## アーキテクチャ (Architecture)

<!-- High-level architecture: components, data flow, boundaries.
     Add a diagram or description here. -->

### Overview

- Next.js App Router with Server Components and Server Actions (`app/`); SWR only for the sidebar. `proxy.ts` redirects unauthenticated users to `/login`.
- Supabase Postgres with Row Level Security enforces data visibility (`docs/manual/security/visibility-policy.md`); Supabase Auth and the private Storage bucket `receipts` hold sessions and receipt files.
- Schema changes are SQL migrations in `supabase/migrations/`. GitHub Actions (`.github/workflows/ci.yml`) validates pull requests and deploys migrations from `develop` to staging and from `main` to production; Vercel deploys the frontend through its Git integration.
- Monitoring: Sentry for application errors, Healthchecks.io for the weekly backup and the daily fiscal-year rollover (`docs/manual/operations/monitoring.md`).

### Agent Roles

| Agent | Role | Responsibilities |
|-------|------|------------------|
| Claude Code (main agent) | Default main agent (`.claude/STATE.md`) | User interaction, routing, integration, verification, final reply |
| general-purpose-sonnet / general-purpose-opus | Claude subagents | Routine implementation (Sonnet); research, broad analysis, difficult implementation (Opus) |
| Codex (sol / luna) | Tier 2 executor via codex_consult.py | Design, planning, review, complex implementation; Luna for bulk mechanical work |
| fable-advisor | Tier 3 escalation | Arbitration, unblocking, final review of large changes |

## 技術選定 (Tech Stack & Rationale)

<!-- Chosen technologies and why. Record alternatives considered. -->

| Area | Technology | Rationale | Alternatives Considered |
|------|------------|-----------|-------------------------|
| Framework | Next.js 16 (App Router, Server Actions), React 19, TypeScript | Source: package.json | Not recorded |
| UI | Tailwind CSS v4, Radix UI / shadcn/ui, lucide-react, sonner, recharts, next-themes | Source: package.json, components.json | Not recorded |
| Forms and validation | react-hook-form, zod | Source: package.json | Not recorded |
| Database, auth, storage | Supabase (Postgres + RLS, Auth, Storage) via @supabase/ssr | Source: package.json, supabase/ | Not recorded |
| Testing | Vitest (unit), Playwright (E2E) | Source: package.json scripts test, e2e | Not recorded |
| Hosting and CI/CD | Vercel (frontend), GitHub Actions (CI, DB deploys) | Source: README.md, .github/workflows/ci.yml | Not recorded |
| Monitoring | Sentry (@sentry/nextjs), Healthchecks.io | Source: package.json, docs/manual/operations/monitoring.md | Not recorded |

## 制約 (Constraints)

<!-- Technical, organizational, regulatory, or resource constraints. -->

- Node.js 22 and npm (`package-lock.json`); local development needs Docker for the Supabase CLI stack (`README.md`).
- Production database deploys require manual approval on the `deploy-db` job of the CI run (protected GitHub Environment).
- A new migration must sort after every migration already on the base branch; merged migrations are immutable (`scripts/ci/check-migrations.sh`).

## Key Decisions

<!-- Durable architectural/design decisions. Append-only log. -->

| Decision | Rationale | Alternatives Considered | Date |
|----------|-----------|------------------------|------|
| | | | |

## TODO / Open Questions

- [ ] 
