#!/bin/bash
# Claude Runner Task Management CLI

set -euo pipefail

RUNNER_DIR="${RUNNER_DIR:-$HOME/.cc-runner}"
TASK_DIR="$RUNNER_DIR/tasks"

# Ensure task directory exists
mkdir -p "$TASK_DIR"

# Get next task number
get_next_number() {
    local max=0
    shopt -s nullglob
    for f in "$TASK_DIR"/TASK-*.md; do
        if [[ -f "$f" ]]; then
            local num
            num=$(basename "$f" .md | sed 's/TASK-0*//')
            if (( num > max )); then
                max=$num
            fi
        fi
    done
    shopt -u nullglob
    printf "%03d" $((max + 1))
}

# Create a new task
cmd_create() {
    local title="${1:-}"
    local workdir="${2:-.}"

    if [[ -z "$title" ]]; then
        echo "Usage: $(basename "$0") create <title> [workdir]"
        exit 1
    fi

    # Resolve workdir to absolute path
    workdir=$(cd "$workdir" && pwd)

    local num
    num=$(get_next_number)
    local task_file="$TASK_DIR/TASK-$num.md"

    cat > "$task_file" <<EOF
---
agent: claude
done: false
title: "$title"
created: "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
workdir: "$workdir"
priority: normal
---

# Task: $title

## Goal
<!-- Describe what needs to be accomplished -->

## Context
<!-- Add any relevant context, files, or requirements -->

## Acceptance Criteria
<!-- List the conditions for task completion -->
- [ ]
EOF

    echo "Created: $task_file"
    echo "$task_file"
}

# List all tasks
cmd_list() {
    echo "=== Claude Runner Tasks ==="
    echo

    local pending=0
    local done=0

    for task in $(find "$TASK_DIR" -name "TASK-*.md" -type f 2>/dev/null | sort); do
        local name
        name=$(basename "$task" .md)
        local title
        title=$(grep "^title:" "$task" | head -1 | sed 's/title: *//' 2>/dev/null || echo "Untitled")
        local status
        if grep -q "^done: true" "$task" 2>/dev/null; then
            status="[DONE]"
            ((done++)) || true
        else
            status="[PENDING]"
            ((pending++)) || true
        fi
        echo "  $status $name: $title"
    done

    echo
    echo "Pending: $pending, Done: $done"
}

# Mark task as done
cmd_done() {
    local task_id="${1:-}"

    if [[ -z "$task_id" ]]; then
        echo "Usage: $(basename "$0") done <TASK-###>"
        exit 1
    fi

    local task_file="$TASK_DIR/${task_id}.md"
    if [[ ! -f "$task_file" ]]; then
        task_file="$TASK_DIR/TASK-${task_id}.md"
    fi

    if [[ ! -f "$task_file" ]]; then
        echo "Task not found: $task_id"
        exit 1
    fi

    if [[ "$(uname)" == "Darwin" ]]; then
        sed -i '' 's/^done: false/done: true/' "$task_file"
    else
        sed -i 's/^done: false/done: true/' "$task_file"
    fi

    echo "Marked as done: $task_file"
}

# Reopen a task
cmd_reopen() {
    local task_id="${1:-}"

    if [[ -z "$task_id" ]]; then
        echo "Usage: $(basename "$0") reopen <TASK-###>"
        exit 1
    fi

    local task_file="$TASK_DIR/${task_id}.md"
    if [[ ! -f "$task_file" ]]; then
        task_file="$TASK_DIR/TASK-${task_id}.md"
    fi

    if [[ ! -f "$task_file" ]]; then
        echo "Task not found: $task_id"
        exit 1
    fi

    if [[ "$(uname)" == "Darwin" ]]; then
        sed -i '' 's/^done: true/done: false/' "$task_file"
    else
        sed -i 's/^done: true/done: false/' "$task_file"
    fi

    echo "Reopened: $task_file"
}

# Delete a task
cmd_delete() {
    local task_id="${1:-}"

    if [[ -z "$task_id" ]]; then
        echo "Usage: $(basename "$0") delete <TASK-###>"
        exit 1
    fi

    local task_file="$TASK_DIR/${task_id}.md"
    if [[ ! -f "$task_file" ]]; then
        task_file="$TASK_DIR/TASK-${task_id}.md"
    fi

    if [[ ! -f "$task_file" ]]; then
        echo "Task not found: $task_id"
        exit 1
    fi

    rm "$task_file"
    echo "Deleted: $task_file"
}

# Edit a task
cmd_edit() {
    local task_id="${1:-}"

    if [[ -z "$task_id" ]]; then
        echo "Usage: $(basename "$0") edit <TASK-###>"
        exit 1
    fi

    local task_file="$TASK_DIR/${task_id}.md"
    if [[ ! -f "$task_file" ]]; then
        task_file="$TASK_DIR/TASK-${task_id}.md"
    fi

    if [[ ! -f "$task_file" ]]; then
        echo "Task not found: $task_id"
        exit 1
    fi

    ${EDITOR:-vim} "$task_file"
}

# Show task details
cmd_show() {
    local task_id="${1:-}"

    if [[ -z "$task_id" ]]; then
        echo "Usage: $(basename "$0") show <TASK-###>"
        exit 1
    fi

    local task_file="$TASK_DIR/${task_id}.md"
    if [[ ! -f "$task_file" ]]; then
        task_file="$TASK_DIR/TASK-${task_id}.md"
    fi

    if [[ ! -f "$task_file" ]]; then
        echo "Task not found: $task_id"
        exit 1
    fi

    cat "$task_file"
}

# Main
case "${1:-help}" in
    create) shift; cmd_create "$@" ;;
    list|ls) cmd_list ;;
    done) shift; cmd_done "$@" ;;
    reopen) shift; cmd_reopen "$@" ;;
    delete|rm) shift; cmd_delete "$@" ;;
    edit) shift; cmd_edit "$@" ;;
    show) shift; cmd_show "$@" ;;
    *)
        cat << EOF
Claude Runner Task Management

Usage: $(basename "$0") <command> [args]

Commands:
  create <title> [workdir]  Create a new task
  list, ls                  List all tasks
  done <TASK-###>           Mark task as done
  reopen <TASK-###>         Reopen a completed task
  delete, rm <TASK-###>     Delete a task
  edit <TASK-###>           Edit a task in \$EDITOR
  show <TASK-###>           Show task details

Examples:
  $(basename "$0") create "Implement authentication" ./my-project
  $(basename "$0") list
  $(basename "$0") done TASK-001
EOF
        ;;
esac
