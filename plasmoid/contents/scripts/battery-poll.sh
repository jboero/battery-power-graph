#!/bin/bash
# ============================================================================
# Battery & Power Graph - Data Collection Script
# 电池与功耗图表 - 数据采集脚本
# ============================================================================
# 
# This script collects real-time battery data from Linux sysfs interface
# and outputs it in JSON format for the KDE Plasma plasmoid to consume.
# 
# 此脚本从 Linux sysfs 接口收集实时电池数据，
# 并以 JSON 格式输出供 KDE Plasma 小部件使用。
#
# Data Sources / 数据来源:
#   - /sys/class/power_supply/BAT* - Battery information / 电池信息
#   - /sys/class/power_supply/AC*  - AC adapter status / 电源适配器状态
#   - /sys/class/thermal/thermal_zone* - Temperature sensors / 温度传感器
#   - power-profiles-daemon (D-Bus) / tuned-adm - Power management profiles / 电源管理配置文件
#   - UPower D-Bus (ups_* devices) - USB UPS fallback when no BAT* / 无 BAT* 时的 USB UPS 回退
#
# Output Format / 输出格式:
#   JSON object with fields: battery_pct, power_watts, charging, ac_online,
#   status, time_to_empty, time_to_full, design_capacity, full_capacity,
#   cycle_count, temp_celsius, power_profile, profiles_available,
#   tuned_profile, tuned_available
# ============================================================================

# Find the first available battery device
# 查找第一个可用的电池设备
BAT=""
for d in /sys/class/power_supply/BAT*; do [ -d "$d" ] && BAT="$d" && break; done

# Find AC adapter (try both AC and ADP naming conventions)
# 查找电源适配器（尝试 AC 和 ADP 两种命名约定）
AC=""
for d in /sys/class/power_supply/AC* /sys/class/power_supply/ADP*; do [ -d "$d" ] && AC="$d" && break; done

# Initialize variables with default values
# 初始化变量及默认值
PCT=-1; WATTS=0; CHARGING=false; AC_ON=false; STATUS="Unknown"
TTE=""; TTF=""; DCAP=0; FCAP=0; CYCLES=-1; TEMP=-1
HAS_BATTERY=false
[ -n "$BAT" ] && HAS_BATTERY=true

# RAPL system-power counters. We emit BOTH psys (whole-platform, sometimes
# incompletely wired on Intel client silicon) and package-N (CPU + iGPU only)
# so the QML can pick the user-preferred source at display time.
# energy_uj is root-only on modern kernels (CVE-2020-8694 / PLATYPUS mitigation);
# we surface a status flag rather than silently failing.
PSYS_ENERGY=-1; PSYS_MAX=-1; PSYS_STATUS="unavailable"
PKG_ENERGY=-1;  PKG_MAX=-1;  PKG_STATUS="unavailable"

# Read battery data if a battery device was found
# 如果找到电池设备则读取电池数据
if [ -n "$BAT" ]; then
    # Battery percentage (0-100)
    # 电池电量百分比（0-100）
    [ -f "$BAT/capacity" ] && PCT=$(cat "$BAT/capacity")
    
    # Battery status: Charging, Discharging, Full, or Unknown
    # 电池状态：充电、放电、充满或未知
    STATUS=$(cat "$BAT/status" 2>/dev/null || echo Unknown)
    [ "$STATUS" = "Charging" ] && CHARGING=true
    
    # Calculate power consumption in Watts
    # 计算功耗（瓦特）
    VOLT=0; CURR=0; POW=0
    [ -f "$BAT/voltage_now" ] && VOLT=$(cat "$BAT/voltage_now")         # Voltage in microvolts / 电压（微伏）
    [ -f "$BAT/current_now" ] && CURR=$(cat "$BAT/current_now")         # Current in microamps / 电流（微安）
    [ -f "$BAT/power_now" ] && POW=$(cat "$BAT/power_now")              # Power in microwatts / 功率（微瓦）
    
    # Calculate watts from power_now if available, otherwise from voltage × current
    # 优先使用 power_now 计算瓦特，否则使用电压×电流计算
    if [ "$POW" -gt 0 ] 2>/dev/null; then
        # Convert microwatts to watts: μW ÷ 1,000,000 = W
        # 从微瓦转换为瓦特：μW ÷ 1,000,000 = W
        WATTS=$(awk "BEGIN{printf \"%.2f\", $POW/1000000}")
    elif [ "$VOLT" -gt 0 ] 2>/dev/null && [ "$CURR" -gt 0 ] 2>/dev/null; then
        # Calculate power: V × I = P (voltage × current = power)
        # 计算功率：V × I = P（电压 × 电流 = 功率）
        # Convert: (μV × μA) ÷ 1,000,000,000,000 = W
        # 转换：(μV × μA) ÷ 1,000,000,000,000 = W
        WATTS=$(awk "BEGIN{printf \"%.2f\", $VOLT*$CURR/1000000000000}")
    fi
    
    # Read battery capacity information
    # 读取电池容量信息
    [ -f "$BAT/charge_full_design" ] && DCAP=$(cat "$BAT/charge_full_design")      # Design capacity (mAh) / 设计容量（毫安时）
    [ -f "$BAT/energy_full_design" ] && [ "$DCAP" = "0" ] && DCAP=$(cat "$BAT/energy_full_design")  # Fallback to Wh / 回退到瓦时
    [ -f "$BAT/charge_full" ] && FCAP=$(cat "$BAT/charge_full")                    # Current full capacity (mAh) / 当前满充容量（毫安时）
    [ -f "$BAT/energy_full" ] && [ "$FCAP" = "0" ] && FCAP=$(cat "$BAT/energy_full")  # Fallback to Wh / 回退到瓦时
    
    # Read battery cycle count (if available)
    # 读取电池循环次数（如果可用）
    [ -f "$BAT/cycle_count" ] && CYCLES=$(cat "$BAT/cycle_count")
    
    # Read battery temperature from BAT sensor
    # 从 BAT 传感器读取电池温度
    if [ -f "$BAT/temp" ]; then
        RAW_TEMP=$(cat "$BAT/temp")
        # Convert from millidegrees Celsius to degrees Celsius: m°C ÷ 10 = °C
        # 从毫摄氏度转换为摄氏度：m°C ÷ 10 = °C
        TEMP=$(awk "BEGIN{printf \"%.1f\", $RAW_TEMP/10}")
    fi
    
    # Fallback: Try thermal zone sensors if BAT temp is unavailable
    # 回退：如果 BAT 温度不可用，尝试热区传感器
    if [ "$TEMP" = "-1" ] || [ "$TEMP" = "0.0" ]; then
        for tz in /sys/class/thermal/thermal_zone*; do
            TZ_TYPE=$(cat "$tz/type" 2>/dev/null)
            case "$TZ_TYPE" in *bat*|*BAT*|*battery*|*Battery*)
                [ -f "$tz/temp" ] && RAW_TEMP=$(cat "$tz/temp") &&
                # Convert from millidegrees to degrees: m°C ÷ 1000 = °C
                # 从毫度转换为度：m°C ÷ 1000 = °C
                TEMP=$(awk "BEGIN{printf \"%.1f\", $RAW_TEMP/1000}"); break;;
            esac
        done
    fi
    
    # Calculate time to empty (discharging only)
    # Formula: time = energy_now / power_now
    # Only calculate when discharging, battery > 0, and power > 0
    # 计算剩余使用时间（仅放电时）
    # 公式：时间 = energy_now / power_now
    # 仅在放电、电量 > 0 且功耗 > 0 时计算
    if [ "$CHARGING" = "false" ] && [ "$PCT" -gt 0 ] 2>/dev/null; then
        ENERGY_NOW=0
        # Try energy_now first (in micro-watt-hours), fallback to charge_now (in micro-amp-hours)
        # 先尝试 energy_now（微瓦时），回退到 charge_now（微安时）
        [ -f "$BAT/energy_now" ] && ENERGY_NOW=$(cat "$BAT/energy_now")
        [ -f "$BAT/charge_now" ] && [ "$ENERGY_NOW" = "0" ] && ENERGY_NOW=$(cat "$BAT/charge_now")
        
        # Calculate remaining time in minutes: (energy / power) × 60
        # Convert from microwatts to watts for accurate calculation
        # 计算剩余时间（分钟）：(能量 / 功率) × 60
        # 从微瓦转换为瓦特以进行准确计算
        if [ "$POW" -gt 0 ] 2>/dev/null && [ "$ENERGY_NOW" -gt 0 ] 2>/dev/null; then
            MINS=$(awk "BEGIN{printf \"%d\", $ENERGY_NOW*60/$POW}")
            # Format as "Xh Ym" (e.g., "2h 15m")
            # 格式化为"X 小时 Y 分钟"（例如："2 小时 15 分钟"）
            [ -n "$MINS" ] && [ "$MINS" -gt 0 ] 2>/dev/null && TTE="$((MINS/60))h $((MINS%60))m"
        fi
    fi
    
    # Calculate time to full (charging only)
    # Formula: time = (energy_full - energy_now) / power_now
    # Only calculate when charging, power > 0, and energy_full > 0
    # 计算充满时间（仅充电时）
    # 公式：时间 = (energy_full - energy_now) / power_now
    # 仅在充电、功耗 > 0 且 energy_full > 0 时计算
    if [ "$CHARGING" = "true" ]; then
        ENERGY_FULL=0; ENERGY_NOW=0
        # Read full capacity and current capacity
        # Try energy_* first (Wh), fallback to charge_* (mAh)
        # 读取满充容量和当前容量
        # 先尝试 energy_*（瓦时），回退到 charge_*（毫安时）
        [ -f "$BAT/energy_full" ] && ENERGY_FULL=$(cat "$BAT/energy_full")
        [ -f "$BAT/energy_now" ] && ENERGY_NOW=$(cat "$BAT/energy_now")
        [ -f "$BAT/charge_full" ] && [ "$ENERGY_FULL" = "0" ] && ENERGY_FULL=$(cat "$BAT/charge_full")
        [ -f "$BAT/charge_now" ] && [ "$ENERGY_NOW" = "0" ] && ENERGY_NOW=$(cat "$BAT/charge_now")
        
        # Calculate remaining energy needed to reach full charge
        # 计算达到满充所需的剩余能量
        if [ "$POW" -gt 0 ] 2>/dev/null && [ "$ENERGY_FULL" -gt 0 ] 2>/dev/null; then
            REMAIN=$((ENERGY_FULL - ENERGY_NOW))
            # Only calculate if there's actually remaining capacity to charge
            # 仅在确实有剩余容量需要充电时才计算
            [ "$REMAIN" -gt 0 ] 2>/dev/null && MINS=$(awk "BEGIN{printf \"%d\", $REMAIN*60/$POW}")
            # Format as "Xh Ym"
            # 格式化为"X 小时 Y 分钟"
            [ -n "$MINS" ] && [ "$MINS" -gt 0 ] 2>/dev/null && TTF="$((MINS/60))h $((MINS%60))m"
        fi
    fi
fi

# UPS fallback (#8): USB HID UPSes are driven by upowerd through hiddev and never
# appear in /sys/class/power_supply, so ask UPower over D-Bus when there's no BAT*.
# UPower names these devices ups_<native>, e.g. /org/freedesktop/UPower/devices/ups_hiddev0.
# UPS 回退（#8）：USB HID UPS 由 upowerd 通过 hiddev 驱动，不会出现在
# /sys/class/power_supply 中，因此在没有 BAT* 时通过 D-Bus 查询 UPower。
if [ -z "$BAT" ] && command -v gdbus >/dev/null 2>&1; then
    UPS=$(gdbus call --system --dest org.freedesktop.UPower --object-path /org/freedesktop/UPower \
        --method org.freedesktop.UPower.EnumerateDevices 2>/dev/null | grep -oE "/org/freedesktop/UPower/devices/ups_[A-Za-z0-9_]+" | head -n1)
    if [ -n "$UPS" ]; then
        PROPS=$(gdbus call --system --dest org.freedesktop.UPower --object-path "$UPS" \
            --method org.freedesktop.DBus.Properties.GetAll org.freedesktop.UPower.Device 2>/dev/null)
        # Extract one property's value from GVariant text, e.g. 'Percentage': <87.0>
        # 从 GVariant 文本中提取单个属性值
        upprop() { printf '%s' "$PROPS" | grep -oE "'$1': <[^>]*>" | sed -E 's/.*<(uint32 |int64 |uint64 )?//; s/>$//'; }
        if [ "$(upprop IsPresent)" = "true" ]; then
            HAS_BATTERY=true
            PCT=$(awk "BEGIN{printf \"%d\", $(upprop Percentage)+0.5}")
            # UPower states: 1 charging, 2 discharging, 3 empty, 4 fully charged,
            # 5 pending charge, 6 pending discharge
            # UPower 状态：1 充电、2 放电、3 耗尽、4 充满、5 等待充电、6 等待放电
            case "$(upprop State)" in
                1) STATUS="Charging"; CHARGING=true ;;
                2|3) STATUS="Discharging" ;;
                4) STATUS="Full" ;;
                5|6) STATUS="Not charging" ;;
            esac
            # A UPS is on mains unless it is running from its battery
            # 除非 UPS 正在使用电池供电，否则视为市电在线
            [ "$STATUS" != "Discharging" ] && AC_ON=true
            WATTS=$(awk "BEGIN{printf \"%.2f\", $(upprop EnergyRate)+0}")
            DCAP=$(awk "BEGIN{printf \"%d\", $(upprop EnergyFullDesign)*1000000}")   # Wh → µWh
            FCAP=$(awk "BEGIN{printf \"%d\", $(upprop EnergyFull)*1000000}")
            RAW_TEMP=$(upprop Temperature)
            awk "BEGIN{exit !($RAW_TEMP > 0)}" && TEMP=$(awk "BEGIN{printf \"%.1f\", $RAW_TEMP}")
            RAW_CYCLES=$(upprop ChargeCycles)
            [ "$RAW_CYCLES" -gt 0 ] 2>/dev/null && CYCLES=$RAW_CYCLES
            # Times are in seconds; 0 means unknown / 时间单位为秒；0 表示未知
            SECS=$(upprop TimeToEmpty)
            [ "$STATUS" = "Discharging" ] && [ "$SECS" -ge 60 ] 2>/dev/null && MINS=$((SECS/60)) && TTE="$((MINS/60))h $((MINS%60))m"
            SECS=$(upprop TimeToFull)
            [ "$CHARGING" = "true" ] && [ "$SECS" -ge 60 ] 2>/dev/null && MINS=$((SECS/60)) && TTF="$((MINS/60))h $((MINS%60))m"
        fi
    fi
fi

# Read both RAPL domains — QML picks which one to display based on user config.
for d in /sys/class/powercap/intel-rapl:*/; do
    [ -d "$d" ] || continue
    n=$(cat "$d/name" 2>/dev/null)
    case "$n" in
        psys)
            if [ -r "$d/energy_uj" ]; then
                PSYS_ENERGY=$(cat "$d/energy_uj")
                [ -f "$d/max_energy_range_uj" ] && PSYS_MAX=$(cat "$d/max_energy_range_uj")
                PSYS_STATUS="ok"
            else
                PSYS_STATUS="locked"
            fi
            ;;
        package-*)
            # Take the first package domain (typically package-0). On dual-socket boxes
            # we'd ideally sum, but plasmoids overwhelmingly run on single-socket clients.
            if [ "$PKG_STATUS" != "ok" ]; then
                if [ -r "$d/energy_uj" ]; then
                    PKG_ENERGY=$(cat "$d/energy_uj")
                    [ -f "$d/max_energy_range_uj" ] && PKG_MAX=$(cat "$d/max_energy_range_uj")
                    PKG_STATUS="ok"
                else
                    PKG_STATUS="locked"
                fi
            fi
            ;;
    esac
done

# Read AC adapter online status (1 = plugged in, 0 = unplugged)
# This is a separate check from battery status to detect AC connection independently
# 读取电源适配器在线状态（1 = 已插入，0 = 未插入）
# 这是与电池状态分开的检查，以独立检测交流电源连接
[ -n "$AC" ] && [ -f "$AC/online" ] && [ "$(cat "$AC/online")" = "1" ] && AC_ON=true

# Get power-profiles-daemon profile information
# 获取 power-profiles-daemon 配置文件信息
PPD_PROFILE=""; PPD_AVAIL=""
# Query D-Bus with gdbus rather than powerprofilesctl (#7): powerprofilesctl is a
# Python script, and on Python 3.14 + pygobject it intermittently segfaults on
# exit. Polled every second, that becomes a steady stream of crash popups.
# 使用 gdbus 而不是 powerprofilesctl 查询 D-Bus（#7）：powerprofilesctl 是 Python
# 脚本，在 Python 3.14 + pygobject 上退出时偶发段错误，每秒轮询会导致频繁的崩溃弹窗。
if command -v gdbus >/dev/null 2>&1; then
    PPD_PROFILE=$(gdbus call --system --dest net.hadess.PowerProfiles --object-path /net/hadess/PowerProfiles --method org.freedesktop.DBus.Properties.Get net.hadess.PowerProfiles ActiveProfile 2>/dev/null | grep -oE '(performance|balanced|power-saver)')
    # Keep the daemon's order (saver → performance) for the buttons; dedupe without sorting
    # 保持守护进程的顺序（节能 → 性能）用于按钮；去重但不排序
    PPD_AVAIL=$(gdbus call --system --dest net.hadess.PowerProfiles --object-path /net/hadess/PowerProfiles --method org.freedesktop.DBus.Properties.Get net.hadess.PowerProfiles Profiles 2>/dev/null | grep -oE "'(performance|balanced|power-saver)'" | tr -d "'" | awk '!seen[$0]++' | tr '\n' ',' | sed 's/,$//')
elif command -v powerprofilesctl >/dev/null 2>&1; then
    # Fallback: powerprofilesctl CLI tool / 回退：powerprofilesctl CLI 工具
    PPD_PROFILE=$(powerprofilesctl get 2>/dev/null)
    PPD_AVAIL=$(powerprofilesctl list 2>/dev/null | grep -oE '^\*?\s*(performance|balanced|power-saver):' | sed 's/[* :]//g' | tr '\n' ',' | sed 's/,$//')
fi
# Fallback to standard profiles if detection fails but service is running
# 如果检测失败但服务正在运行，回退到标准配置文件
[ -z "$PPD_AVAIL" ] && [ -n "$PPD_PROFILE" ] && PPD_AVAIL="power-saver,balanced,performance"

# TuneD profiles (tuned-adm) — use | separator since descriptions contain commas
# TuneD 配置文件（tuned-adm）— 使用 | 分隔符，因为描述包含逗号
TUNED_PROFILE=""; TUNED_AVAIL=""
if command -v tuned-adm >/dev/null 2>&1; then
    # Get currently active TuneD profile
    # 获取当前活动的 TuneD 配置文件
    TUNED_PROFILE=$(tuned-adm active 2>/dev/null | grep -oP 'Current active profile: \K.*' || true)
    # List all available TuneD profiles
    # 列出所有可用的 TuneD 配置文件
    TUNED_AVAIL=$(tuned-adm list 2>/dev/null | grep '^- ' | sed 's/^- //' | tr '\n' '|' | sed 's/|$//' || true)
fi

# Output all collected data as a JSON object
# 将所有收集的数据作为 JSON 对象输出
# This JSON is parsed by the QML executable DataSource in main.qml
# 此 JSON 由 main.qml 中的 QML executable DataSource 解析
# Monotonic-ish wall-clock seconds with microseconds — used by QML to compute
# Δenergy / Δt for a watt reading from the RAPL counter.
NOW_TS=$(awk 'BEGIN{srand(); printf "%.6f", systime() + (rand()*0)}' 2>/dev/null)
[ -z "$NOW_TS" ] && NOW_TS=$(date +%s)
# date with %N (nanoseconds) is GNU-specific but ubiquitous on Linux desktops
NOW_TS=$(date +%s.%N 2>/dev/null || echo "$NOW_TS")

echo "{\"battery_pct\": $PCT, \"power_watts\": $WATTS, \"charging\": $CHARGING, \"ac_online\": $AC_ON, \"status\": \"$STATUS\", \"time_to_empty\": \"$TTE\", \"time_to_full\": \"$TTF\", \"design_capacity\": $DCAP, \"full_capacity\": $FCAP, \"cycle_count\": $CYCLES, \"temp_celsius\": $TEMP, \"has_battery\": $HAS_BATTERY, \"psys_energy_uj\": $PSYS_ENERGY, \"psys_max_uj\": $PSYS_MAX, \"psys_status\": \"$PSYS_STATUS\", \"pkg_energy_uj\": $PKG_ENERGY, \"pkg_max_uj\": $PKG_MAX, \"pkg_status\": \"$PKG_STATUS\", \"poll_ts\": $NOW_TS, \"power_profile\": \"$PPD_PROFILE\", \"profiles_available\": \"$PPD_AVAIL\", \"tuned_profile\": \"$TUNED_PROFILE\", \"tuned_available\": \"$TUNED_AVAIL\"}"
