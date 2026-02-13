#!/bin/bash
# CC-Runner Installer
# Installs the runner to ~/.cc-runner and sets up PATH

set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

info() { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
error() { echo -e "${RED}[ERROR]${NC} $1"; exit 1; }

# Determine install directory
INSTALL_DIR="${INSTALL_DIR:-$HOME/.cc-runner}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

info "Installing CC-Runner to $INSTALL_DIR"

# Check dependencies
info "Checking dependencies..."

if ! command -v claude &> /dev/null; then
    warn "Claude CLI not found. Please install it first:"
    echo "  npm install -g @anthropic-ai/claude-code"
    echo "  Then run: claude login"
fi

if ! command -v python3 &> /dev/null; then
    error "Python 3 is required but not found"
fi

# Create directories
info "Creating directory structure..."
mkdir -p "$INSTALL_DIR"/{bin,tasks,logs,state,contextspace}

# Copy files
info "Copying files..."

# Copy scripts
cp "$SCRIPT_DIR/bin/runner.sh" "$INSTALL_DIR/bin/"
cp "$SCRIPT_DIR/bin/task.sh" "$INSTALL_DIR/bin/"
chmod +x "$INSTALL_DIR/bin/runner.sh"
chmod +x "$INSTALL_DIR/bin/task.sh"

# Copy config (don't overwrite existing)
if [[ ! -f "$INSTALL_DIR/config" ]]; then
    cp "$SCRIPT_DIR/config.example" "$INSTALL_DIR/config"
    info "Created default config"
else
    warn "Config already exists, skipping"
fi

# Copy plist template
cp "$SCRIPT_DIR/com.claude-runner.plist" "$INSTALL_DIR/"

# Create state file if needed
if [[ ! -f "$INSTALL_DIR/state/runner-state.json" ]]; then
    cat > "$INSTALL_DIR/state/runner-state.json" << 'EOF'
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
fi

# Add to PATH
info "Setting up PATH..."

# Detect shell
SHELL_NAME=$(basename "$SHELL")
case "$SHELL_NAME" in
    zsh) RC_FILE="$HOME/.zshrc" ;;
    bash) RC_FILE="$HOME/.bashrc" ;;
    *) RC_FILE="$HOME/.profile" ;;
esac

# Check if already in PATH
if [[ ":$PATH:" != *":$INSTALL_DIR/bin:"* ]]; then
    echo "" >> "$RC_FILE"
    echo "# CC-Runner" >> "$RC_FILE"
    echo "export PATH=\"\$PATH:$INSTALL_DIR/bin\"" >> "$RC_FILE"
    echo "export RUNNER_DIR=\"$INSTALL_DIR\"" >> "$RC_FILE"
    info "Added to PATH in $RC_FILE"
else
    info "Already in PATH"
fi

# Create convenience symlink
if [[ ! -L "/usr/local/bin/runner" ]] && [[ -w "/usr/local/bin" ]]; then
    ln -sf "$INSTALL_DIR/bin/runner.sh" /usr/local/bin/runner 2>/dev/null || true
fi

# Create convenience alias
ALIAS_CMD="alias runner='$INSTALL_DIR/bin/runner.sh'"
if ! grep -q "alias runner=" "$RC_FILE" 2>/dev/null; then
    echo "$ALIAS_CMD" >> "$RC_FILE"
fi

echo ""
info "================================"
info "Installation complete!"
info "================================"
echo ""
echo "To get started:"
echo ""
echo "  source $RC_FILE"
echo "  runner status"
echo ""
echo "Create your first task:"
echo ""
echo "  runner task create \"My first task\" ./my-project"
echo "  runner start"
echo ""
echo "To install as macOS service (auto-start on login):"
echo ""
echo "  runner install"
echo ""
