# agent-kit

A starter AI setup you can drop into any project and adapt as your team goes.

Most repos either have no shared agent setup or collect one-off instructions that drift out of date. This repo gives you a simple starting point for coding agents that read `AGENTS.md` and `SKILL.md`. It ships with starter project instructions, eight skills, and four read-only subagents. The installer handles Claude Code, OpenCode, and other standard agents like Codex, Antigravity, and Pi. Copy it into a project, change the rules that clash with how your team works, and add your own pieces as the codebase grows.

## What is included

### Project instructions and starter scripts

`templates/` holds starter files you can copy into a repository:

- `templates/AGENTS.md` sets default rules for git workflow, verification, scope boundaries, docs, and parallel subagents, plus a routing table that points to the installed skills. Its `Project map` and `Verification` sections start blank and tell your agent to ask on first run whether to scan the repo or have you provide those details so it can improve `AGENTS.md`.
- `templates/CLAUDE.md` contains `@AGENTS.md`, so Claude Code reads the same file instead of keeping a second copy.
- `templates/githooks/` holds starter `pre-commit` and `pre-push` hooks that block direct commits on `main`/`master`, staged secret files, newly added conflict markers or `@@...@@` placeholders, and unconfirmed pushes.
- `templates/scripts/` holds `quiet-run.sh` to keep passing build and test output to one line, and `worktree-init.sh` to create isolated git worktrees outside the repo with untracked local `.env` files symlinked.

### Skills

Each skill lives in `skills/<name>/SKILL.md`, the Agent Skills format read by Claude Code, Codex, OpenCode, Antigravity, Pi, and other compatible tools.

| Skill                 | What it does                                                                         |
| --------------------- | ------------------------------------------------------------------------------------ |
| `feature-dev`         | Runs a seven-phase workflow for new features and multi-file work                     |
| `code-explorer`       | Traces how existing features work across the codebase without editing files          |
| `code-architect`      | Writes design blueprints and implementation plans                                    |
| `code-reviewer`       | Reviews diffs or files for bugs, logic errors, and convention issues                 |
| `security-review`     | Audits pending git changes for exploitable vulnerabilities                           |
| `docs-writer`         | Writes or revises repo docs and fact-checks them against the code                    |
| `architecture-review` | Finds shallow modules, compares interface refactors, and hands off the chosen design |
| `architecture-scout`  | Scans one area of a codebase for design friction without proposing fixes             |

### Agents

`agents/` holds read-only subagent definitions for `code-explorer`, `code-architect`, `code-reviewer`, and `architecture-scout` for Claude Code and OpenCode.

`feature-dev` delegates exploration, architecture, and review to the first three. `docs-writer` uses `code-explorer` for research and fact-checking. `architecture-review` uses `architecture-scout` to find shallow modules and `code-architect` to compare interfaces, then hands the chosen design to `feature-dev` when it is installed.

The installer copies these agents alongside their skills. Without them, or in tools like Codex, Antigravity, and Pi, those workflows fall back to the host's native subagents or run in the main session.

## Getting started

1. Copy `templates/AGENTS.md` into the root of your project. Copy `templates/CLAUDE.md` too if anyone on the team uses Claude Code.
2. Optionally copy the starter git hooks and helper scripts into your project and point git at `.githooks`:

```sh
cp -R /path/to/agent-kit/templates/githooks .githooks
git config core.hooksPath .githooks
cp -R /path/to/agent-kit/templates/scripts scripts
```

3. Run `install.sh` from inside your project to copy the skills and agents into place. It asks which app to target and whether to install for the current project or for your user account:

```sh
/path/to/agent-kit/install.sh
```

Or pass flags to skip the prompts:

```sh
/path/to/agent-kit/install.sh --target all --local          # every skill, every app, in this project
/path/to/agent-kit/install.sh -t claude feature-dev         # one skill and its dependencies in this project
/path/to/agent-kit/install.sh --target all --global         # every skill, every app, for your user
/path/to/agent-kit/install.sh --help                        # all options
```

`install.sh` copies files and creates missing folders. If a destination already exists and differs from the source, the script asks before replacing it and moves the old version to `~/.skills-backup/` first. Pass `--force` to replace without asking, or `--dry-run` to preview what it would touch.

| Target     | Local skills      | Global skills       | Local agents        | Global agents                |
| ---------- | ----------------- | ------------------- | ------------------- | ---------------------------- |
| `claude`   | `.claude/skills/` | `~/.claude/skills/` | `.claude/agents/`   | `~/.claude/agents/`          |
| `opencode` | `.agents/skills/` | `~/.agents/skills/` | `.opencode/agents/` | `~/.config/opencode/agents/` |
| `other`    | `.agents/skills/` | `~/.agents/skills/` | none                | none                         |

### Other agents

Use `--target other` for tools that follow `AGENTS.md` and the Agent Skills layout, including Codex, Antigravity, and Pi. It copies skills into `.agents/skills/` for local installs or `~/.agents/skills/` for global installs without creating Claude Code or OpenCode agent files:

```sh
/path/to/agent-kit/install.sh --target other --local
```

Copy `templates/AGENTS.md` into the root of your project as well. Tool-specific notes:

- **Codex.** Reads `AGENTS.md` at the repo root and skills in `.agents/skills/` or `~/.agents/skills/`. Multi-agent workflows use Codex's native subagents.
- **Antigravity.** Reads `AGENTS.md` at the repo root and project skills in `.agents/skills/`. For a global install, put skills in `~/.agents/skills/` or `~/.gemini/config/skills/`. Workflows like `feature-dev`, `docs-writer`, and `architecture-review` use Antigravity's built-in subagents.
- **Pi.** Reads `AGENTS.md` from the repo root and project skills in `.agents/skills/` or `.pi/skills/`. For a global install, put skills in `~/.agents/skills/` or `~/.pi/agent/skills/`. You can also invoke a skill directly with `/skill:<name>`. Without a subagent extension installed, Pi runs multi-agent workflows in the main session.
- **Any other tool.** Put `templates/AGENTS.md` where the tool reads project instructions, or rename it to the filename the tool expects, and copy the skill directories into its skills folder. The files in `agents/` are optional. Without them, workflows fall back to native subagents or run in the main session.

## Adapting it for your team

`install.sh` copies files instead of symlinking them, so every repository owns its setup. Commit the installed skills, agents, and `AGENTS.md` to your project so teammates get the same defaults when they pull.

From there, adapt the setup to the repo:

- On first run, let your agent scan the codebase or give it your real folders and test commands when it asks, so it can fill in the `Project map` and `Verification` sections and improve `AGENTS.md`.
- Edit `AGENTS.md` to match your habits. Change the branch naming rules, drop rows for skills you did not install, or add a `GLOSSARY.md` for domain terms.
- Trim or rewrite any copied `SKILL.md` that gets in the way, and add your own skills in the same folder when your team hits repeating tasks.
- If your team forks this repo as a shared baseline, re-run `install.sh` after pulling updates. It skips unchanged files and asks before overwriting anything you edited locally.

## Credits

Several skills in this repo are modified versions of work by other authors:

- **[waybarrios](https://github.com/waybarrios)**, from [opencode-power-pack](https://github.com/waybarrios/opencode-power-pack): `code-architect`, `code-explorer`, `code-reviewer`, `feature-dev`, and `security-review`. The first four derive from Anthropic's [claude-plugins-official](https://github.com/anthropics/claude-plugins-official) under Apache-2.0, and `security-review` derives from Anthropic's [claude-code-security-review](https://github.com/anthropics/claude-code-security-review) under MIT.
- **[mattpocock](https://github.com/mattpocock)**, from [skills](https://github.com/mattpocock/skills): `architecture-review` and `architecture-scout`, based on `improve-codebase-architecture`.

Their licenses are in [`licenses/`](licenses/).

## License

MIT, see [`LICENSE`](LICENSE). Adapted skills keep their original licenses in [`licenses/`](licenses/).
