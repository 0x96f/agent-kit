# Project instructions

## Project map

Not populated yet. On first use in this repository, explore the top-level layout, source and test directories, and any `GLOSSARY.md` or `docs` files, then replace this paragraph with a compact map of where things live.

## Verification

Run targeted checks while iterating, and run the full checks before marking work complete. Every bug fix must include a test that fails without the fix.

Not populated yet. On first use in this repository, inspect the project configuration and scripts to find the real lint, typecheck, targeted test, and full test commands, then replace this paragraph with that list.

## Git workflow

- Never edit files or commit directly on `main` or `master`.
- Before changing files, check the current branch. If you are on `main` or `master`, ask the user for a branch name before creating or switching branches.
- Include a suggested branch name when asking. Inspect existing branches with `git branch -a` and match their naming pattern if one exists. Otherwise suggest a conventional commit style name such as `feat/short-topic`, `fix/short-topic`, `docs/short-topic`, or `refactor/short-topic`.
- Ask before committing, pushing, or opening a pull request. Never push or open a pull request without explicit approval.

## Boundaries and failure escalation

- Touch only files required for the current task. Do not delete existing tests or refactor unrelated code.
- Ask before adding a new dependency.
- If the same lint, typecheck, or test error fails twice in a row, stop editing. Print the exact error output, state the proposed fix, and wait for user confirmation.

## Docs and writing

- When behavior changes, update the matching project docs in the same change. Where docs are silent, treat the code as the reference.
- When `GLOSSARY.md` exists, use its terms in code, comments, and docs, and avoid words it marks to avoid.
- Write docs and comments in plain English and short sentences. Comments explain what the code does and why.

## Parallel subagents

- Assign each parallel subagent disjoint files or packages so two subagents never edit the same file at once.
- Finish shared type, interface, or module changes before fanning out dependent work in parallel.
- Have parallel subagents run targeted tests only. Review their combined diffs and run repo-wide checks once after all subagents finish.

## Skills

Load the matching installed skill instead of improvising the workflow. Skip any entry for a skill not installed in this project.

| Situation                                               | Skill                 | Notes                                                |
| ------------------------------------------------------- | --------------------- | ---------------------------------------------------- |
| New feature or multi-file functionality                 | `feature-dev`         | Skip for trivial one-file fixes                      |
| Multi-file build, refactor, or untrusted input handling | `lean-builds`         | Follow during implementation and run its finish gate |
| Tracing how existing code works                         | `code-explorer`       | Read-only codebase analysis                          |
| Design blueprint without full implementation flow       | `code-architect`      | Use when only a plan is requested                    |
| Diff or file review for bugs and conventions            | `code-reviewer`       | General quality review                               |
| Security audit of a diff, branch, or PR                 | `security-review`     | Exploitable vulnerabilities only, not general review |
| Creating or revising project documentation              | `docs-writer`         | Skip for tiny wording fixes                          |
| Deepening shallow modules or architecture review        | `architecture-review` | Run only when explicitly requested                   |
| Locating design friction in one area                    | `architecture-scout`  | Read-only scan without proposing interfaces          |
