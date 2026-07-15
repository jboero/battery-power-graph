/*
 * Battery & Power Graph - GNOME Shell Extension
 * 电池与功耗图表 - GNOME Shell 扩展
 *
 * GNOME port of the KDE Plasma widget in ../../plasmoid/.
 * Reads battery data directly from Linux sysfs (/sys/class/power_supply)
 * and renders rolling history graphs with Cairo.
 * 此扩展是 KDE Plasma 小部件的 GNOME 移植版本。
 * 直接从 Linux sysfs 读取电池数据，并使用 Cairo 绘制滚动历史图表。
 *
 * Requires GNOME Shell 45+ (ES modules).
 */

import GLib from 'gi://GLib';
import Gio from 'gi://Gio';
import GObject from 'gi://GObject';
import St from 'gi://St';
import Clutter from 'gi://Clutter';
import Cairo from 'cairo';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';

const POWER_SUPPLY = '/sys/class/power_supply';
const THERMAL = '/sys/class/thermal';

// Semantic colors (RGB 0-1), mirroring the Kirigami palette used by the plasmoid
// 语义颜色（RGB 0-1），对应 Plasma 小部件使用的 Kirigami 调色板
const COLOR_GREEN  = [0.20, 0.82, 0.48];  // positive  — charging / healthy
const COLOR_YELLOW = [0.96, 0.68, 0.11];  // neutral   — mid battery
const COLOR_RED    = [0.88, 0.11, 0.14];  // negative  — low battery / hot
const COLOR_BLUE   = [0.21, 0.52, 0.89];  // highlight — power (W) graph
const COLOR_ORANGE = [1.00, 0.53, 0.27];  // warm      — temperature graph

const VIEW_BATTERY = 0;
const VIEW_POWER   = 1;
const VIEW_TEMP    = 2;

const PPD_BUS_NAME = 'net.hadess.PowerProfiles';
const PPD_OBJECT_PATH = '/net/hadess/PowerProfiles';
const PPD_IFACE = `
<node>
  <interface name="net.hadess.PowerProfiles">
    <property name="ActiveProfile" type="s" access="readwrite"/>
    <property name="Profiles" type="aa{sv}" access="read"/>
  </interface>
</node>`;
const PowerProfilesProxy = Gio.DBusProxy.makeProxyWrapper(PPD_IFACE);

// ── sysfs helpers / sysfs 辅助函数 ──────────────────────────────────

function readFile(path) {
    try {
        const [ok, bytes] = GLib.file_get_contents(path);
        if (!ok)
            return null;
        return new TextDecoder().decode(bytes).trim();
    } catch {
        return null;
    }
}

function readNum(path) {
    const s = readFile(path);
    if (s === null || s === '')
        return null;
    const n = Number(s);
    return Number.isFinite(n) ? n : null;
}

function listDir(base) {
    const names = [];
    try {
        const dir = Gio.File.new_for_path(base);
        const en = dir.enumerate_children('standard::name',
            Gio.FileQueryInfoFlags.NONE, null);
        let info;
        while ((info = en.next_file(null)) !== null)
            names.push(info.get_name());
        en.close(null);
    } catch {
        // directory missing (e.g. no thermal zones) — return empty
    }
    return names.sort();
}

function findSupply(prefixes) {
    const names = listDir(POWER_SUPPLY);
    for (const prefix of prefixes) {
        const match = names.find(n => n.startsWith(prefix));
        if (match)
            return `${POWER_SUPPLY}/${match}`;
    }
    return null;
}

function formatMinutes(mins) {
    return `${Math.floor(mins / 60)}h ${mins % 60}m`;
}

// Collect one sample — a direct port of plasmoid/contents/scripts/battery-poll.sh
// 采集一次样本 — battery-poll.sh 的直接移植
function pollBattery() {
    const data = {
        pct: -1, watts: 0, charging: false, acOnline: false,
        status: 'Unknown', timeToEmpty: '', timeToFull: '',
        designCapacity: 0, fullCapacity: 0, cycleCount: -1, temp: -1,
    };

    const bat = findSupply(['BAT']);
    const ac = findSupply(['AC', 'ADP']);

    if (bat) {
        data.pct = readNum(`${bat}/capacity`) ?? -1;
        data.status = readFile(`${bat}/status`) ?? 'Unknown';
        data.charging = data.status === 'Charging';

        // Watts from power_now (µW), falling back to voltage_now × current_now
        // 优先使用 power_now（微瓦）计算瓦特，否则使用电压 × 电流
        const volt = readNum(`${bat}/voltage_now`) ?? 0;
        const curr = readNum(`${bat}/current_now`) ?? 0;
        const pow = readNum(`${bat}/power_now`) ?? 0;
        if (pow > 0)
            data.watts = pow / 1e6;
        else if (volt > 0 && curr > 0)
            data.watts = volt * curr / 1e12;

        data.designCapacity = readNum(`${bat}/charge_full_design`) ??
            readNum(`${bat}/energy_full_design`) ?? 0;
        data.fullCapacity = readNum(`${bat}/charge_full`) ??
            readNum(`${bat}/energy_full`) ?? 0;
        data.cycleCount = readNum(`${bat}/cycle_count`) ?? -1;

        // Battery temp: BAT sensor is in tenths of °C / BAT 传感器单位为 0.1°C
        const rawTemp = readNum(`${bat}/temp`);
        if (rawTemp !== null)
            data.temp = rawTemp / 10;

        // Fallback: thermal zones whose type mentions "battery"
        // 回退：类型包含 "battery" 的热区（单位为 0.001°C）
        if (data.temp <= 0) {
            for (const tz of listDir(THERMAL)) {
                if (!tz.startsWith('thermal_zone'))
                    continue;
                const type = readFile(`${THERMAL}/${tz}/type`) ?? '';
                if (/bat/i.test(type)) {
                    const t = readNum(`${THERMAL}/${tz}/temp`);
                    if (t !== null)
                        data.temp = t / 1000;
                    break;
                }
            }
            if (data.temp <= 0)
                data.temp = -1;
        }

        // Time to empty: energy_now / power (discharging)
        // 剩余使用时间：energy_now / 功率（放电时）
        const energyNow = readNum(`${bat}/energy_now`) ??
            readNum(`${bat}/charge_now`) ?? 0;
        if (!data.charging && data.pct > 0 && pow > 0 && energyNow > 0) {
            const mins = Math.floor(energyNow * 60 / pow);
            if (mins > 0)
                data.timeToEmpty = formatMinutes(mins);
        }

        // Time to full: (energy_full - energy_now) / power (charging)
        // 充满时间：(energy_full - energy_now) / 功率（充电时）
        const energyFull = readNum(`${bat}/energy_full`) ??
            readNum(`${bat}/charge_full`) ?? 0;
        if (data.charging && pow > 0 && energyFull > 0) {
            const remain = energyFull - energyNow;
            if (remain > 0) {
                const mins = Math.floor(remain * 60 / pow);
                if (mins > 0)
                    data.timeToFull = formatMinutes(mins);
            }
        }
    }

    if (ac)
        data.acOnline = readNum(`${ac}/online`) === 1;

    return data;
}

function runCommand(argv) {
    return new Promise(resolve => {
        try {
            const proc = Gio.Subprocess.new(argv,
                Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_PIPE);
            proc.communicate_utf8_async(null, null, (p, res) => {
                try {
                    const [, stdout] = p.communicate_utf8_finish(res);
                    resolve(stdout ?? '');
                } catch {
                    resolve('');
                }
            });
        } catch {
            resolve('');
        }
    });
}

// ── Cairo helpers / Cairo 辅助函数 ──────────────────────────────────

function roundedRect(cr, x, y, w, h, r) {
    r = Math.min(r, w / 2, h / 2);
    cr.newSubPath();
    cr.arc(x + w - r, y + r, r, -Math.PI / 2, 0);
    cr.arc(x + w - r, y + h - r, r, 0, Math.PI / 2);
    cr.arc(x + r, y + h - r, r, Math.PI / 2, Math.PI);
    cr.arc(x + r, y + r, r, Math.PI, 3 * Math.PI / 2);
    cr.closePath();
}

function setColor(cr, rgb, alpha = 1.0) {
    cr.setSourceRGBA(rgb[0], rgb[1], rgb[2], alpha);
}

// Theme foreground color of a widget as [r, g, b] in 0-1
// 以 0-1 范围的 [r, g, b] 返回控件的主题前景色
function themeForeground(widget) {
    try {
        const color = widget.get_theme_node().get_foreground_color();
        return [color.red / 255, color.green / 255, color.blue / 255];
    } catch {
        return [1, 1, 1];
    }
}

// ── Indicator / 指示器 ──────────────────────────────────────────────

const BatteryGraphIndicator = GObject.registerClass(
class BatteryGraphIndicator extends PanelMenu.Button {
    _init(extension) {
        super._init(0.5, 'Battery & Power Graph');

        this._settings = extension.getSettings();

        // ── Data state / 数据状态 ────────────────────────────────
        this._data = pollBattery();
        this._pollCounter = 0;
        this._batteryHistory = [];
        this._powerHistory = [];
        this._tempHistory = [];
        this._maxPowerSeen = 25.0;
        this._maxTempSeen = 60.0;
        this._viewMode = VIEW_POWER;
        this._timeoutId = 0;

        // power-profiles-daemon state / power-profiles-daemon 状态
        this._ppdProxy = null;
        this._ppdChangedId = 0;

        // TuneD state / TuneD 状态
        this._tunedAvailable = GLib.find_program_in_path('tuned-adm') !== null;
        this._tunedProfile = '';
        this._tunedProfiles = [];   // {name, desc}
        this._destroyed = false;

        this._buildPanel();
        this._buildMenu();
        this._initPowerProfiles();
        if (this._tunedAvailable)
            this._refreshTuned(true);

        this._settingsIds = [
            this._settings.connect('changed::refresh-interval', () => this._restartTimer()),
            this._settings.connect('changed::history-minutes', () => this._trimHistories()),
            this._settings.connect('changed::show-battery-percentage', () => this._updateUi()),
            this._settings.connect('changed::show-power-profile', () => this._updateProfileRow()),
        ];

        // Refresh immediately whenever the popup opens
        // 弹出菜单打开时立即刷新
        this.menu.connect('open-state-changed', (_menu, open) => {
            if (open) {
                this._poll();
                if (this._tunedAvailable)
                    this._refreshTuned(false);
            }
        });

        this._restartTimer();
    }

    get _refreshInterval() {
        return Math.max(1, this._settings.get_int('refresh-interval'));
    }

    // Same retention model as the plasmoid: power every poll; battery% and
    // temp every 10th poll for a 10× longer window at the same array length.
    // 与 Plasma 小部件相同的保留模型：功率每次轮询采样；
    // 电量和温度每 10 次轮询采样一次，以相同数组长度获得 10 倍时间窗口。
    get _maxDataPoints() {
        const historyMinutes = this._settings.get_int('history-minutes');
        return Math.max(10, Math.floor(historyMinutes * 60 / this._refreshInterval));
    }

    // ── Panel (compact) representation / 面板（紧凑）表示 ────────
    _buildPanel() {
        const box = new St.BoxLayout({style_class: 'panel-status-menu-box'});

        this._panelIcon = new St.DrawingArea({
            width: 26, height: 16,
            y_align: Clutter.ActorAlign.CENTER,
        });
        this._panelIcon.connect('repaint', area => this._paintPanelIcon(area));
        box.add_child(this._panelIcon);

        this._panelLabel = new St.Label({
            y_align: Clutter.ActorAlign.CENTER,
            style_class: 'bpg-panel-label',
        });
        box.add_child(this._panelLabel);

        this.add_child(box);
    }

    _batteryColor(pct) {
        if (pct < 0)
            return null;
        if (pct <= 20)
            return COLOR_RED;
        if (pct <= 40)
            return COLOR_YELLOW;
        return COLOR_GREEN;
    }

    _tempColor(deg) {
        if (deg < 0)
            return null;
        if (deg <= 35)
            return COLOR_GREEN;   // cool / 凉爽
        if (deg <= 45)
            return COLOR_ORANGE;  // warm / 温热
        return COLOR_RED;         // hot / 过热
    }

    _paintPanelIcon(area) {
        const cr = area.get_context();
        const [w, h] = area.get_surface_size();
        const fg = themeForeground(area);
        const d = this._data;
        const pct = Math.max(0, Math.min(100, d.pct));

        // Horizontal battery body with nub on the right — same geometry as
        // the plasmoid's compact icon. / 与 Plasma 紧凑图标相同的电池造型。
        const lw = Math.max(1, Math.round(Math.min(w, h) * 0.08));
        const nubW = Math.max(2, w * 0.06);
        const nubH = h * 0.3;
        setColor(cr, fg);
        roundedRect(cr, w * 0.88, (h - nubH) / 2, nubW, nubH, 1);
        cr.fill();

        const bodyX = w * 0.06, bodyY = h * 0.18;
        const bodyW = w * 0.78, bodyH = h * 0.64;
        const r = Math.max(2, bodyH * 0.15);

        // Fill color by state / 按状态确定填充颜色
        let fill;
        if (d.charging || d.acOnline)
            fill = COLOR_GREEN;
        else if (pct <= 20)
            fill = COLOR_RED;
        else if (pct <= 30)
            fill = COLOR_YELLOW;
        else
            fill = fg;

        setColor(cr, fg);
        cr.setLineWidth(lw);
        roundedRect(cr, bodyX, bodyY, bodyW, bodyH, r);
        cr.stroke();

        if (d.pct >= 0) {
            const inset = lw + 1;
            const fillMaxW = bodyW - inset * 2;
            const fillW = fillMaxW * (pct / 100);
            if (fillW > 0) {
                setColor(cr, fill);
                roundedRect(cr, bodyX + inset, bodyY + inset,
                    Math.max(r, fillW), bodyH - inset * 2, Math.max(1, r * 0.5));
                cr.fill();
            }
        }

        cr.$dispose();
    }

    // ── Popup menu / 弹出菜单 ────────────────────────────────────
    _buildMenu() {
        // Header: icon-less title/status left, big value right
        // 头部：左侧标题/状态，右侧大号数值
        const headerItem = new PopupMenu.PopupBaseMenuItem({reactive: false, can_focus: false});
        const header = new St.BoxLayout({x_expand: true});

        const titleBox = new St.BoxLayout({vertical: true, x_expand: true});
        this._titleLabel = new St.Label({text: 'Power Monitor', style_class: 'bpg-title'});
        this._statusLabel = new St.Label({style_class: 'bpg-dim'});
        titleBox.add_child(this._titleLabel);
        titleBox.add_child(this._statusLabel);
        header.add_child(titleBox);

        const valueBox = new St.BoxLayout({vertical: true});
        this._valueLabel = new St.Label({
            style_class: 'bpg-big-value',
            x_align: Clutter.ActorAlign.END,
        });
        this._subValueLabel = new St.Label({
            style_class: 'bpg-dim',
            x_align: Clutter.ActorAlign.END,
        });
        valueBox.add_child(this._valueLabel);
        valueBox.add_child(this._subValueLabel);
        header.add_child(valueBox);

        headerItem.add_child(header);
        this.menu.addMenuItem(headerItem);

        // Tab bar / 标签栏
        const tabsItem = new PopupMenu.PopupBaseMenuItem({reactive: false, can_focus: false});
        const tabs = new St.BoxLayout({x_expand: true, style_class: 'bpg-tabs'});
        this._tabButtons = [];
        const tabDefs = [
            [VIEW_POWER, 'Power (W)'],
            [VIEW_BATTERY, 'Battery %'],
            [VIEW_TEMP, 'Temp (°C)'],
        ];
        for (const [mode, label] of tabDefs) {
            const btn = new St.Button({
                label,
                style_class: 'button bpg-tab',
                x_expand: true,
                can_focus: true,
            });
            btn.connect('clicked', () => {
                this._viewMode = mode;
                this._updateUi();
            });
            this._tabButtons.push([mode, btn]);
            tabs.add_child(btn);
        }
        tabsItem.add_child(tabs);
        this.menu.addMenuItem(tabsItem);

        // Graph / 图表
        const graphItem = new PopupMenu.PopupBaseMenuItem({reactive: false, can_focus: false});
        this._graph = new St.DrawingArea({
            width: 360, height: 180,
            x_expand: true,
            style_class: 'bpg-graph',
        });
        this._graph.connect('repaint', area => this._paintGraph(area));
        graphItem.add_child(this._graph);
        this.menu.addMenuItem(graphItem);

        // Power profile switcher / 电源配置文件切换器
        this._profileItem = new PopupMenu.PopupBaseMenuItem({reactive: false, can_focus: false});
        this._profileBox = new St.BoxLayout({x_expand: true, style_class: 'bpg-tabs'});
        this._profileItem.add_child(this._profileBox);
        this._profileItem.visible = false;
        this.menu.addMenuItem(this._profileItem);

        // TuneD submenu / TuneD 子菜单
        this._tunedSub = new PopupMenu.PopupSubMenuMenuItem('TuneD', false);
        this._tunedSub.visible = false;
        this.menu.addMenuItem(this._tunedSub);

        this.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());

        // Stats grid (2×2 cards) / 统计网格（2×2 卡片）
        const statsItem = new PopupMenu.PopupBaseMenuItem({reactive: false, can_focus: false});
        const statsBox = new St.BoxLayout({vertical: true, x_expand: true, style_class: 'bpg-stats'});
        this._statValues = {};
        const rows = [['Battery', 'Status'], ['Temperature', 'Cycle Count']];
        for (const row of rows) {
            const rowBox = new St.BoxLayout({x_expand: true, style_class: 'bpg-stats-row'});
            for (const name of row) {
                const card = new St.BoxLayout({x_expand: true, style_class: 'bpg-card'});
                card.add_child(new St.Label({text: name, style_class: 'bpg-dim', x_expand: true}));
                const value = new St.Label({style_class: 'bpg-stat-value'});
                card.add_child(value);
                this._statValues[name] = value;
                rowBox.add_child(card);
            }
            statsBox.add_child(rowBox);
        }
        statsItem.add_child(statsBox);
        this.menu.addMenuItem(statsItem);

        // Battery health bar / 电池健康度条
        const healthItem = new PopupMenu.PopupBaseMenuItem({reactive: false, can_focus: false});
        const healthBox = new St.BoxLayout({vertical: true, x_expand: true});
        const healthHeader = new St.BoxLayout({x_expand: true});
        healthHeader.add_child(new St.Label({text: 'Battery Health', style_class: 'bpg-dim', x_expand: true}));
        this._healthLabel = new St.Label({style_class: 'bpg-stat-value'});
        healthHeader.add_child(this._healthLabel);
        healthBox.add_child(healthHeader);
        this._healthBar = new St.DrawingArea({height: 6, x_expand: true});
        this._healthBar.connect('repaint', area => this._paintHealthBar(area));
        healthBox.add_child(this._healthBar);
        healthItem.add_child(healthBox);
        this._healthItem = healthItem;
        this.menu.addMenuItem(healthItem);
    }

    // ── power-profiles-daemon / 电源配置文件守护进程 ─────────────
    _initPowerProfiles() {
        try {
            this._ppdProxy = new PowerProfilesProxy(Gio.DBus.system,
                PPD_BUS_NAME, PPD_OBJECT_PATH, (proxy, error) => {
                    if (this._destroyed)
                        return;
                    if (error) {
                        this._ppdProxy = null;
                        return;
                    }
                    this._ppdChangedId = proxy.connect('g-properties-changed',
                        () => this._updateProfileRow());
                    this._updateProfileRow();
                });
        } catch {
            this._ppdProxy = null;
        }
    }

    _ppdProfiles() {
        try {
            const profiles = this._ppdProxy?.Profiles ?? [];
            return profiles
                .map(p => {
                    const v = p['Profile'];
                    return typeof v === 'string' ? v : v?.unpack?.() ?? '';
                })
                .filter(name => name !== '');
        } catch {
            return [];
        }
    }

    _updateProfileRow() {
        if (this._destroyed)
            return;
        const available = this._ppdProxy !== null &&
            this._ppdProxy.g_name_owner !== null;
        const show = available && this._settings.get_boolean('show-power-profile');
        this._profileItem.visible = show;
        if (!show)
            return;

        const labels = {
            'power-saver': '🔋 Saver',
            'balanced': '⚖️ Balanced',
            'performance': '🚀 Performance',
        };
        let profiles = this._ppdProfiles();
        if (profiles.length === 0)
            profiles = ['power-saver', 'balanced', 'performance'];
        const active = this._ppdProxy.ActiveProfile ?? '';

        this._profileBox.destroy_all_children();
        for (const profile of profiles) {
            const btn = new St.Button({
                label: labels[profile] ?? profile,
                style_class: profile === active
                    ? 'button bpg-tab bpg-tab-active'
                    : 'button bpg-tab',
                x_expand: true,
                can_focus: true,
            });
            btn.connect('clicked', () => {
                try {
                    this._ppdProxy.ActiveProfile = profile;
                } catch {
                    // daemon vanished — row hides on next update
                }
            });
            this._profileBox.add_child(btn);
        }
    }

    // ── TuneD / TuneD 配置文件 ───────────────────────────────────
    async _refreshTuned(fetchList) {
        const active = await runCommand(['tuned-adm', 'active']);
        if (this._destroyed)
            return;
        const match = active.match(/Current active profile:\s*(.+)/);
        this._tunedProfile = match ? match[1].trim() : '';

        if (fetchList) {
            const list = await runCommand(['tuned-adm', 'list']);
            if (this._destroyed)
                return;
            this._tunedProfiles = list.split('\n')
                .filter(line => line.startsWith('- '))
                .map(line => {
                    const parts = line.slice(2).split(/ {2,}- /);
                    return {name: parts[0].trim(), desc: (parts[1] ?? '').trim()};
                })
                .filter(p => p.name !== '');
        }
        this._updateTunedMenu();
    }

    _updateTunedMenu() {
        const show = this._tunedAvailable && this._tunedProfiles.length > 0;
        this._tunedSub.visible = show;
        if (!show)
            return;

        this._tunedSub.label.text = this._tunedProfile !== ''
            ? `TuneD: ${this._tunedProfile}`
            : 'TuneD';
        this._tunedSub.menu.removeAll();
        for (const profile of this._tunedProfiles) {
            const item = new PopupMenu.PopupMenuItem(
                profile.desc ? `${profile.name} — ${profile.desc}` : profile.name);
            item.setOrnament(profile.name === this._tunedProfile
                ? PopupMenu.Ornament.CHECK
                : PopupMenu.Ornament.NONE);
            item.connect('activate', () => {
                runCommand(['tuned-adm', 'profile', profile.name])
                    .then(() => this._refreshTuned(false));
            });
            this._tunedSub.menu.addMenuItem(item);
        }
    }

    // ── Polling / 轮询 ───────────────────────────────────────────
    _restartTimer() {
        if (this._timeoutId)
            GLib.source_remove(this._timeoutId);
        this._timeoutId = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT,
            this._refreshInterval, () => {
                this._poll();
                return GLib.SOURCE_CONTINUE;
            });
        this._poll();
    }

    _trimHistories() {
        const max = this._maxDataPoints;
        for (const hist of [this._batteryHistory, this._powerHistory, this._tempHistory]) {
            while (hist.length > max)
                hist.shift();
        }
        this._updateUi();
    }

    _poll() {
        this._data = pollBattery();
        const d = this._data;
        const max = this._maxDataPoints;

        // Power history: every poll cycle / 功率历史：每次轮询
        this._powerHistory.push(d.watts);
        while (this._powerHistory.length > max)
            this._powerHistory.shift();

        // Battery% & temp: every 10th poll / 电量与温度：每 10 次轮询
        this._pollCounter++;
        if (this._pollCounter % 10 === 0) {
            if (d.pct >= 0) {
                this._batteryHistory.push(d.pct);
                while (this._batteryHistory.length > max)
                    this._batteryHistory.shift();
            }
            if (d.temp >= 0) {
                this._tempHistory.push(d.temp);
                while (this._tempHistory.length > max)
                    this._tempHistory.shift();
            }
        }

        // Auto-scaling axes / 坐标轴自动缩放
        if (d.watts > this._maxPowerSeen)
            this._maxPowerSeen = Math.ceil(d.watts / 5) * 5 + 5;
        if (d.temp > this._maxTempSeen)
            this._maxTempSeen = Math.ceil(d.temp / 10) * 10 + 10;

        // Refresh TuneD active profile every 10th poll (subprocess — keep rare)
        // 每 10 次轮询刷新一次 TuneD 活动配置文件（子进程调用 — 保持低频）
        if (this._tunedAvailable && this._pollCounter % 10 === 0 && this.menu.isOpen)
            this._refreshTuned(false);

        this._updateUi();
    }

    // ── UI refresh / 界面刷新 ────────────────────────────────────
    _cssColor(rgb) {
        return rgb
            ? `color: rgb(${Math.round(rgb[0] * 255)}, ${Math.round(rgb[1] * 255)}, ${Math.round(rgb[2] * 255)});`
            : '';
    }

    _updateUi() {
        if (this._destroyed)
            return;
        const d = this._data;

        // Panel / 面板
        this._panelLabel.visible = this._settings.get_boolean('show-battery-percentage');
        this._panelLabel.text = d.pct >= 0 ? ` ${Math.round(d.pct)}%` : ' N/A';
        let panelColor = null;
        if (d.charging)
            panelColor = COLOR_GREEN;
        else if (d.pct >= 0 && d.pct <= 20)
            panelColor = COLOR_RED;
        else if (d.pct >= 0 && d.pct <= 30)
            panelColor = COLOR_YELLOW;
        this._panelLabel.style = this._cssColor(panelColor);
        this._panelIcon.queue_repaint();

        // Header / 头部
        this._statusLabel.text = d.status;
        this._statusLabel.style = d.charging ? this._cssColor(COLOR_GREEN) : '';

        let value, valueColor;
        if (this._viewMode === VIEW_BATTERY) {
            value = d.pct >= 0 ? `${Math.round(d.pct)}%` : 'N/A';
            valueColor = this._batteryColor(d.pct);
        } else if (this._viewMode === VIEW_POWER) {
            value = `${d.watts.toFixed(1)}W`;
            valueColor = COLOR_BLUE;
        } else {
            value = d.temp >= 0 ? `${d.temp.toFixed(1)}°C` : 'N/A';
            valueColor = this._tempColor(d.temp);
        }
        this._valueLabel.text = value;
        this._valueLabel.style = this._cssColor(valueColor);

        if (d.charging && d.timeToFull !== '')
            this._subValueLabel.text = `⚡ Full in ${d.timeToFull}`;
        else if (!d.charging && d.timeToEmpty !== '')
            this._subValueLabel.text = `🔋 ${d.timeToEmpty} remaining`;
        else
            this._subValueLabel.text = `${d.watts.toFixed(1)}W draw`;

        // Tabs / 标签
        for (const [mode, btn] of this._tabButtons) {
            btn.style_class = mode === this._viewMode
                ? 'button bpg-tab bpg-tab-active'
                : 'button bpg-tab';
            if (mode === VIEW_TEMP) {
                btn.reactive = d.temp >= 0;
                btn.opacity = d.temp >= 0 ? 255 : 120;
            }
        }

        // Stats / 统计
        this._statValues['Battery'].text = d.pct >= 0 ? `${Math.round(d.pct)}%` : 'N/A';
        this._statValues['Battery'].style = this._cssColor(this._batteryColor(d.pct));
        this._statValues['Status'].text = d.charging
            ? '⚡ Charging'
            : d.acOnline ? 'Plugged In' : 'Discharging';
        this._statValues['Status'].style = d.charging ? this._cssColor(COLOR_GREEN) : '';
        this._statValues['Temperature'].text = d.temp >= 0 ? `${d.temp.toFixed(1)} °C` : 'N/A';
        this._statValues['Temperature'].style = this._cssColor(this._tempColor(d.temp));
        this._statValues['Cycle Count'].text = d.cycleCount >= 0 ? `${d.cycleCount}` : 'N/A';

        // Health / 健康度
        const health = d.designCapacity > 0 && d.fullCapacity > 0
            ? d.fullCapacity / d.designCapacity * 100
            : 0;
        this._health = health;
        this._healthItem.visible = health > 0;
        if (health > 0) {
            this._healthLabel.text = `${health.toFixed(1)}%`;
            const c = health > 80 ? COLOR_GREEN : health > 50 ? COLOR_YELLOW : COLOR_RED;
            this._healthLabel.style = this._cssColor(c);
            this._healthBar.queue_repaint();
        }

        this._graph.queue_repaint();
    }

    _paintHealthBar(area) {
        const cr = area.get_context();
        const [w, h] = area.get_surface_size();
        const fg = themeForeground(area);
        const health = Math.min(1.0, (this._health ?? 0) / 100);

        setColor(cr, fg, 0.15);
        roundedRect(cr, 0, 0, w, h, h / 2);
        cr.fill();

        if (health > 0) {
            const c = this._health > 80 ? COLOR_GREEN
                : this._health > 50 ? COLOR_YELLOW : COLOR_RED;
            setColor(cr, c);
            roundedRect(cr, 0, 0, w * health, h, h / 2);
            cr.fill();
        }
        cr.$dispose();
    }

    // ── Graph painting — port of the QML Canvas onPaint ──────────
    // ── 图表绘制 — QML Canvas onPaint 的移植 ─────────────────────
    _paintGraph(area) {
        const cr = area.get_context();
        const [w, h] = area.get_surface_size();
        const fg = themeForeground(area);
        const d = this._data;

        const pad = {top: 12, right: 10, bottom: 22, left: 38};
        const gw = w - pad.left - pad.right;
        const gh = h - pad.top - pad.bottom;

        // Grid / 网格
        setColor(cr, fg, 0.1);
        cr.setLineWidth(0.5);
        for (let i = 0; i <= 4; i++) {
            const y = pad.top + gh / 4 * i;
            cr.moveTo(pad.left, y);
            cr.lineTo(pad.left + gw, y);
            cr.stroke();
        }

        const mode = this._viewMode;
        const maxVal = mode === VIEW_BATTERY ? 100
            : mode === VIEW_POWER ? this._maxPowerSeen : this._maxTempSeen;
        const minVal = mode === VIEW_TEMP ? 20 : 0;
        const unit = mode === VIEW_BATTERY ? '%' : mode === VIEW_POWER ? 'W' : '°C';
        const decimals = mode === VIEW_POWER ? 1 : 0;

        // Y-axis labels / Y 轴标签
        cr.selectFontFace('monospace', Cairo.FontSlant.NORMAL, Cairo.FontWeight.NORMAL);
        cr.setFontSize(9);
        setColor(cr, fg, 0.6);
        for (let i = 0; i <= 4; i++) {
            const val = maxVal - (maxVal - minVal) * (i / 4);
            const y = pad.top + gh / 4 * i;
            const text = val.toFixed(decimals) + unit;
            const ext = cr.textExtents(text);
            cr.moveTo(pad.left - 4 - ext.width, y + ext.height / 2);
            cr.showText(text);
        }

        const data = mode === VIEW_BATTERY ? this._batteryHistory
            : mode === VIEW_POWER ? this._powerHistory : this._tempHistory;
        const numPoints = data.length;
        const maxPts = this._maxDataPoints;
        // Battery% & temp are sampled 10× less often / 电量与温度采样频率低 10 倍
        const intervalSec = mode === VIEW_POWER
            ? this._refreshInterval
            : this._refreshInterval * 10;

        // X-axis time labels / X 轴时间标签
        if (numPoints > 1) {
            const labels = [0, Math.floor(numPoints * 0.25), Math.floor(numPoints * 0.5),
                Math.floor(numPoints * 0.75), numPoints - 1];
            for (const idx of labels) {
                if (idx >= numPoints)
                    continue;
                const x = pad.left + idx / (maxPts - 1) * gw;
                const secsAgo = (numPoints - 1 - idx) * intervalSec;
                let label;
                if (secsAgo === 0)
                    label = 'now';
                else if (secsAgo < 60)
                    label = `-${secsAgo}s`;
                else
                    label = `-${Math.floor(secsAgo / 60)}m`;
                const ext = cr.textExtents(label);
                cr.moveTo(x - ext.width / 2, pad.top + gh + 4 + ext.height);
                cr.showText(label);
            }
        }

        if (numPoints < 2) {
            const msg = `Collecting data... (${numPoints} sample${numPoints !== 1 ? 's' : ''})`;
            cr.selectFontFace('sans-serif', Cairo.FontSlant.NORMAL, Cairo.FontWeight.NORMAL);
            cr.setFontSize(11);
            const ext = cr.textExtents(msg);
            cr.moveTo(w / 2 - ext.width / 2, h / 2 + ext.height / 2);
            cr.showText(msg);
            cr.$dispose();
            return;
        }

        const lineColor = (mode === VIEW_BATTERY
            ? this._batteryColor(d.pct)
            : mode === VIEW_POWER ? COLOR_BLUE : this._tempColor(d.temp)) ?? fg;

        const xAt = i => pad.left + i / (maxPts - 1) * gw;
        const yAt = v => {
            const clamped = Math.max(minVal, Math.min(maxVal, v));
            return pad.top + gh - (clamped - minVal) / (maxVal - minVal) * gh;
        };

        // Area gradient fill / 渐变面积填充
        const gradient = new Cairo.LinearGradient(0, pad.top, 0, pad.top + gh);
        gradient.addColorStopRGBA(0, lineColor[0], lineColor[1], lineColor[2], 0.3);
        gradient.addColorStopRGBA(1, lineColor[0], lineColor[1], lineColor[2], 0.02);
        for (let i = 0; i < numPoints; i++) {
            if (i === 0)
                cr.moveTo(xAt(i), yAt(data[i]));
            else
                cr.lineTo(xAt(i), yAt(data[i]));
        }
        cr.lineTo(xAt(numPoints - 1), pad.top + gh);
        cr.lineTo(pad.left, pad.top + gh);
        cr.closePath();
        cr.setSource(gradient);
        cr.fill();

        // Line / 折线
        for (let i = 0; i < numPoints; i++) {
            if (i === 0)
                cr.moveTo(xAt(i), yAt(data[i]));
            else
                cr.lineTo(xAt(i), yAt(data[i]));
        }
        setColor(cr, lineColor);
        cr.setLineWidth(2);
        cr.stroke();

        // Current-value dot / 当前值圆点
        const dotX = xAt(numPoints - 1);
        const dotY = yAt(data[numPoints - 1]);
        setColor(cr, lineColor, 0.25);
        cr.arc(dotX, dotY, 6, 0, 2 * Math.PI);
        cr.fill();
        setColor(cr, lineColor);
        cr.arc(dotX, dotY, 3, 0, 2 * Math.PI);
        cr.fill();

        cr.$dispose();
    }

    destroy() {
        this._destroyed = true;
        if (this._timeoutId) {
            GLib.source_remove(this._timeoutId);
            this._timeoutId = 0;
        }
        for (const id of this._settingsIds ?? [])
            this._settings.disconnect(id);
        this._settingsIds = [];
        if (this._ppdProxy && this._ppdChangedId) {
            this._ppdProxy.disconnect(this._ppdChangedId);
            this._ppdChangedId = 0;
        }
        this._ppdProxy = null;
        this._settings = null;
        super.destroy();
    }
});

export default class BatteryPowerGraphExtension extends Extension {
    enable() {
        this._indicator = new BatteryGraphIndicator(this);
        Main.panel.addToStatusArea(this.uuid, this._indicator);
    }

    disable() {
        this._indicator?.destroy();
        this._indicator = null;
    }
}
