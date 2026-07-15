/*
 * Battery & Power Graph - Preferences window
 * 电池与功耗图表 - 首选项窗口
 *
 * GNOME equivalent of the plasmoid's configGeneral.qml settings page.
 * configGeneral.qml 设置页面的 GNOME 等价实现。
 */

import Gio from 'gi://Gio';
import Gtk from 'gi://Gtk';
import Adw from 'gi://Adw';

import {ExtensionPreferences} from 'resource:///org/gnome/Shell/Extensions/js/extensions/prefs.js';

export default class BatteryPowerGraphPreferences extends ExtensionPreferences {
    fillPreferencesWindow(window) {
        const settings = this.getSettings();

        const page = new Adw.PreferencesPage({title: 'General', icon_name: 'preferences-system-symbolic'});
        window.add(page);

        const group = new Adw.PreferencesGroup({
            title: 'Battery & Power Graph',
            description: 'Shorter intervals give smoother graphs but use slightly more CPU. ' +
                'History duration controls how far back the graph shows.',
        });
        page.add(group);

        const refreshRow = new Adw.SpinRow({
            title: 'Refresh interval',
            subtitle: 'Seconds between sysfs polls',
            adjustment: new Gtk.Adjustment({lower: 1, upper: 300, step_increment: 1}),
        });
        group.add(refreshRow);
        settings.bind('refresh-interval', refreshRow, 'value', Gio.SettingsBindFlags.DEFAULT);

        const historyRow = new Adw.SpinRow({
            title: 'History duration',
            subtitle: 'Minutes shown in the rolling graphs',
            adjustment: new Gtk.Adjustment({lower: 5, upper: 1440, step_increment: 5}),
        });
        group.add(historyRow);
        settings.bind('history-minutes', historyRow, 'value', Gio.SettingsBindFlags.DEFAULT);

        // Battery percentage position: index matches the settings int
        // (0 = hidden, 1 = after icon, 2 = inside icon) — same enum as the plasmoid.
        // 电池百分比位置：下标与设置整数一致（0 隐藏，1 图标后，2 图标内）。
        const pctRow = new Adw.ComboRow({
            title: 'Battery percentage',
            subtitle: 'Where to show the percentage in the panel',
            model: Gtk.StringList.new(['Hidden', 'After battery icon', 'Inside battery icon']),
        });
        pctRow.selected = settings.get_int('percentage-position');
        pctRow.connect('notify::selected', () => {
            settings.set_int('percentage-position', pctRow.selected);
        });
        group.add(pctRow);

        const profileRow = new Adw.SwitchRow({
            title: 'Power profile controls',
            subtitle: 'Show the power profile switcher (requires power-profiles-daemon)',
        });
        group.add(profileRow);
        settings.bind('show-power-profile', profileRow, 'active', Gio.SettingsBindFlags.DEFAULT);

        // RAPL system-power source. Defaults to None: PSYS scope is
        // firmware-defined and under-reports on some Intel client silicon.
        // RAPL 系统功率来源。默认为 None：PSYS 范围由固件定义，某些硬件上会低报。
        const raplGroup = new Adw.PreferencesGroup({
            title: 'System power (RAPL)',
            description: 'Overlays whole-system watts on the power graph from ' +
                '/sys/class/powercap. PSYS should be whole-platform but under-reports ' +
                'on some hardware — verify against a wall meter before trusting it. ' +
                'Package covers CPU + iGPU only. On modern kernels these counters are ' +
                'root-only (CVE-2020-8694); grant read access with a udev rule such as: ' +
                'ACTION=="add", SUBSYSTEM=="powercap", RUN+="/bin/chmod g+r /sys%p/energy_uj"',
        });
        page.add(raplGroup);

        const raplValues = ['none', 'psys', 'package'];
        const raplRow = new Adw.ComboRow({
            title: 'System power source',
            subtitle: 'Which RAPL counter drives the overlay',
            model: Gtk.StringList.new(['None', 'PSYS (whole platform)', 'Package (CPU + iGPU)']),
        });
        const currentRapl = raplValues.indexOf(settings.get_string('rapl-source'));
        raplRow.selected = currentRapl >= 0 ? currentRapl : 0;
        raplRow.connect('notify::selected', () => {
            settings.set_string('rapl-source', raplValues[raplRow.selected]);
        });
        raplGroup.add(raplRow);
    }
}
