#!/bin/bash
# Battery & Power Graph - Installer Dispatcher
# ─────────────────────────────────────────────
# The repo is now a monorepo:
#   plasmoid/  - KDE Plasma 6 widget
#   gnome/     - GNOME Shell extension
#
# This script keeps the original `./install.sh` flow working: it detects
# your desktop and runs the right installer. Force one with --kde / --gnome.
set -e

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"

usage() {
    echo "Usage: $0 [--kde|--gnome]"
    echo "  --kde     Install the KDE Plasma 6 widget (plasmoid/install.sh)"
    echo "  --gnome   Install the GNOME Shell extension (gnome/install.sh)"
    echo "  (no flag) Auto-detect from XDG_CURRENT_DESKTOP"
}

TARGET=""
case "${1:-}" in
    --kde)   TARGET="kde" ;;
    --gnome) TARGET="gnome" ;;
    -h|--help) usage; exit 0 ;;
    "") ;;
    *) echo "Unknown option: $1"; usage; exit 1 ;;
esac

if [ -z "$TARGET" ]; then
    case "${XDG_CURRENT_DESKTOP:-}" in
        *KDE*|*kde*)     TARGET="kde" ;;
        *GNOME*|*gnome*) TARGET="gnome" ;;
        *)
            if command -v plasmashell &>/dev/null; then
                TARGET="kde"
            elif command -v gnome-shell &>/dev/null; then
                TARGET="gnome"
            else
                echo "Could not detect KDE Plasma or GNOME."
                echo "Run with --kde or --gnome explicitly."
                exit 1
            fi
            ;;
    esac
    echo "Detected desktop: $TARGET"
    echo ""
fi

if [ "$TARGET" = "kde" ]; then
    exec bash "$REPO_DIR/plasmoid/install.sh"
else
    exec bash "$REPO_DIR/gnome/install.sh"
fi
