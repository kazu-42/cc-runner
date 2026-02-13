# CC-Runner

24-hour autonomous task runner for Claude Code. Based on [codex-autorunner](https://github.com/anthropics/codex-autorunner) architecture patterns.

## Features

- **Autonomous Execution**: Runs Claude Code tasks continuously without human intervention
- **Circuit Breaker**: Prevents infinite retry loops with automatic recovery
- **Exponential Backoff**: Smart retry strategy (2s → 4s → 8s → 16s → 30s)
- **Loop Guard**: Detects when tasks make no progress
- **State Persistence**: Survives crashes and restarts
- **macOS Service**: Auto-starts on login via launchd

## Quick Start

```bash
# Clone and install
git clone https://github.com/kazu-42/cc-runner.git
cd cc-runner
./install.sh

# Create a task
runner task create "Implement user authentication" ./my-project

# Start the runner
runner start

# Check status
runner status
```

## Installation

### One-line Install

```bash
curl -fsSL https://raw.githubusercontent.com/kazu-42/cc-runner/main/install.sh | bash
```

### Manual Install

```bash
git clone https://github.com/kazu-42/cc-runner.git ~/.cc-runner
~/.cc-runner/install.sh
```

### As Claude Code Plugin (Use `/runner` command)

Add the plugin to your Claude Code configuration:

```bash
# Clone to your plugins directory
mkdir -p ~/.claude/plugins
git clone https://github.com/kazu-42/cc-runner.git ~/.claude/plugins/cc-runner
```

Or add to your project's `.claude/plugins/` directory.

Then use from within Claude Code:
```
/runner status
/runner task create "My task" ./project
/runner start
```

### As macOS Service (Auto-start on boot)

```bash
runner install
```

## Commands

```bash
runner start       # Start runner in background
runner stop        # Stop runner gracefully
runner status      # Show runner status
runner once        # Run single task (testing)
runner resume      # Resume from paused state
runner install     # Install as macOS service
runner uninstall   # Remove macOS service
runner logs [N]    # Show last N lines of logs
runner task ...    # Task management
```

## Task Management

```bash
runner task create <title> [workdir]   # Create new task
runner task list                       # List all tasks
runner task done TASK-001              # Mark task done
runner task reopen TASK-001            # Reopen completed task
runner task show TASK-001              # Show task details
runner task edit TASK-001              # Edit in $EDITOR
runner task delete TASK-001            # Delete task
```

## Task Format

Tasks are Markdown files with YAML frontmatter:

```markdown
---
agent: claude
done: false
title: "Implement feature X"
created: "2024-01-15T10:00:00Z"
workdir: "/path/to/project"
priority: normal
---

# Task: Implement feature X

## Goal
<!-- Describe what needs to be accomplished -->

## Context
<!-- Add relevant context, files, or requirements -->

## Acceptance Criteria
- [ ] Feature works as expected
- [ ] Tests pass
```

## Architecture

Three-layer architecture (based on codex-autorunner):

```
┌─────────────────────────────────────────────────────┐
│                 OS Level (launchd)                  │
│  • KeepAlive: auto-restart on crash                │
│  • RunAtLoad: auto-start on login                  │
└─────────────────────────────────────────────────────┘
                         │
┌─────────────────────────────────────────────────────┐
│              Orchestrator (runner.sh)               │
│  • Circuit breaker (5 failures → pause)            │
│  • Exponential backoff retry                       │
│  • Loop guard (no changes → pause)                 │
│  • State persistence                               │
└─────────────────────────────────────────────────────┘
                         │
┌─────────────────────────────────────────────────────┐
│               Worker (claude --print)               │
│  • Disposable subprocess                           │
│  • Fresh instance per task                         │
│  • Timeout protection                              │
└─────────────────────────────────────────────────────┘
```

## Configuration

Edit `~/.cc-runner/config`:

```bash
# Retry settings
export MAX_RETRIES=5
export BACKOFF_BASE=2
export BACKOFF_MAX=60

# Circuit breaker
export CIRCUIT_BREAKER_THRESHOLD=5
export CIRCUIT_BREAKER_TIMEOUT=300

# Task execution
export TASK_TIMEOUT=600         # 10 minutes per task
export MAX_TOTAL_TURNS=50       # Max turns before pause
export LOOP_NO_CHANGE_THRESHOLD=2

# Claude CLI
export CLAUDE_CMD=claude
export CLAUDE_ARGS="--print --dangerously-skip-permissions"

# Debug
# export DEBUG=true
```

## Directory Structure

```
~/.cc-runner/
├── bin/
│   ├── runner.sh      # Main orchestrator
│   └── task.sh        # Task management CLI
├── tasks/             # Task queue (TASK-###.md)
├── logs/              # Log files
├── state/             # State files (JSON)
├── contextspace/      # Shared context files
├── config             # Configuration
└── com.claude-runner.plist  # launchd config
```

## Shared Context

Place Markdown files in `~/.cc-runner/contextspace/` to share context across tasks:

```bash
echo "# Project Guidelines\nUse TypeScript and strict mode." > ~/.cc-runner/contextspace/guidelines.md
```

## Requirements

- macOS or Linux
- [Claude CLI](https://docs.anthropic.com/en/docs/claude-code) installed and authenticated
- Python 3 (for JSON manipulation)
- Bash 4+

## Troubleshooting

### Runner won't start

```bash
# Check logs
runner logs 100

# Check if already running
ps aux | grep runner

# Clear stuck state
rm -f ~/.cc-runner/state/worker.json
```

### Task keeps timing out

```bash
# Increase timeout in config
export TASK_TIMEOUT=1200  # 20 minutes
```

### Circuit breaker stuck open

```bash
# Reset state
runner stop
rm ~/.cc-runner/state/runner-state.json
runner start
```

## License

MIT

## Credits

Architecture inspired by [codex-autorunner](https://github.com/anthropics/codex-autorunner).
