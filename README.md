# What This Is

Effective Claude Code setup (with support for AGY/Codex/etc as well) for experienced software engineers. 

# Installation

```sh
curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-interactive-mode/main/installer/install.sh | sh
```

## Key Principles:

1. You are in charge, not AI
2. You make all of the decisions, via active brainstorming with AI, and code doesn't change without your approval
3. Brainstormings with the AI are summarized with "Save facts that change the next action rather than the whole conversation" mindset
4. All of the decisions (requirements, design, architecture, implementation, etc.) are documented. Documentation is updated as work progresses
5. Virtually all work is carried, in parallel, by sub-agents on branches/worktrees
6. Implementation with [Herdr](https://herdr.dev) is treated as first-class citizen
7. CLAUDE Code is the focus, but AGENTS.md and other coding harnesses are also reasonably supported
