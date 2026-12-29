#!/bin/bash

# ================ AX6600 初始化：访客网络 + 无线配置 =======================================
#
# 访客网络部分：
#   - 独立网段 10.0.9.1/24，桥 br-guest（AP 自己的 dnsmasq，租期 2h）
#   - 可以正常上网（经 AP 做 SNAT，从 br-lan 出去）
#   - 无法访问家庭主网 10.0.0.0/24（主路由 10.0.0.254 / 旁路由 10.0.0.253 /
#     AP 管理 10.0.0.252 / NAS / 电脑等都在这个段里）
#   - 访客之间互相隔离
#
# 无线部分：
#   - radio0 / 5.8G : JDC_Guest     149 VHT80  sae-mixed（绑到 guest 网络，访客专用，隔离）
#   - radio1 / 2.4G : MX-SmartHome  11  HE40   psk2+ccmp + wifinet3 AX6600（lan）
#   - radio2 / 5.2G : AX6600_5G     44  HE160  sae-mixed（lan）
#
# 适用于 ImmortalWrt / OpenWrt 23.05+（fw4），放在 /etc/uci-defaults 下首次开机执行。
# =======================================================

GUEST_BR='br-guest'
GUEST_IP='10.0.9.1'
GUEST_NETMASK='255.255.255.0'
HOME_NET='10.0.0.0/24'

# 一次性判断：已初始化过就跳过（需要重跑时 rm /etc/config/.ax6600_init_done）
if [ -f /etc/config/.ax6600_init_done ]; then
    echo "检测到 /etc/config/.ax6600_init_done，已初始化过，跳过（rm /etc/config/.ax6600_init_done 可强制重跑）"
    exit 0
fi

# ================ 1. 访客接口 10.0.9.1/24 =======================================
uci set network.guest=interface
uci set network.guest.proto='static'
uci set network.guest.device="$GUEST_BR"
uci set network.guest.ipaddr="$GUEST_IP"
uci set network.guest.netmask="$GUEST_NETMASK"
uci -q delete network.guest.ip6assign

# 空桥：只有无线接口会加入，需要 bridge_empty 才会被 netifd 创建
uci set network.guest_dev=device
uci set network.guest_dev.name="$GUEST_BR"
uci set network.guest_dev.type='bridge'
uci set network.guest_dev.bridge_empty='1'

# ================ 2. 访客 DHCP（短租期，关闭 IPv6 分配） =======================================
# 纯 AP 可能把 dnsmasq 关了，访客要拿地址必须启用它
if uci -q get dhcp.@dnsmasq[0] >/dev/null 2>&1; then
    uci set dhcp.@dnsmasq[0].disabled='0'
fi

uci set dhcp.guest=dhcp
uci set dhcp.guest.interface='guest'
# 新版 dnsmasq init 里 dhcpv4 缺省值就是 disabled，必须显式设为 server 才会生成 dhcp-range
uci set dhcp.guest.dhcpv4='server'
uci set dhcp.guest.start='50'
uci set dhcp.guest.limit='10'
uci set dhcp.guest.leasetime='2h'
# force：即使 guest 接口当时尚未 up，dnsmasq 也强制为该段生成 dhcp-range，
# 否则 dnsmasq 若在 br-guest 就绪前重启会忽略整个 guest 段（手机拿不到地址）
uci set dhcp.guest.force='1'
uci set dhcp.guest.netmask='255.255.255.0'
uci set dhcp.guest.ra='disabled'
uci set dhcp.guest.dhcpv6='disabled'
uci set dhcp.guest.ndp='disabled'

# ================ 3. 防火墙（fw4） =======================================

# 3.1 在 lan zone 开启 masq：
#     访客流量出接口是 br-lan（属于 lan zone），fw4 的 zone masq 按出接口所在
#     zone 生效，所以必须开在 lan 上，而不是 guest 上
LAN_ZONE="$(uci show firewall | sed -n "s/^firewall\.\([^=]*\)\.name='lan'\$/\1/p" | head -n 1)"
if [ -n "$LAN_ZONE" ]; then
    uci set "firewall.${LAN_ZONE}.masq=1"
else
    echo "警告：未找到 name=lan 的 firewall zone，未开启 lan masq，访客将无法上网"
fi

# 3.2 guest zone：本机服务默认拒绝（仅放行下面的 DHCP/DNS），转发默认拒绝
uci set firewall.guest_zone=zone
uci set firewall.guest_zone.name='guest'
uci set firewall.guest_zone.network='guest'
uci set firewall.guest_zone.input='REJECT'
uci set firewall.guest_zone.output='ACCEPT'
uci set firewall.guest_zone.forward='REJECT'
uci set firewall.guest_zone.mtu_fix='1'

# 3.3 放行访客获取地址和 DNS（AP 自身 dnsmasq）
uci set firewall.guest_rule_dhcp=rule
uci set firewall.guest_rule_dhcp.name='Guest-Allow-DHCP-DNS'
uci set firewall.guest_rule_dhcp.src='guest'
uci set firewall.guest_rule_dhcp.proto='udp'
uci set firewall.guest_rule_dhcp.dest_port='53 67'
uci set firewall.guest_rule_dhcp.target='ACCEPT'

uci set firewall.guest_rule_dns_tcp=rule
uci set firewall.guest_rule_dns_tcp.name='Guest-Allow-DNS-TCP'
uci set firewall.guest_rule_dns_tcp.src='guest'
uci set firewall.guest_rule_dns_tcp.proto='tcp'
uci set firewall.guest_rule_dns_tcp.dest_port='53'
uci set firewall.guest_rule_dns_tcp.target='ACCEPT'

# 3.4 拒绝访客访问家庭主网段（NAS/电脑/主路由/旁路由/AP 管理地址都在这个段里）
uci set firewall.guest_rule_block_home=rule
uci set firewall.guest_rule_block_home.name='Guest-Block-Home'
uci set firewall.guest_rule_block_home.src='guest'
uci set firewall.guest_rule_block_home.dest='lan'
uci set firewall.guest_rule_block_home.proto='all'
uci set firewall.guest_rule_block_home.dest_ip="$HOME_NET"
uci set firewall.guest_rule_block_home.target='REJECT'

# 3.5 放行其余目的地址（公网），必须排在 Block-Home 之后
uci set firewall.guest_rule_allow_internet=rule
uci set firewall.guest_rule_allow_internet.name='Guest-Allow-Internet'
uci set firewall.guest_rule_allow_internet.src='guest'
uci set firewall.guest_rule_allow_internet.dest='lan'
uci set firewall.guest_rule_allow_internet.proto='all'
uci set firewall.guest_rule_allow_internet.dest_ip='0.0.0.0/0'
uci set firewall.guest_rule_allow_internet.target='ACCEPT'

# 3.6 仅当本机改作主路由（出网走 wan zone，而不是经 br-lan 转给上游）时启用：
# uci set firewall.guest_rule_allow_wan=rule
# uci set firewall.guest_rule_allow_wan.name='Guest-Allow-WAN'
# uci set firewall.guest_rule_allow_wan.src='guest'
# uci set firewall.guest_rule_allow_wan.dest='wan'
# uci set firewall.guest_rule_allow_wan.proto='all'
# uci set firewall.guest_rule_allow_wan.target='ACCEPT'

# ================ 4. 无线配置 =======================================

# 配置文件不存在则直接让系统按硬件生成默认配置（含 radio0/radio1/radio2 骨架）
if [ ! -f /etc/config/wireless ]; then
    echo "/etc/config/wireless 不存在，执行 wifi config 生成默认配置…"
    wifi config || { echo "错误：wifi config 执行失败，中止"; uci revert network 2>/dev/null; uci revert dhcp 2>/dev/null; uci revert firewall 2>/dev/null; exit 1; }
fi

# 检查 radio 与 default_radio 是否存在（由 wifi config 生成）
check_radio() {
    local radio=$1
    if ! uci -q get "wireless.radio${radio}" >/dev/null 2>&1; then
        echo "错误：wireless.radio${radio} 不存在，当前配置可能不是本机生成的，或 radio 编号发生变化"
        return 1
    fi
    if ! uci -q get "wireless.default_radio${radio}" >/dev/null 2>&1; then
        echo "错误：wireless.default_radio${radio} 不存在，无法配置默认 SSID"
        return 1
    fi
    return 0
}

# 打印当前识别到的 radio，便于对照
echo "当前无线配置中的 radio："
uci show wireless | grep -E '^wireless\.radio[0-9]+(\.band|\.channel|\.path)?=' || true

# 配置SSID信息
configure_wifi() {
    local radio=$1
    local channel=$2
    local htmode=$3
    local txpower=$4
    local ssid=$5
    local key=$6
    local encryption=$7

    check_radio "$radio" || return 1

    # 无需设置 band，系统自动推断
    uci batch <<EOC || return 1
set wireless.radio${radio}.channel="${channel}"
set wireless.radio${radio}.htmode="${htmode}"
set wireless.radio${radio}.mu_beamformer='1'
set wireless.radio${radio}.country='US'
set wireless.radio${radio}.txpower="${txpower}"
set wireless.radio${radio}.cell_density='0'
set wireless.radio${radio}.disabled='0'

set wireless.default_radio${radio}.ssid="${ssid}"
set wireless.default_radio${radio}.encryption="${encryption}"
set wireless.default_radio${radio}.key="${key}"
set wireless.default_radio${radio}.time_advertisement='2'
set wireless.default_radio${radio}.time_zone='CST-8'
set wireless.default_radio${radio}.wnm_sleep_mode='1'
set wireless.default_radio${radio}.wnm_sleep_mode_no_keys='1'
EOC

    # 特殊加密设置
    if [ "$encryption" = "sae-mixed" ]; then
        uci set wireless.default_radio${radio}.ocv='0'
        uci set wireless.default_radio${radio}.disassoc_low_ack='0'
    fi
}

# 配置无线接口
#            接口顺序    信道     HT频宽      功率      SSID               密码            加密方式
fail=0
configure_wifi 0      149     'VHT80'      24     'JDC_Guest'       '123456789'     'sae-mixed' || fail=1
configure_wifi 1      11      'HE40'       24     'MX-SmartHome'    '123456789'     'psk2+ccmp' || fail=1
configure_wifi 2      44      'HE160'     24     'AX6600_5G'       '123456789'     'sae-mixed' || fail=1

# 只要有一个 radio 检测失败就中止：撤销所有未提交的改动，不创建标记
if [ "$fail" -ne 0 ]; then
    echo "有 radio 检测失败，已中止，正在撤销未提交的改动…"
    uci revert wireless 2>/dev/null
    uci revert network 2>/dev/null
    uci revert dhcp 2>/dev/null
    uci revert firewall 2>/dev/null
    exit 1
fi

# radio1 第二个 SSID（AX6600）的 SSID、密码、加密方式
EXTRA_SSID='AX6600'
EXTRA_KEY='123456789'
EXTRA_ENCRYPTION='psk2+ccmp'

# 添加 radio1 的第二个接口
check_radio 1 || { echo "radio1 不存在，中止"; exit 1; }
uci set wireless.wifinet3=wifi-iface
uci set wireless.wifinet3.device='radio1'
uci set wireless.wifinet3.mode='ap'
uci set wireless.wifinet3.network='lan'
uci set wireless.wifinet3.ssid="$EXTRA_SSID"
uci set wireless.wifinet3.encryption="$EXTRA_ENCRYPTION"
uci set wireless.wifinet3.key="$EXTRA_KEY"
uci set wireless.wifinet3.time_advertisement='2'
uci set wireless.wifinet3.time_zone='CST-8'
uci set wireless.wifinet3.wnm_sleep_mode='1'
uci set wireless.wifinet3.wnm_sleep_mode_no_keys='1'
uci set wireless.wifinet3.disassoc_low_ack='0'

# 访客 SSID：JDC_Guest（radio0 / 5.8G）绑到 guest 网络，并做二层隔离
uci set wireless.default_radio0.network='guest'
uci set wireless.default_radio0.isolate='1'

# ================ 5. 提交并生效 =======================================
uci commit network
uci commit dhcp
uci commit firewall
uci commit wireless
touch /etc/config/.ax6600_init_done

/etc/init.d/dnsmasq enable 2>/dev/null || true
/etc/init.d/firewall enable 2>/dev/null || true
/etc/init.d/network reload 2>/dev/null || true

# network reload 是异步的：等 br-guest 拿到 10.0.9.1 再重启 dnsmasq
# （仅在 netifd 已运行时等待；首次开机 uci-defaults 阶段 netifd 还没启动，跳过等待）
if pidof netifd >/dev/null 2>&1; then
    i=0
    while [ "$i" -lt 10 ]; do
        ip -4 addr show "$GUEST_BR" 2>/dev/null | grep -qF "inet ${GUEST_IP}/" && break
        sleep 1
        i=$((i + 1))
    done
fi

/etc/init.d/dnsmasq restart 2>/dev/null || true
/etc/init.d/firewall restart 2>/dev/null || true
wifi reload 2>/dev/null || true

# 输出结果供确认
echo "访客接口状态："
ip -4 addr show "$GUEST_BR" 2>/dev/null || echo "  $GUEST_BR 尚未创建（重启或 network 服务启动后生效）"
echo "防火墙 guest 相关规则："
nft list ruleset 2>/dev/null | grep -iE 'guest' | head -20 || true
sleep 3
echo "无线接口状态："
iw dev | grep -E 'Interface|ssid|channel' || true
# =======================================================
