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
#   - powerprofilesctl / tuned-adm - Power management profiles / 电源管理配置文件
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
if command -v powerprofilesctl >/dev/null 2>&1; then
    # Use powerprofilesctl CLI tool (preferred method)
    # powerprofilesctl is a Python script, so it carries the same interpreter
    # start-up hang risk documented in the TuneD block below — hence timeout.
    # 使用 powerprofilesctl CLI 工具（首选方法）
    # powerprofilesctl 是 Python 脚本，与下方 TuneD 部分记录的解释器启动挂起风险相同，故加超时。
    PPD_PROFILE=$(timeout 3 powerprofilesctl get 2>/dev/null)
    PPD_AVAIL=$(timeout 3 powerprofilesctl list 2>/dev/null | grep -oE '^\*?\s*(performance|balanced|power-saver):' | sed 's/[* :]//g' | tr '\n' ',' | sed 's/,$//')
    # Fallback to standard profiles if detection fails but service is running
    # 如果检测失败但服务正在运行，回退到标准配置文件
    [ -z "$PPD_AVAIL" ] && [ -n "$PPD_PROFILE" ] && PPD_AVAIL="power-saver,balanced,performance"
elif command -v gdbus >/dev/null 2>&1; then
    # Use D-Bus directly via gdbus (fallback method)
    # 通过 gdbus 直接使用 D-Bus（回退方法）
    # timeout guards against a hung or unresponsive system bus / 超时可防止系统总线无响应时挂起
    PPD_PROFILE=$(timeout 3 gdbus call --system --dest net.hadess.PowerProfiles --object-path /net/hadess/PowerProfiles --method org.freedesktop.DBus.Properties.Get net.hadess.PowerProfiles ActiveProfile 2>/dev/null | grep -oE '(performance|balanced|power-saver)')
    PPD_AVAIL=$(timeout 3 gdbus call --system --dest net.hadess.PowerProfiles --object-path /net/hadess/PowerProfiles --method org.freedesktop.DBus.Properties.Get net.hadess.PowerProfiles Profiles 2>/dev/null | grep -oE '(performance|balanced|power-saver)' | sort -u | tr '\n' ',' | sed 's/,$//')
    # Fallback to standard profiles if detection fails but service is running
    # 如果检测失败但服务正在运行，回退到标准配置文件
    [ -z "$PPD_AVAIL" ] && [ -n "$PPD_PROFILE" ] && PPD_AVAIL="power-saver,balanced,performance"
fi

# TuneD profiles — use | separator since descriptions contain commas
# TuneD 配置文件 — 使用 | 分隔符，因为描述包含逗号
#
# Prefer the D-Bus API over shelling out to tuned-adm. tuned-adm spawns a Python
# interpreter on every poll, and its PyGObject import can live-lock inside
# CPython's cyclic GC (observed on Fedora 44 / python 3.14.6 / pygobject 3.56.3),
# pinning a core until killed. busctl is a C binary and cannot hit that path.
# tuned-adm is kept as a timeout-guarded fallback because it still works when the
# daemon runs with --no-dbus or enable_dbus=0, which busctl cannot cover.
# 优先使用 D-Bus API 而非调用 tuned-adm：tuned-adm 每次轮询都会启动一个 Python
# 解释器，其 PyGObject 导入可能在 CPython 循环垃圾回收中活锁，占满一个核心。
# busctl 是 C 程序，不存在此问题；保留 tuned-adm 作为带超时的回退方案。
TUNED_PROFILE=""; TUNED_AVAIL=""
TUNED_DEST="com.redhat.tuned"; TUNED_OBJ="/Tuned"; TUNED_IFACE="com.redhat.tuned.control"

if command -v busctl >/dev/null 2>&1; then
    # active_profile returns: s "balanced"
    # active_profile 返回：s "balanced"
    TUNED_PROFILE=$(timeout 3 busctl --system call "$TUNED_DEST" "$TUNED_OBJ" "$TUNED_IFACE" \
        active_profile 2>/dev/null | sed -n 's/^s "\(.*\)"$/\1/p')
    # profiles2 returns a(ss) — (name, description) pairs, all on one line. Re-emit as
    # "name  - description" so the two-space-dash format main.qml expects is unchanged.
    # profiles2 返回 a(ss) —（名称，描述）对，全部在一行。重新格式化为
    # "name  - description"，以保持 main.qml 所需的双空格短横线格式不变。
    TUNED_AVAIL=$(timeout 3 busctl --system call "$TUNED_DEST" "$TUNED_OBJ" "$TUNED_IFACE" \
        profiles2 2>/dev/null | grep -o '"[^"]*"' | sed 's/^"//; s/"$//' \
        | awk 'NR%2{name=$0; next} {printf "%s  - %s|", name, $0}' | sed 's/|$//')
fi

# Fall back to tuned-adm only if D-Bus gave us nothing. timeout bounds the GC
# live-lock described above to 3s instead of an unbounded spin.
#
# Every external command in this script is capped at 3s. Worst case is 6 sequential
# stalls (2 power-profiles + 2 busctl + 2 tuned-adm) = 18s, which is deliberately
# under the outer `timeout` main.qml wraps this script in — so even with every power
# daemon hung, the script still emits valid JSON and the battery/RAPL readings
# (plain sysfs reads) survive. Raise the outer ceiling if you raise these.
# 仅当 D-Bus 无返回时回退到 tuned-adm；timeout 将上述活锁限制在 3 秒内。
# 本脚本所有外部命令均限制为 3 秒，最坏情况为 6 次串行阻塞 = 18 秒，
# 刻意低于 main.qml 施加的外层超时，以确保仍能输出有效 JSON。
if command -v tuned-adm >/dev/null 2>&1; then
    [ -z "$TUNED_PROFILE" ] && TUNED_PROFILE=$(timeout 3 tuned-adm active 2>/dev/null \
        | grep -oP 'Current active profile: \K.*' || true)
    [ -z "$TUNED_AVAIL" ] && TUNED_AVAIL=$(timeout 3 tuned-adm list 2>/dev/null \
        | grep '^- ' | sed 's/^- //' | tr '\n' '|' | sed 's/|$//' || true)
fi

# Strip characters that would break the JSON string literals emitted below.
# 移除会破坏下方 JSON 字符串字面量的字符。
TUNED_PROFILE=$(printf '%s' "$TUNED_PROFILE" | tr -d '"\\')
TUNED_AVAIL=$(printf '%s' "$TUNED_AVAIL" | tr -d '"\\')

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
