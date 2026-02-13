#!/bin/bash
# CC-Runner Uninstaller

set -e

INSTALL_DIR="${INSTALL_DIR:-$HOME/.cc-runner}"

echo "This will remove CC-Runner from $INSTALL_DIR"
read -p "Are you sure? (y/N) " -n 1 -r
echo

if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    echo "Aborted"
    exit 1
fi

# Stop service if running
if command -v runner &> /dev/null; then
    runner stop 2>/dev/null || true
    runner uninstall 2>/dev/null || true
fi

# Remove files
rm -rf "$INSTALL_DIR"

# Remove from RC file
for rc in "$HOME/.zshrc" "$HOME/.bashrc" "$HOME/.profile"; do
    if [[ -f "$rc" ]]; then
        # Remove CC-Runner section
        if grep -q "# CC-Runner" "$rc"; then
            # Create temp file without CC-Runner lines
            grep -v "# CC-Runner" "$rc" | grep -v "RUNNER_DIR=" | grep -v "alias runner=" > "${rc}.tmp"
            # Also remove empty PATH addition
            grep -v "export PATH=.*cc-runner" "${rc}.tmp" > "${rc}.tmp2" 2>/dev/null || cp "${rc}.tmp" "${rc}.tmp2"
            mv "${rc}.tmp2" "$rc"
            rm -f "${rc}.tmp"
        fi
    fi
done

# Remove symlink
rm -f /usr/local/bin/runner 2>/dev/null || true

echo "CC-Runner has been uninstalled"
echo "You may want to restart your shell or run: source ~/.zshrc"
