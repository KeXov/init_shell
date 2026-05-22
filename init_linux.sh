#!/usr/bin/env bash

set -uo pipefail

IFS=$'\n\t'

readonly SCRIPT_NAME="Linux Init Script"
readonly SCRIPT_VERSION="3.0.0"

readonly COLOR_RED='\033[0;31m'
readonly COLOR_GREEN='\033[0;32m'
readonly COLOR_YELLOW='\033[1;33m'
readonly COLOR_BLUE='\033[0;34m'
readonly COLOR_CYAN='\033[0;36m'
readonly COLOR_NC='\033[0m'

readonly MARKER_PREFIX="# INIT_SCRIPT_MANAGED"

DISTRO_ID=""
DISTRO_VERSION=""
DISTRO_VERSION_ID=""
DISTRO_CODENAME=""
DISTRO_NAME=""
DISTRO_ID_LIKE=""
PKG_MANAGER=""

STATUS_SSH=""
STATUS_MIRROR=""
STATUS_DOCKER=""

TEMP_FILES=()

cleanup() {
    for file in "${TEMP_FILES[@]:-}"; do
        [[ -f "$file" ]] && rm -f "$file"
    done
}

trap cleanup EXIT

log_info() {
    echo -e "${COLOR_GREEN}[INFO]${COLOR_NC} $*"
}

log_warn() {
    echo -e "${COLOR_YELLOW}[WARN]${COLOR_NC} $*"
}

log_error() {
    echo -e "${COLOR_RED}[ERROR]${COLOR_NC} $*" >&2
}

log_done() {
    log_info "✓ $*"
}

log_skip() {
    log_info "✓ 跳过: $*"
}

log_step() {
    echo ""
    echo -e "${COLOR_BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${COLOR_NC}"
    echo -e "${COLOR_BLUE}  $1${COLOR_NC}"
    echo -e "${COLOR_BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${COLOR_NC}"
    echo ""
}

print_line() {
    echo -e "${COLOR_CYAN}────────────────────────────────────────${COLOR_NC}"
}

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

create_temp_file() {
    local tmp
    tmp=$(mktemp)

    TEMP_FILES+=("$tmp")

    echo "$tmp"
}

confirm() {
    local prompt="$1"
    local default="${2:-n}"
    local choice=""

    if [[ "$default" == "y" ]]; then
        read -r -p "$prompt [Y/n]: " choice || true

        [[ -z "$choice" || "$choice" =~ ^[Yy]$ ]]

    else
        read -r -p "$prompt [y/N]: " choice || true

        [[ "$choice" =~ ^[Yy]$ ]]
    fi
}

backup_file() {
    local file="$1"

    [[ ! -f "$file" ]] && return 0

    local timestamp
    timestamp=$(date +%Y%m%d_%H%M%S)

    local backup_file="${file}.bak.${timestamp}"

    if cp -a "$file" "$backup_file"; then
        log_done "备份: $backup_file"
    else
        log_error "备份失败: $file"
        return 1
    fi
}

check_network() {
    curl -fsSL --connect-timeout 5 \
        https://mirrors.tuna.tsinghua.edu.cn \
        >/dev/null 2>&1
}

restart_service() {
    local service="$1"
    local fallback="${2:-}"

    if command_exists systemctl; then

        if systemctl restart "$service" >/dev/null 2>&1; then
            return 0
        fi

        if [[ -n "$fallback" ]]; then
            systemctl restart "$fallback" >/dev/null 2>&1 && return 0
        fi
    fi

    if command_exists service; then

        if service "$service" restart >/dev/null 2>&1; then
            return 0
        fi

        if [[ -n "$fallback" ]]; then
            service "$fallback" restart >/dev/null 2>&1 && return 0
        fi
    fi

    return 1
}

check_root() {
    if [[ $EUID -ne 0 ]]; then
        log_error "请使用 root 权限运行"

        echo ""
        echo "sudo bash $0"
        echo ""

        exit 1
    fi
}

get_distro_info() {
    if [[ ! -f /etc/os-release ]]; then
        log_error "无法识别系统"
        exit 1
    fi

    . /etc/os-release

    DISTRO_ID="${ID:-}"
    DISTRO_VERSION_ID="${VERSION_ID:-rolling}"
    DISTRO_NAME="${PRETTY_NAME:-Unknown}"
    DISTRO_ID_LIKE="${ID_LIKE:-}"
    DISTRO_VERSION="${DISTRO_VERSION_ID%%.*}"

    if command_exists lsb_release; then
        DISTRO_CODENAME=$(lsb_release -cs 2>/dev/null || true)
    fi

    if [[ -z "${DISTRO_CODENAME:-}" ]]; then
        DISTRO_CODENAME="${VERSION_CODENAME:-}"
    fi
}

is_debian_family() {
    [[ "$DISTRO_ID" == "ubuntu" || \
       "$DISTRO_ID" == "debian" || \
       "$DISTRO_ID_LIKE" =~ debian ]]
}

is_redhat_family() {
    [[ "$DISTRO_ID" == "centos" || \
       "$DISTRO_ID" == "rocky" || \
       "$DISTRO_ID" == "almalinux" || \
       "$DISTRO_ID" == "rhel" || \
       "$DISTRO_ID_LIKE" =~ rhel ]]
}

is_arch_family() {
    [[ "$DISTRO_ID" == "arch" || \
       "$DISTRO_ID" == "manjaro" || \
       "$DISTRO_ID_LIKE" =~ arch ]]
}

get_pkg_manager() {
    if is_debian_family; then

        PKG_MANAGER="apt"

    elif is_redhat_family; then

        if command_exists dnf; then
            PKG_MANAGER="dnf"
        else
            PKG_MANAGER="yum"
        fi

    elif is_arch_family; then

        PKG_MANAGER="pacman"

    else
        log_error "不支持的发行版: $DISTRO_ID"
        exit 1
    fi
}

check_ssh_status() {
    local sshd_config="/etc/ssh/sshd_config"

    if [[ ! -f "$sshd_config" ]]; then
        STATUS_SSH="未安装"
        return
    fi

    if grep -qE \
        "^[[:space:]]*PermitRootLogin[[:space:]]+yes" \
        "$sshd_config" \
        2>/dev/null; then

        STATUS_SSH="已配置"

    else
        STATUS_SSH="未配置"
    fi
}

check_mirror_status() {
    local configured=false

    if is_debian_family; then

        grep -RqsF "$MARKER_PREFIX" /etc/apt 2>/dev/null \
            && configured=true

    elif is_redhat_family; then

        grep -RqsF "$MARKER_PREFIX" /etc/yum.repos.d 2>/dev/null \
            && configured=true

    elif is_arch_family; then

        grep -qF "$MARKER_PREFIX" \
            /etc/pacman.d/mirrorlist \
            2>/dev/null \
            && configured=true
    fi

    if [[ "$configured" == true ]]; then
        STATUS_MIRROR="已配置"
    else
        STATUS_MIRROR="未配置"
    fi
}

check_docker_status() {
    if command_exists docker; then
        STATUS_DOCKER="已安装"
    else
        STATUS_DOCKER="未安装"
    fi
}

check_all_status() {
    check_ssh_status
    check_mirror_status
    check_docker_status
}

show_banner() {
    clear

    echo ""
    echo -e "${COLOR_CYAN}========================================${COLOR_NC}"
    echo -e "${COLOR_CYAN}  Linux 服务器初始化工具 v${SCRIPT_VERSION}${COLOR_NC}"
    echo -e "${COLOR_CYAN}========================================${COLOR_NC}"
    echo ""
}

show_system_info() {
    echo -e "${COLOR_BLUE}【系统信息】${COLOR_NC}"

    print_line

    echo -e "  系统:     ${COLOR_GREEN}$DISTRO_NAME${COLOR_NC}"
    echo -e "  ID:       ${COLOR_GREEN}$DISTRO_ID${COLOR_NC}"
    echo -e "  版本:     ${COLOR_GREEN}$DISTRO_VERSION_ID${COLOR_NC}"
    echo -e "  包管理器: ${COLOR_GREEN}$PKG_MANAGER${COLOR_NC}"

    print_line
    echo ""
}

show_status() {
    echo -e "${COLOR_BLUE}【功能状态】${COLOR_NC}"

    print_line

    echo -e "  [1] SSH         ${COLOR_GREEN}$STATUS_SSH${COLOR_NC}"
    echo -e "  [2] 软件源      ${COLOR_GREEN}$STATUS_MIRROR${COLOR_NC}"
    echo -e "  [3] Docker      ${COLOR_GREEN}$STATUS_DOCKER${COLOR_NC}"

    print_line
    echo ""
}

show_main_menu() {
    echo -e "${COLOR_BLUE}【操作菜单】${COLOR_NC}"

    print_line

    echo -e "  ${COLOR_CYAN}[1]${COLOR_NC} 配置 SSH"
    echo -e "  ${COLOR_CYAN}[2]${COLOR_NC} 配置软件源"
    echo -e "  ${COLOR_CYAN}[3]${COLOR_NC} 安装 Docker"
    echo -e "  ${COLOR_CYAN}[4]${COLOR_NC} 一键初始化"
    echo -e "  ${COLOR_CYAN}[5]${COLOR_NC} 刷新状态"
    echo -e "  ${COLOR_CYAN}[0]${COLOR_NC} 退出"

    print_line
    echo ""
}

validate_sshd_config() {
    local config="$1"

    if command_exists sshd; then
        sshd -t -f "$config"
    else
        return 0
    fi
}

append_or_replace_sshd_option() {
    local file="$1"
    local key="$2"
    local value="$3"

    sed -ri "/^[#[:space:]]*${key}[[:space:]]+/d" "$file"

    echo "${key} ${value}" >> "$file"
}

configure_ssh() {
    log_step "配置 SSH"

    local sshd_config="/etc/ssh/sshd_config"

    if [[ ! -f "$sshd_config" ]]; then
        log_warn "未安装 SSH"
        return
    fi

    backup_file "$sshd_config" || return 1

    local tmp
    tmp=$(create_temp_file)

    cp "$sshd_config" "$tmp"

    append_or_replace_sshd_option \
        "$tmp" \
        "PermitRootLogin" \
        "yes"

    append_or_replace_sshd_option \
        "$tmp" \
        "PubkeyAuthentication" \
        "yes"

    append_or_replace_sshd_option \
        "$tmp" \
        "PermitEmptyPasswords" \
        "no"

    append_or_replace_sshd_option \
        "$tmp" \
        "MaxAuthTries" \
        "3"

    if confirm "禁用 SSH 密码登录？" "n"; then

        if [[ -f /root/.ssh/authorized_keys ]]; then

            append_or_replace_sshd_option \
                "$tmp" \
                "PasswordAuthentication" \
                "no"

        else
            log_warn "未检测到 authorized_keys"
            log_warn "跳过禁用密码登录"
        fi
    fi

    if ! validate_sshd_config "$tmp"; then
        log_error "SSH 配置校验失败"
        return 1
    fi

    cp "$tmp" "$sshd_config"

    chmod 600 "$sshd_config"

    if restart_service sshd ssh; then
        log_done "SSH 服务已重启"
    else
        log_warn "请手动重启 SSH"
    fi

    log_done "SSH 配置完成"
}

get_mirror_url() {
    case "$1" in
        tsinghua)
            echo "https://mirrors.tuna.tsinghua.edu.cn"
            ;;
        ustc)
            echo "https://mirrors.ustc.edu.cn"
            ;;
        aliyun)
            echo "https://mirrors.aliyun.com"
            ;;
        *)
            echo ""
            ;;
    esac
}

configure_debian_apt_mirror() {
    local mirror="$1"

    local mirror_url
    mirror_url=$(get_mirror_url "$mirror")

    backup_file /etc/apt/sources.list || return 1

    cat > /etc/apt/sources.list <<EOF
# $MARKER_PREFIX

deb $mirror_url/debian/ $DISTRO_CODENAME main contrib non-free-firmware
deb $mirror_url/debian/ ${DISTRO_CODENAME}-updates main contrib non-free-firmware
deb $mirror_url/debian-security ${DISTRO_CODENAME}-security main contrib non-free-firmware
EOF

    if apt update; then
        log_done "APT 源更新完成"
    else
        log_error "APT 更新失败"
        return 1
    fi
}

configure_ubuntu_apt_mirror() {
    local mirror="$1"

    local mirror_url
    mirror_url=$(get_mirror_url "$mirror")

    local sources_file="/etc/apt/sources.list"

    if compgen -G "/etc/apt/sources.list.d/*.sources" >/dev/null; then

        sources_file="/etc/apt/sources.list.d/ubuntu.sources"

        backup_file "$sources_file" || return 1

        cat > "$sources_file" <<EOF
# $MARKER_PREFIX

Types: deb
URIs: $mirror_url/ubuntu
Suites: $DISTRO_CODENAME ${DISTRO_CODENAME}-updates ${DISTRO_CODENAME}-backports
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb
URIs: $mirror_url/ubuntu
Suites: ${DISTRO_CODENAME}-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF

    else

        backup_file "$sources_file" || return 1

        cat > "$sources_file" <<EOF
# $MARKER_PREFIX

deb $mirror_url/ubuntu/ $DISTRO_CODENAME main restricted universe multiverse
deb $mirror_url/ubuntu/ ${DISTRO_CODENAME}-updates main restricted universe multiverse
deb $mirror_url/ubuntu/ ${DISTRO_CODENAME}-backports main restricted universe multiverse
deb $mirror_url/ubuntu/ ${DISTRO_CODENAME}-security main restricted universe multiverse
EOF
    fi

    if apt update; then
        log_done "APT 源更新完成"
    else
        log_error "APT 更新失败"
        return 1
    fi
}

configure_pacman_mirror() {
    local mirrorlist="/etc/pacman.d/mirrorlist"

    backup_file "$mirrorlist" || return 1

    cat > "$mirrorlist" <<EOF
# $MARKER_PREFIX

Server = https://mirrors.tuna.tsinghua.edu.cn/archlinux/\$repo/os/\$arch
Server = https://mirrors.ustc.edu.cn/archlinux/\$repo/os/\$arch
Server = https://mirrors.aliyun.com/archlinux/\$repo/os/\$arch
EOF

    if pacman -Syy; then
        log_done "Pacman 源更新完成"
    else
        log_error "Pacman 更新失败"
        return 1
    fi
}

configure_mirror() {
    log_step "配置软件源"

    echo "1. 清华"
    echo "2. 中科大"
    echo "3. 阿里云"
    echo "4. 跳过"
    echo ""

    local choice
    local mirror=""

    read -r -p "请选择 [1-4]: " choice || true

    case "$choice" in
        1)
            mirror="tsinghua"
            ;;
        2)
            mirror="ustc"
            ;;
        3)
            mirror="aliyun"
            ;;
        *)
            return
            ;;
    esac

    if ! check_network; then
        log_warn "网络异常"
        return 1
    fi

    if is_debian_family; then

        if [[ "$DISTRO_ID" == "ubuntu" ]]; then
            configure_ubuntu_apt_mirror "$mirror"
        else
            configure_debian_apt_mirror "$mirror"
        fi

    elif is_arch_family; then

        configure_pacman_mirror

    else
        log_warn "暂未支持当前发行版"
    fi
}

install_docker() {
    log_step "安装 Docker"

    if command_exists docker; then
        log_skip "Docker 已安装"
        return
    fi

    if ! check_network; then
        log_warn "网络异常"
        return 1
    fi

    local docker_script
    docker_script=$(create_temp_file)

    if ! curl --fail --show-error --location \
        https://get.docker.com \
        -o "$docker_script"; then

        log_error "Docker 脚本下载失败"
        return 1
    fi

    if ! bash "$docker_script"; then
        log_error "Docker 安装失败"
        return 1
    fi

    if command_exists systemctl; then

        systemctl enable docker >/dev/null 2>&1 || true
        systemctl start docker >/dev/null 2>&1 || true
    fi

    if [[ -n "${SUDO_USER:-}" ]]; then

        if getent group docker >/dev/null 2>&1; then

            usermod -aG docker "$SUDO_USER"

            log_done "已加入 docker 组"
        fi
    fi

    log_done "Docker 安装完成"
}

run_all() {
    log_step "一键初始化"

    if ! confirm "确认执行全部操作？" "n"; then
        return
    fi

    configure_ssh
    configure_mirror
    install_docker

    echo ""
    echo -e "${COLOR_GREEN}初始化完成${COLOR_NC}"
    echo ""
}

main_loop() {
    while true; do

        check_all_status

        show_banner
        show_system_info
        show_status
        show_main_menu

        local choice

        read -r -p "请选择 [0-5]: " choice || true

        echo ""

        case "$choice" in
            1)
                configure_ssh
                ;;
            2)
                configure_mirror
                ;;
            3)
                install_docker
                ;;
            4)
                run_all
                ;;
            5)
                check_all_status
                ;;
            0)
                echo "Bye"
                echo ""

                exit 0
                ;;
            *)
                log_warn "无效选项"
                ;;
        esac

        echo ""

        read -r -p "按回车继续..." || true
    done
}

main() {
    check_root
    get_distro_info
    get_pkg_manager
    main_loop
}

main "$@"
