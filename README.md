# Battery & Power Graph

A real-time battery level, power consumption, and temperature graphing widget for **KDE Plasma 6** and **GNOME Shell 45+**.

By John Boero and Claude Opus v4.6

Vibe coded - WARNING use at your own risk.

![Plasma 6.0+](https://img.shields.io/badge/Plasma-6.0%2B-blue)
![GNOME 45+](https://img.shields.io/badge/GNOME-45%2B-4a86cf)
![License: MPL-2.0](https://img.shields.io/badge/License-MPL--2.0-brightgreen)
![QML](https://img.shields.io/badge/Built%20with-QML-orange)
![GJS](https://img.shields.io/badge/Built%20with-GJS-green)

## Overview

Battery & Power Graph fills a gap in the default desktop: there's no built-in way to graph your battery percentage, power draw, or battery temperature over time. This widget gives you rolling history graphs with a theme-aware UI that adapts to your desktop color scheme.

It reads directly from the Linux kernel's `sysfs` interface — no external daemons, no `upower` dependency, no polling services. Just raw data from `/sys/class/power_supply/`.

This repository is a monorepo with two native implementations sharing the same data model:

| Directory | Desktop | Technology |
|-----------|---------|------------|
| [`plasmoid/`](plasmoid/) | KDE Plasma 6.0+ | QML plasmoid |
| [`gnome/`](gnome/) | GNOME Shell 45+ | GJS extension |

## Features

- **Triple graph modes** — Battery %, Power (Watts), and Temperature (°C)
- **Configurable history** — default 10-minute window at 1-second resolution, adjustable up to 24 hours
- **Auto-scaling axes** — power and temperature scales adapt to your hardware
- **Battery health indicator** — compares design capacity vs. current full capacity
- **Temperature monitoring** — reads from sysfs BAT temp or thermal zone fallback
- **Power profile switching** — integrated power-profiles-daemon controls (Saver/Balanced/Performance)
- **TuneD profile switching** — optional tuned-adm profile selector when TuneD is present
- **System power (RAPL)** — optional whole-platform (PSYS) or CPU-package watts overlay on the power graph
- **Charging-aware graph** — power line colored green while charging, blue while discharging
- **No-battery support** — desktops show the power profile glyph and system watts instead of an empty battery
- **Smart time estimates** — time-to-empty and time-to-full calculations
- **Cycle count display** — battery wear tracking
- **Panel/tray integration** — custom battery icon with charge level and charging indication
- **Theme-aware colors** — Kirigami semantic colors on Plasma, shell theme colors on GNOME
- **Zero dependencies** — reads directly from sysfs
- **Configurable** — refresh interval, history duration, percentage display, and power profile visibility

## Data Sources

| Path | Data |
|------|------|
| `/sys/class/power_supply/BAT*/capacity` | Battery percentage |
| `/sys/class/power_supply/BAT*/power_now` | Instantaneous power draw (µW) |
| `/sys/class/power_supply/BAT*/voltage_now` | Battery voltage (µV) |
| `/sys/class/power_supply/BAT*/current_now` | Battery current (µA) |
| `/sys/class/power_supply/BAT*/status` | Charging/Discharging/Full |
| `/sys/class/power_supply/BAT*/temp` | Battery temperature (tenths of °C) |
| `/sys/class/power_supply/BAT*/energy_full_design` | Design capacity |
| `/sys/class/power_supply/BAT*/energy_full` | Current full capacity |
| `/sys/class/power_supply/BAT*/cycle_count` | Charge cycle count |
| `/sys/class/power_supply/AC*/online` | AC adapter status |
| `/sys/class/thermal/thermal_zone*/temp` | Thermal zone fallback for temperature |
| `/sys/class/powercap/intel-rapl:*/energy_uj` | RAPL system/package energy counters (optional; root-locked on modern kernels) |
| UPower D-Bus (`org.freedesktop.UPower`, `ups_*` devices) | USB UPS fallback when there is no `BAT*` in sysfs |

If `power_now` is unavailable, watts are calculated from `voltage_now × current_now`.

USB HID UPSes (e.g. APC Smart-UPS) are driven by `upowerd` and never appear in `/sys/class/power_supply`. When no `BAT*` exists, the widget reads the first `ups_*` device from UPower instead: charge %, charging/on-battery state, and runtime while on battery. Most UPSes don't report power draw, temperature, or capacity, so those show N/A.

## Installation

### Quick install (auto-detects your desktop)

```bash
./install.sh          # detects KDE or GNOME
./install.sh --kde    # force the Plasma widget
./install.sh --gnome  # force the GNOME extension
```

### KDE Plasma — from .plasmoid file

```bash
kpackagetool6 -t Plasma/Applet --install battery-power-graph.plasmoid
```

### KDE Plasma — from source

```bash
./plasmoid/install.sh
```

Then right-click your desktop → **Add Widgets** → search **"Battery & Power Graph"**.

### GNOME Shell — from source

```bash
./gnome/install.sh
```

Then log out and back in (Wayland) or restart the shell with Alt+F2, `r` (X11), and enable:

```bash
gnome-extensions enable battery-power-graph@boeroboy.gmail.com
```

The indicator appears in the top bar; click it for the graphs:

![GNOME Shell extension](gnome/screenshot.png)

Configure via **Extensions** app or:

```bash
gnome-extensions prefs battery-power-graph@boeroboy.gmail.com
```

### System Tray Replacement (KDE)

The widget declares itself as a battery provider. To replace the stock battery icon:

1. Right-click the stock battery icon in your system tray
2. Select **"Show Alternatives..."**
3. Choose **"Battery & Power Graph"**

You may need to run `plasmashell --replace &` after first install for the alternatives menu to populate.

## Configuration

KDE: right-click the widget → **Configure...** · GNOME: **Extensions** app → gear icon

| Setting | Default | Range | Description |
|---------|---------|-------|-------------|
| Refresh interval | 1 second | 1–300 seconds | How often to poll sysfs |
| History duration | 10 minutes | 5–1440 minutes | Rolling window for graphs |
| Battery percentage | Hidden (KDE) / After icon (GNOME) | Hidden / After icon / Inside icon | Where to display the percentage in the panel |
| Power profile controls | On | On/Off | Show power profile switcher |
| System power source | None | PSYS/Package/None | RAPL system watts overlay |

### Battery Percentage Display Options / 电池百分比显示选项

The widget supports three modes for displaying battery percentage in the system tray icon:
小部件支持三种在系统托盘图标中显示电池百分比的模式：

- **Hidden** (default) - No percentage shown; hover tooltip displays exact value  
  **隐藏**（默认）- 不显示百分比；悬停工具提示显示精确值
- **After battery icon** - Shows "XX%" text label to the right of the battery icon, dynamically expanding the icon width  
  **电池图标后面** - 在电池图标右侧显示 "XX%" 文本标签，动态扩展图标宽度
- **Inside battery icon** - Overlays percentage number centered on the battery body (KDE standard style)  
  **电池图标内部** - 将百分比数字覆盖显示在电池主体中心（KDE 标准样式）

The battery icon itself maintains its fixed dimensions regardless of the display mode. When showing percentage after the icon, the overall component width expands dynamically while keeping the battery size constant.
无论显示模式如何，电池图标本身都保持固定尺寸。当在图标后显示百分比时，整个组件的宽度会动态扩展，同时保持电池大小不变.

## Uninstall

KDE Plasma:

```bash
kpackagetool6 -t Plasma/Applet --remove org.kde.plasma.batterymonitor-custom
```

GNOME Shell:

```bash
gnome-extensions uninstall battery-power-graph@boeroboy.gmail.com
```

## Compatibility

- **KDE Plasma 6.0+** (tested on 6.6.1)
- **GNOME Shell 45–50** (ES module extensions; tested on 50.3)
- **Linux kernel 4.x+** (requires sysfs power_supply interface)
- **power-profiles-daemon** (optional, for profile switching)
- **TuneD** (optional, for tuned profile switching)

## Troubleshooting

**Widget shows "N/A"**: Check that `/sys/class/power_supply/BAT0/capacity` exists and is readable.

**Power shows 0W**: Some laptops don't expose `power_now`. The widget falls back to `voltage_now × current_now`. If neither works, your firmware may not report instantaneous power.

**Temperature tab disabled**: Your hardware doesn't expose battery temperature via sysfs. Check `cat /sys/class/power_supply/BAT0/temp` or look for battery-related thermal zones.

**Power profile buttons not showing**: Install `power-profiles-daemon` and ensure the D-Bus service is running.

**GNOME extension not listed after install**: The shell only scans for new extensions at startup — log out and back in, then `gnome-extensions enable battery-power-graph@boeroboy.gmail.com`.

## File Structure

```
battery-power-graph/
├── install.sh                       # Dispatcher: detects KDE/GNOME
├── plasmoid/                        # KDE Plasma 6 widget
│   ├── metadata.json                # Plasma 6 widget metadata
│   ├── contents/
│   │   ├── config/
│   │   │   ├── config.qml           # Config page registration
│   │   │   └── main.xml             # Config schema (defaults)
│   │   ├── scripts/
│   │   │   └── battery-poll.sh      # Shell script for sysfs reads
│   │   └── ui/
│   │       ├── main.qml             # Main widget UI
│   │       └── configGeneral.qml    # Settings dialog
│   └── install.sh                   # Plasma installer with upgrade logic
├── gnome/                           # GNOME Shell extension
│   ├── battery-power-graph@boeroboy.gmail.com/
│   │   ├── metadata.json            # Extension metadata (GNOME 45+)
│   │   ├── extension.js             # Indicator, popup, Cairo graphs
│   │   ├── prefs.js                 # Preferences window (libadwaita)
│   │   ├── stylesheet.css           # Shell theme styles
│   │   └── schemas/                 # GSettings schema
│   └── install.sh                   # GNOME installer
├── README.md
├── CHANGELOG.md
└── LICENSE.txt
```

## License

MPL-2.0
