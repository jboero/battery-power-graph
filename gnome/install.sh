#!/bin/bash
# Battery & Power Graph - GNOME Shell Extension Installer
# ────────────────────────────────────────────────────────
set -e

UUID="battery-power-graph@boeroboy.gmail.com"
SRC_DIR="$(cd "$(dirname "$0")" && pwd)/$UUID"
DEST="$HOME/.local/share/gnome-shell/extensions/$UUID"

echo "╔══════════════════════════════════════════════╗"
echo "║  Battery & Power Graph - GNOME Extension     ║"
echo "╚══════════════════════════════════════════════╝"
echo ""

# Check for GNOME Shell 45+
if command -v gnome-shell &>/dev/null; then
    GNOME_VERSION=$(timeout 5 gnome-shell --version | grep -oE '[0-9]+' | head -1)
    echo "✓ Detected: GNOME Shell $GNOME_VERSION"
    if [ "$GNOME_VERSION" -lt 45 ] 2>/dev/null; then
        echo "⚠ This extension requires GNOME Shell 45 or later."
        exit 1
    fi
else
    echo "⚠ gnome-shell not found."
fi

# Check for battery
for d in /sys/class/power_supply/BAT*; do
    if [ -d "$d" ]; then
        echo "✓ Battery found: $(basename $d)"
        [ -f "$d/capacity" ] && echo "  Charge: $(cat $d/capacity)%"
        [ -f "$d/status" ] && echo "  Status: $(cat $d/status)"
        break
    fi
done
echo ""

# Install / upgrade
echo "Installing to $DEST..."
rm -rf "$DEST"
mkdir -p "$DEST"
cp -r "$SRC_DIR"/* "$DEST/"

# Compile the GSettings schema
if command -v glib-compile-schemas &>/dev/null; then
    glib-compile-schemas "$DEST/schemas/"
    echo "✓ Compiled settings schema"
else
    echo "⚠ glib-compile-schemas not found — settings may not work."
fi
echo "✓ Installed successfully"
echo ""

echo "══════════════════════════════════════════════════"
if [ "${XDG_SESSION_TYPE:-}" = "wayland" ]; then
    echo "  Log out and back in, then enable with:"
else
    echo "  Restart GNOME Shell (Alt+F2, 'r') or log out"
    echo "  and back in, then enable with:"
fi
echo ""
echo "  gnome-extensions enable $UUID"
echo ""
echo "  Uninstall:"
echo "  gnome-extensions uninstall $UUID"
echo "══════════════════════════════════════════════════"

# Try to enable right away in case the shell already knows about it
if command -v gnome-extensions &>/dev/null; then
    gnome-extensions enable "$UUID" 2>/dev/null &&
        echo "✓ Extension enabled" ||
        echo "(Enable will succeed after the shell reloads.)"
fi
