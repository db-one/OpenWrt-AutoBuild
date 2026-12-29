
#!/bin/bash

# 设置屏幕定时开关
sed -i '/athena_led/d' /etc/crontabs/root
echo '30 6 * * * uci set athena_led.config.lightLevel="3" && uci commit athena_led && /etc/init.d/athena_led reload && logger "屏幕亮度设置"' >> /etc/crontabs/root
echo '0 22 * * * uci set athena_led.config.lightLevel="1" && uci commit athena_led && /etc/init.d/athena_led reload && logger "屏幕亮度设置"' >> /etc/crontabs/root
crontab /etc/crontabs/root
# 设置屏幕配置
uci set athena_led.config.enable="1"
uci set athena_led.config.lightLevel="3"
uci set athena_led.config.option="timeBlink"
uci commit athena_led
/etc/init.d/athena_led restart

# 软件源设置
cat << EOF > "/etc/opkg/distfeeds.conf"
src/gz openwrt_base https://downloads.immortalwrt.org/releases/24.10-SNAPSHOT/packages/aarch64_cortex-a53/base/
src/gz openwrt_luci https://downloads.immortalwrt.org/releases/24.10-SNAPSHOT/packages/aarch64_cortex-a53/luci/
src/gz openwrt_packages https://downloads.immortalwrt.org/releases/24.10-SNAPSHOT/packages/aarch64_cortex-a53/packages
src/gz openwrt_routing https://downloads.immortalwrt.org/releases/24.10-SNAPSHOT/packages/aarch64_cortex-a53/routing
src/gz openwrt_telephony https://downloads.immortalwrt.org/releases/24.10-SNAPSHOT/packages/aarch64_cortex-a53/telephony
EOF

# 指示灯定义
if grep -q '^config led' /etc/config/system; then
	awk '/^[ \t]*config[ \t]/ { skip = ($0 ~ /^[ \t]*config[ \t]+led([ \t]|$)/) } !skip { print }' \
		/etc/config/system > /etc/config/system.new && mv /etc/config/system.new /etc/config/system
fi

# 指示灯定义

    cat >> "/etc/config/system" << 'EOF'
config led
	option name 'LAN'
	option sysfs 'green:status'
	option trigger 'netdev'
	option dev 'br-lan'
	list mode 'tx'
	list mode 'rx'

config led
	option name 'Red Off'
	option sysfs 'red:status'
	option trigger 'none'
	option default '0'

config led
	option name 'Blue Off'
	option sysfs 'blue:status'
	option trigger 'timer'
	option delayon '100'
	option delayoff '1500'
EOF

# 重新载入led配置
/etc/init.d/led reload



