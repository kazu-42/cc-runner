# Execute CC-Runner Command

Execute a command for the autonomous task runner.

## Usage

```
/runner <command> [args]
```

## Commands

- `start` - Start the runner in background
- `stop` - Stop the runner gracefully
- `status` - Show runner status
- `once` - Run a single task (testing)
- `resume` - Resume from paused state
- `install` - Install as macOS launchd service
- `uninstall` - Remove launchd service
- `logs [N]` - Show last N lines of logs
- `task create <title> [workdir]` - Create a new task
- `task list` - List all tasks
- `task done <TASK-###>` - Mark task as done
- `task reopen <TASK-###>` - Reopen a completed task

## Examples

```
/runner status
/runner task create "Implement authentication" ./my-project
/runner start
/runner logs 50
```

---

!#bash
set -e
RUNNER_DIR="${RUNNER_DIR:-$HOME/.cc-runner}"
RUNNER_BIN="$RUNNER_DIR/bin/runner.sh"

if [[ ! -f "$RUNNER_BIN" ]]; then
    echo "CC-Runner is not installed. Installing..."
    curl -fsSL https://raw.githubusercontent.com/kazu-42/cc-runner/main/install.sh | bash
    source "$HOME/.zshrc" 2>/dev/null || source "$HOME/.bashrc" 2>/dev/null || true
fi

if [[ $# -eq 0 ]]; then
    "$RUNNER_BIN" help
else
    "$RUNNER_BIN" "$@"
fi
