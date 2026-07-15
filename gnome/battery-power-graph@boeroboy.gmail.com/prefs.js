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

        const pctRow = new Adw.SwitchRow({
            title: 'Show battery percentage',
            subtitle: 'Display the percentage next to the panel icon',
        });
        group.add(pctRow);
        settings.bind('show-battery-percentage', pctRow, 'active', Gio.SettingsBindFlags.DEFAULT);

        const profileRow = new Adw.SwitchRow({
            title: 'Power profile controls',
            subtitle: 'Show the power profile switcher (requires power-profiles-daemon)',
        });
        group.add(profileRow);
        settings.bind('show-power-profile', profileRow, 'active', Gio.SettingsBindFlags.DEFAULT);
    }
}
