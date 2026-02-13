#!/bin/bash
# Claude Code 24h Runner - Main Orchestrator
# Based on codex-autorunner architecture patterns

set -euo pipefail

# ============================================================================
# Configuration
# ============================================================================
RUNNER_DIR="${RUNNER_DIR:-$HOME/.cc-runner}"
TASK_DIR="$RUNNER_DIR/tasks"
STATE_DIR="$RUNNER_DIR/state"
LOG_DIR="$RUNNER_DIR/logs"
CONTEXT_DIR="$RUNNER_DIR/contextspace"
STATE_FILE="$STATE_DIR/runner-state.json"
WORKER_FILE="$STATE_DIR/worker.json"

# Load config if exists
if [[ -f "$RUNNER_DIR/config" ]]; then
    source "$RUNNER_DIR/config"
fi

# Circuit Breaker settings
MAX_RETRIES="${MAX_RETRIES:-5}"
BACKOFF_BASE="${BACKOFF_BASE:-2}"
BACKOFF_MAX="${BACKOFF_MAX:-60}"
CIRCUIT_BREAKER_THRESHOLD="${CIRCUIT_BREAKER_THRESHOLD:-5}"
CIRCUIT_BREAKER_TIMEOUT="${CIRCUIT_BREAKER_TIMEOUT:-300}"

# Task settings
TASK_TIMEOUT="${TASK_TIMEOUT:-600}"  # 10 minutes per task
MAX_TOTAL_TURNS="${MAX_TOTAL_TURNS:-50}"
LOOP_NO_CHANGE_THRESHOLD="${LOOP_NO_CHANGE_THRESHOLD:-2}"

# Claude settings
CLAUDE_CMD="${CLAUDE_CMD:-claude}"
CLAUDE_ARGS="${CLAUDE_ARGS:---print --dangerously-skip-permissions}"

# ============================================================================
# Logging
# ============================================================================
log() {
    local level="$1"
    local msg="$2"
    local timestamp
    timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    echo "[$timestamp] [$level] $msg" | tee -a "$LOG_DIR/runner.log"
}

info() { log "INFO" "$1"; }
warn() { log "WARN" "$1"; }
error() { log "ERROR" "$1"; }
debug() { [[ "${DEBUG:-false}" == "true" ]] && log "DEBUG" "$1"; }

# ============================================================================
# State Management
# ============================================================================
init_state() {
    mkdir -p "$STATE_DIR" "$LOG_DIR" "$TASK_DIR" "$CONTEXT_DIR"

    if [[ ! -f "$STATE_FILE" ]]; then
        cat > "$STATE_FILE" <<EOF
{
  "status": "idle",
  "current_task": null,
  "total_turns": 0,
  "circuit_breaker": {
    "failures": 0,
    "state": "closed",
    "last_failure": null,
    "opened_at": null
  },
  "stats": {
    "tasks_completed": 0,
    "tasks_failed": 0,
    "retries": 0
  },
  "last_run": null,
  "pid": null
}
EOF
        info "Initialized state file"
    fi
}

get_state() {
    if [[ -f "$STATE_FILE" ]]; then
        cat "$STATE_FILE"
    else
        echo '{}'
    fi
}

update_state() {
    local key="$1"
    local value="$2"
    local temp_file
    temp_file=$(mktemp)

    # Use Python for JSON manipulation (more reliable than jq on macOS)
    python3 << PYEOF
import json
import sys

with open("$STATE_FILE", "r") as f:
    state = json.load(f)

keys = "$key".split(".")
current = state
for k in keys[:-1]:
    if k not in current:
        current[k] = {}
    current = current[k]

try:
    current[keys[-1]] = json.loads('''$value''')
except:
    current[keys[-1]] = '''$value'''

with open("$temp_file", "w") as f:
    json.dump(state, f, indent=2)
PYEOF

    mv "$temp_file" "$STATE_FILE"
}

# ============================================================================
# Circuit Breaker
# ============================================================================
check_circuit_breaker() {
    local state
    state=$(get_state | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('circuit_breaker',{}).get('state','closed'))")

    if [[ "$state" == "open" ]]; then
        local opened_at
        opened_at=$(get_state | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('circuit_breaker',{}).get('opened_at',0))")
        local now
        now=$(date +%s)

        if (( now - opened_at > CIRCUIT_BREAKER_TIMEOUT )); then
            info "Circuit breaker entering half-open state"
            update_state "circuit_breaker.state" '"half-open"'
            return 0
        else
            local wait_time=$((CIRCUIT_BREAKER_TIMEOUT - (now - opened_at)))
            warn "Circuit breaker is OPEN. Waiting ${wait_time}s"
            return 1
        fi
    fi
    return 0
}

record_success() {
    update_state "circuit_breaker.failures" "0"
    update_state "circuit_breaker.state" '"closed"'
}

record_failure() {
    local failures
    failures=$(get_state | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('circuit_breaker',{}).get('failures',0)+1)")

    update_state "circuit_breaker.failures" "$failures"
    update_state "circuit_breaker.last_failure" "\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\""

    if (( failures >= CIRCUIT_BREAKER_THRESHOLD )); then
        error "Circuit breaker OPENED after $failures failures"
        update_state "circuit_breaker.state" '"open"'
        update_state "circuit_breaker.opened_at" "$(date +%s)"
    fi
}

# ============================================================================
# Worker Management
# ============================================================================
write_worker_metadata() {
    local task_name="$1"
    local pid="$2"

    cat > "$WORKER_FILE" <<EOF
{
  "pid": $pid,
  "task": "$task_name",
  "started_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "started_epoch": $(date +%s),
  "parent_pid": $$
}
EOF
}

clear_worker_metadata() {
    rm -f "$WORKER_FILE"
}

check_worker_alive() {
    if [[ ! -f "$WORKER_FILE" ]]; then
        return 1
    fi

    local pid
    pid=$(python3 -c "import json; print(json.load(open('$WORKER_FILE'))['pid'])")

    if kill -0 "$pid" 2>/dev/null; then
        # Verify it's actually our process (PID reuse protection)
        local expected_cmd="claude"
        local actual_cmd
        actual_cmd=$(ps -p "$pid" -o command= 2>/dev/null || echo "")

        if [[ "$actual_cmd" == *"$expected_cmd"* ]]; then
            return 0
        fi
    fi
    return 1
}

# ============================================================================
# Task Management
# ============================================================================
get_next_task() {
    local tasks
    tasks=$(find "$TASK_DIR" -name "TASK-*.md" -type f 2>/dev/null | sort)

    for task_file in $tasks; do
        if ! grep -q "^done: true" "$task_file" 2>/dev/null; then
            echo "$task_file"
            return 0
        fi
    done
    return 1
}

get_task_fingerprint() {
    local task_dir="$1"
    if [[ -d "$task_dir/.git" ]]; then
        (cd "$task_dir" && git rev-parse HEAD 2>/dev/null && git status --porcelain 2>/dev/null | head -20)
    else
        # macOS compatible: use md5 instead of md5sum
        if command -v md5sum &> /dev/null; then
            find "$task_dir" -type f \( -name "*.py" -o -name "*.ts" -o -name "*.js" \) 2>/dev/null | head -100 | xargs md5sum 2>/dev/null | md5sum
        else
            find "$task_dir" -type f \( -name "*.py" -o -name "*.ts" -o -name "*.js" \) 2>/dev/null | head -100 | xargs md5 2>/dev/null | md5
        fi
    fi
}

build_prompt() {
    local task_file="$1"
    local task_dir

    # Extract workdir from YAML frontmatter
    task_dir=$(grep "^workdir:" "$task_file" | head -1 | sed 's/workdir: *//' | tr -d '"' 2>/dev/null || echo ".")
    if [[ -z "$task_dir" ]]; then
        task_dir="."
    fi

    # Extract frontmatter
    local task_content
    task_content=$(cat "$task_file")

    # Build context
    local prompt=""
    prompt+="<CLAUDE_RUNNER_INSTRUCTIONS>
You are running as part of Claude Runner, a 24-hour autonomous task executor.
Complete the task described below. When done, the task will be marked complete.

Rules:
- Focus only on the current task
- Make incremental progress
- If blocked, clearly describe what's blocking
- Write clean, tested code
- Update relevant documentation
</CLAUDE_RUNNER_INSTRUCTIONS>

"

    # Add contextspace files
    if [[ -d "$CONTEXT_DIR" ]]; then
        for ctx_file in "$CONTEXT_DIR"/*.md; do
            if [[ -f "$ctx_file" ]]; then
                local ctx_name
                ctx_name=$(basename "$ctx_file" .md)
                local ctx_content
                ctx_content=$(head -c 4096 "$ctx_file" 2>/dev/null || echo "")
                prompt+="<CONTEXT:$ctx_name>
$ctx_content
</CONTEXT:$ctx_name>

"
            fi
        done
    fi

    # Add previous agent output if exists
    local prev_output="$STATE_DIR/last_output.md"
    if [[ -f "$prev_output" ]]; then
        local prev_content
        prev_content=$(head -c 16384 "$prev_output" 2>/dev/null || echo "")
        prompt+="<PREVIOUS_OUTPUT>
$prev_content
</PREVIOUS_OUTPUT>

"
    fi

    # Add current task
    prompt+="<CURRENT_TASK>
$task_content
</CURRENT_TASK>
"
    echo "$prompt"
}

# ============================================================================
# Task Execution
# ============================================================================
execute_task() {
    local task_file="$1"
    local task_name
    task_name=$(basename "$task_file" .md)

    info "Starting task: $task_name" >&2

    # Extract working directory from task frontmatter
    local workdir
    workdir=$(python3 -c "
import sys
with open('$task_file') as f:
    content = f.read()
    import re
    match = re.search(r'^workdir:\s*(.+)$', content, re.MULTILINE)
    print(match.group(1).strip().strip('\"') if match else '.')
" 2>/dev/null || echo ".")

    # Get git fingerprint before
    local fingerprint_before
    fingerprint_before=$(get_task_fingerprint "$workdir")

    # Build prompt
    local prompt
    prompt=$(build_prompt "$task_file")

    # Save prompt for debugging
    echo "$prompt" > "$LOG_DIR/${task_name}-prompt.md"

    # Execute Claude Code
    local exit_code=0

    cd "$workdir"
    # macOS compatible timeout using Perl
    perl -e 'alarm shift; exec @ARGV' "$TASK_TIMEOUT" $CLAUDE_CMD $CLAUDE_ARGS "$prompt" > "$LOG_DIR/${task_name}-output.md" 2>&1 || exit_code=$?
    cd - > /dev/null

    # Save output for next turn context
    cp "$LOG_DIR/${task_name}-output.md" "$STATE_DIR/last_output.md" 2>/dev/null || true

    # Get git fingerprint after
    local fingerprint_after
    fingerprint_after=$(get_task_fingerprint "$workdir")

    # Check for changes
    local has_changes="false"
    if [[ "$fingerprint_before" != "$fingerprint_after" ]]; then
        has_changes="true"
    fi

    # Return result as JSON
    cat <<EOF
{
  "exit_code": $exit_code,
  "has_changes": $has_changes,
  "output_file": "$LOG_DIR/${task_name}-output.md"
}
EOF
}

# ============================================================================
# Main Loop
# ============================================================================
run_once() {
    local task_file
    if ! task_file=$(get_next_task); then
        info "No pending tasks"
        return 0
    fi

    local task_name
    task_name=$(basename "$task_file" .md)

    # Check circuit breaker
    if ! check_circuit_breaker; then
        return 1
    fi

    # Update state
    update_state "status" '"running"'
    update_state "current_task" "\"$task_name\""
    update_state "pid" "$$"
    write_worker_metadata "$task_name" "$$"

    # Track no-change count for loop guard
    local no_change_count
    no_change_count=$(get_state | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('no_change_count',0))")

    # Execute with retry
    local retries=0
    local result
    local exit_code=1

    while (( retries < MAX_RETRIES )); do
        result=$(execute_task "$task_file")
        exit_code=$(echo "$result" | python3 -c "import sys,json; print(json.load(sys.stdin)['exit_code'])")
        local has_changes
        has_changes=$(echo "$result" | python3 -c "import sys,json; print(json.load(sys.stdin)['has_changes'])")

        if [[ "$exit_code" -eq 0 ]]; then
            record_success

            # Check loop guard
            if [[ "$has_changes" == "false" ]]; then
                ((no_change_count++))
                if (( no_change_count >= LOOP_NO_CHANGE_THRESHOLD )); then
                    warn "Loop guard triggered: no changes after $no_change_count attempts"
                    update_state "status" '"paused"'
                    update_state "pause_reason" '"loop_guard"'
                    return 2
                fi
            else
                no_change_count=0
            fi

            update_state "no_change_count" "$no_change_count"

            # Mark task as done
            if [[ "$(uname)" == "Darwin" ]]; then
                sed -i '' 's/^done: false/done: true/' "$task_file"
            else
                sed -i 's/^done: false/done: true/' "$task_file"
            fi

            # Update stats
            local completed
            completed=$(get_state | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('stats',{}).get('tasks_completed',0)+1)")
            update_state "stats.tasks_completed" "$completed"

            info "Task completed: $task_name"
            break
        fi

        ((retries++))
        update_state "stats.retries" "$(get_state | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('stats',{}).get('retries',0)+1)")"

        # Calculate backoff
        local backoff=$((BACKOFF_BASE ** retries))
        if (( backoff > BACKOFF_MAX )); then
            backoff=$BACKOFF_MAX
        fi

        # Add jitter (10%)
        local jitter=$((RANDOM % (backoff / 10 + 1)))
        backoff=$((backoff + jitter))

        warn "Task failed (exit $exit_code), retry $retries/$MAX_RETRIES in ${backoff}s"
        record_failure

        if (( retries < MAX_RETRIES )); then
            sleep "$backoff"
        fi
    done

    if [[ "$exit_code" -ne 0 ]]; then
        local failed
        failed=$(get_state | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('stats',{}).get('tasks_failed',0)+1)")
        update_state "stats.tasks_failed" "$failed"
        error "Task failed after $MAX_RETRIES retries: $task_name"
    fi

    # Update turn count
    local turns
    turns=$(get_state | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('total_turns',0)+1)")
    update_state "total_turns" "$turns"

    if (( turns >= MAX_TOTAL_TURNS )); then
        warn "Max turns reached: $turns"
        update_state "status" '"paused"'
        update_state "pause_reason" '"max_turns"'
        return 2
    fi

    # Cleanup
    clear_worker_metadata
    update_state "current_task" "null"
    update_state "status" '"idle"'
    update_state "last_run" "\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\""

    return 0
}

run_loop() {
    info "Starting Claude Runner loop"
    init_state

    # Check for existing running worker
    if check_worker_alive; then
        error "Another worker is already running"
        exit 1
    fi

    # Create stop flag path
    local stop_flag="$STATE_DIR/stop.flag"

    while true; do
        # Check stop flag
        if [[ -f "$stop_flag" ]]; then
            info "Stop flag detected, shutting down"
            rm -f "$stop_flag"
            update_state "status" '"stopped"'
            break
        fi

        # Run one iteration
        run_once
        local result=$?

        if [[ $result -eq 2 ]]; then
            warn "Runner paused"
            break
        fi

        # Small delay between tasks
        sleep 5
    done

    info "Runner stopped"
}

# ============================================================================
# CLI Commands
# ============================================================================
cmd_start() {
    if check_worker_alive; then
        echo "Runner is already running"
        exit 1
    fi

    echo "Starting Claude Runner..."
    nohup "$0" _run_loop > "$LOG_DIR/daemon.log" 2>&1 &
    local pid=$!
    echo "Started with PID: $pid"
    echo "$pid" > "$STATE_DIR/runner.pid"
}

cmd_stop() {
    local stop_flag="$STATE_DIR/stop.flag"
    date > "$stop_flag"
    echo "Stop signal sent"

    # Wait for graceful shutdown
    local count=0
    while check_worker_alive && (( count < 30 )); do
        sleep 1
        ((count++))
        echo -n "."
    done
    echo

    if check_worker_alive; then
        local pid
        pid=$(python3 -c "import json; print(json.load(open('$WORKER_FILE'))['pid'])" 2>/dev/null)
        if [[ -n "$pid" ]]; then
            echo "Force killing worker: $pid"
            kill -9 "$pid" 2>/dev/null || true
        fi
    fi

    rm -f "$STATE_DIR/runner.pid"
    echo "Stopped"
}

cmd_status() {
    echo "=== Claude Runner Status ==="
    echo

    if [[ -f "$STATE_FILE" ]]; then
        python3 - "$STATE_FILE" << 'PYEOF'
import json
import sys
from datetime import datetime

state_file = sys.argv[1]
with open(state_file) as f:
    state = json.load(f)

print(f"Status: {state.get('status', 'unknown')}")
print(f"Current Task: {state.get('current_task', 'none')}")
print(f"Total Turns: {state.get('total_turns', 0)}")

cb = state.get('circuit_breaker', {})
print(f"\nCircuit Breaker:")
print(f"  State: {cb.get('state', 'closed')}")
print(f"  Failures: {cb.get('failures', 0)}")

stats = state.get('stats', {})
print(f"\nStatistics:")
print(f"  Completed: {stats.get('tasks_completed', 0)}")
print(f"  Failed: {stats.get('tasks_failed', 0)}")
print(f"  Retries: {stats.get('retries', 0)}")

if state.get('last_run'):
    print(f"\nLast Run: {state['last_run']}")
PYEOF
    else
        echo "No state file found (runner not initialized)"
    fi

    echo
    echo "=== Pending Tasks ==="
    local count=0
    for task in $(find "$TASK_DIR" -name "TASK-*.md" -type f 2>/dev/null | sort); do
        if ! grep -q "^done: true" "$task" 2>/dev/null; then
            local title
            title=$(grep "^title:" "$task" | head -1 | sed 's/title: *//' || basename "$task")
            echo "  - $title"
            ((count++))
        fi
    done

    if [[ $count -eq 0 ]]; then
        echo "  (none)"
    fi
}

cmd_once() {
    init_state
    run_once
}

cmd_resume() {
    # Clear pause reason and resume
    update_state "status" '"idle"'
    update_state "pause_reason" "null"
    echo "Resuming runner..."
    cmd_start
}

cmd_install() {
    local plist_name="com.claude-runner.plist"
    local plist_source="$RUNNER_DIR/$plist_name"
    local plist_dest="$HOME/Library/LaunchAgents/$plist_name"

    if [[ ! -f "$plist_source" ]]; then
        echo "Error: plist not found at $plist_source"
        exit 1
    fi

    echo "Installing Claude Runner as macOS service..."

    # Update plist with correct home path
    sed "s|__HOME__|$HOME|g" "$plist_source" > "$plist_dest"

    # Load the service
    launchctl unload "$plist_dest" 2>/dev/null || true
    launchctl load "$plist_dest"

    echo
    echo "Installation complete!"
    echo
    echo "Service commands:"
    echo "  Start:   launchctl start com.claude-runner"
    echo "  Stop:    launchctl stop com.claude-runner"
    echo "  Status:  launchctl list | grep claude-runner"
    echo
    echo "Runner will auto-start on login."
}

cmd_uninstall() {
    local plist_name="com.claude-runner.plist"
    local plist_dest="$HOME/Library/LaunchAgents/$plist_name"

    echo "Uninstalling Claude Runner service..."

    # Stop if running
    cmd_stop 2>/dev/null || true

    # Unload and remove plist
    launchctl unload "$plist_dest" 2>/dev/null || true
    rm -f "$plist_dest"

    echo "Service uninstalled."
}

cmd_logs() {
    local lines="${1:-50}"
    local log_file="$LOG_DIR/runner.log"

    if [[ -f "$log_file" ]]; then
        echo "=== Last $lines lines of runner.log ==="
        tail -n "$lines" "$log_file"
    else
        echo "No log file found at $log_file"
    fi
}

cmd_task() {
    shift
    "$RUNNER_DIR/bin/task.sh" "$@"
}

# ============================================================================
# Main
# ============================================================================
case "${1:-help}" in
    start)      cmd_start ;;
    stop)       cmd_stop ;;
    status)     cmd_status ;;
    once)       cmd_once ;;
    resume)     cmd_resume ;;
    install)    cmd_install ;;
    uninstall)  cmd_uninstall ;;
    logs)       shift; cmd_logs "$@" ;;
    task)       cmd_task "$@" ;;
    _run_loop)  run_loop ;;
    *)
        cat << EOF
Claude Code 24h Runner

Usage: $(basename "$0") <command>

Commands:
  start      Start the runner in background
  stop       Stop the runner gracefully
  status     Show runner status
  once       Run a single task (for testing)
  resume     Resume from paused state
  install    Install as macOS launchd service (auto-start on boot)
  uninstall  Remove launchd service
  logs [N]   Show last N lines of logs (default: 50)
  task       Task management (see 'task help')

Task commands:
  task create <title> [workdir]  Create a new task
  task list                      List all tasks
  task done <TASK-###>           Mark task as done
  task reopen <TASK-###>         Reopen a completed task
  task show <TASK-###>           Show task details

Environment:
  RUNNER_DIR        Base directory (default: ~/.cc-runner)
  MAX_RETRIES       Max retries per task (default: 5)
  TASK_TIMEOUT      Timeout per task in seconds (default: 600)
  MAX_TOTAL_TURNS   Max turns before pause (default: 50)
  CLAUDE_CMD        Claude CLI command (default: claude)
EOF
        ;;
esac
