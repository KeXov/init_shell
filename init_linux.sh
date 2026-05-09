#!/bin/bash
#
# Linux 服务器初始化脚本
# 兼容: Ubuntu / Debian / CentOS / Rocky / AlmaLinux / Arch Linux
# 特性: 幂等性 / 最小侵入式 / 安全备份 / 交互式菜单
#

set -e
set -o pipefail

# ==================== 全局配置 ====================

readonly SCRIPT_NAME="Linux Init Script"
readonly SCRIPT_VERSION="1.1.0"
readonly SCRIPT_DATE="2026-05-09"

# 颜色定义
readonly COLOR_RED='\033[0;31m'
readonly COLOR_GREEN='\033[0;32m'
readonly COLOR_YELLOW='\033[1;33m'
readonly COLOR_BLUE='\033[0;34m'
readonly COLOR_CYAN='\033[0;36m'
readonly COLOR_MAGENTA='\033[0;35m'
readonly COLOR_NC='\033[0m'

# 标记前缀
readonly MARKER_PREFIX="# INIT_SCRIPT_MANAGED"

# 系统信息
DISTRO_ID=""
DISTRO_VERSION=""
DISTRO_VERSION_ID=""
DISTRO_CODENAME=""
DISTRO_NAME=""
DISTRO_ID_LIKE=""
PKG_MANAGER=""

# 功能状态
STATUS_SSH=""
STATUS_DIR=""
STATUS_MIRROR=""
STATUS_DOCKER=""

# ==================== 日志函数 ====================

log_info() {
    echo -e "${COLOR_GREEN}[INFO]${COLOR_NC} $*"
}

log_warn() {
    echo -e "${COLOR_YELLOW}[WARN]${COLOR_NC} $*"
}

log_error() {
    echo -e "${COLOR_RED}[ERROR]${COLOR_NC} $*" >&2
}

log_debug() {
    if [[ ${DEBUG:-0} -eq 1 ]]; then
        echo -e "${COLOR_CYAN}[DEBUG]${COLOR_NC} $*"
    fi
}

log_step() {
    echo ""
    echo -e "${COLOR_BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${COLOR_NC}"
    echo -e "${COLOR_BLUE}  $1${COLOR_NC}"
    echo -e "${COLOR_BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${COLOR_NC}"
    echo ""
}

log_skip() {
    log_info "✓ 已完成，跳过: $*"
}

log_done() {
    log_info "✓ 完成: $*"
}

print_line() {
    echo -e "${COLOR_CYAN}────────────────────────────────────────${COLOR_NC}"
}

# ==================== 工具函数 ====================

confirm() {
    local prompt="$1"
    local default="${2:-n}"
    local choice
    
    if [[ "$default" == "y" ]]; then
        read -r -p "$prompt [Y/n]: " choice
        [[ -z "$choice" || "$choice" =~ ^[Yy]$ ]]
    else
        read -r -p "$prompt [y/N]: " choice
        [[ "$choice" =~ ^[Yy]$ ]]
    fi
}

backup_file() {
    local file="$1"
    local backup_dir="${2:-}"
    
    if [[ ! -f "$file" ]]; then
        return 0
    fi
    
    local timestamp
    timestamp=$(date +%Y%m%d_%H%M%S)
    
    local backup_file
    if [[ -n "$backup_dir" ]]; then
        mkdir -p "$backup_dir"
        backup_file="${backup_dir}/$(basename "$file").${timestamp}"
    else
        backup_file="${file}.bak.${timestamp}"
    fi
    
    if cp -p "$file" "$backup_file"; then
        log_info "已备份: $backup_file"
        return 0
    else
        log_error "备份失败: $file"
        return 1
    fi
}

backup_dir() {
    local dir="$1"
    local backup_base="${2:-/var/backups/init_script}"
    
    if [[ ! -d "$dir" ]]; then
        return 0
    fi
    
    local timestamp
    timestamp=$(date +%Y%m%d_%H%M%S)
    local backup_dest="${backup_base}/$(basename "$dir")_${timestamp}"
    
    mkdir -p "$backup_base"
    
    if cp -rp "$dir" "$backup_dest"; then
        log_info "已备份目录: $backup_dest"
        return 0
    else
        log_error "备份目录失败: $dir"
        return 1
    fi
}

command_exists() {
    command -v "$1" &>/dev/null
}

service_exists() {
    local service="$1"
    
    if command_exists systemctl; then
        systemctl list-unit-files "${service}.service" &>/dev/null
    elif command_exists service; then
        service "$service" status &>/dev/null
    else
        return 1
    fi
}

restart_service() {
    local service="$1"
    local fallback="${2:-}"
    
    if command_exists systemctl; then
        if systemctl is-active "$service" &>/dev/null; then
            systemctl restart "$service"
            return 0
        fi
    fi
    
    if command_exists service; then
        if service "$service" restart &>/dev/null; then
            return 0
        fi
        if [[ -n "$fallback" ]] && service "$fallback" restart &>/dev/null; then
            return 0
        fi
    fi
    
    return 1
}

safe_append() {
    local file="$1"
    local marker="$2"
    local content="$3"
    
    if [[ ! -f "$file" ]]; then
        touch "$file"
    fi
    
    if grep -qF "$marker" "$file" 2>/dev/null; then
        return 1
    fi
    
    {
        echo ""
        echo "$marker"
        echo "$content"
    } >> "$file"
    
    return 0
}

# ==================== 系统检测函数 ====================

check_root() {
    if [[ $EUID -ne 0 ]]; then
        log_error "此脚本必须以 root 权限运行"
        log_info "请使用: sudo $0"
        exit 1
    fi
}

get_distro_info() {
    if [[ ! -f /etc/os-release ]]; then
        log_error "无法识别系统发行版: /etc/os-release 不存在"
        exit 1
    fi
    
    . /etc/os-release
    
    DISTRO_ID="$ID"
    DISTRO_VERSION_ID="${VERSION_ID:-rolling}" # Arch 通常没有 VERSION_ID
    DISTRO_NAME="${PRETTY_NAME:-$ID}"
    DISTRO_ID_LIKE="${ID_LIKE:-}"
    DISTRO_VERSION="${VERSION_ID%%.*}"
    
    if command_exists lsb_release; then
        DISTRO_CODENAME=$(lsb_release -cs 2>/dev/null || echo "")
    fi
    
    if [[ -z "$DISTRO_CODENAME" && -n "$VERSION_CODENAME" ]]; then
        DISTRO_CODENAME="$VERSION_CODENAME"
    fi
}

is_debian_family() {
    [[ "$DISTRO_ID" == "ubuntu" || "$DISTRO_ID" == "debian" || "$DISTRO_ID_LIKE" =~ debian ]]
}

is_redhat_family() {
    [[ "$DISTRO_ID" == "centos" || "$DISTRO_ID" == "rocky" || "$DISTRO_ID" == "almalinux" || "$DISTRO_ID" == "rhel" || "$DISTRO_ID_LIKE" =~ rhel ]]
}

is_arch_family() {
    [[ "$DISTRO_ID" == "arch" || "$DISTRO_ID_LIKE" =~ arch || "$DISTRO_ID" == "manjaro" ]]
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

# ==================== 状态检测函数 ====================

check_ssh_status() {
    local sshd_config="/etc/ssh/sshd_config"
    
    if [[ ! -f "$sshd_config" ]]; then
        STATUS_SSH="未安装"
        return
    fi
    
    if grep -qE "^[[:space:]]*PermitRootLogin[[:space:]]+yes" "$sshd_config" 2>/dev/null; then
        STATUS_SSH="已配置"
    else
        STATUS_SSH="未配置"
    fi
}

check_dir_status() {
    local bashrc="/root/.bashrc"
    local marker="# $MARKER_PREFIX - CD_OPT"
    
    if [[ -f "$bashrc" ]] && grep -qF "$marker" "$bashrc" 2>/dev/null; then
        STATUS_DIR="已配置"
    else
        STATUS_DIR="未配置"
    fi
}

check_mirror_status() {
    local sources_list="/etc/apt/sources.list"
    local repo_dir="/etc/yum.repos.d"
    local mirrorlist="/etc/pacman.d/mirrorlist"
    
    if is_debian_family; then
        if [[ -f "$sources_list" ]] && grep -qF "$MARKER_PREFIX" "$sources_list" 2>/dev/null; then
            STATUS_MIRROR="已配置"
        else
            STATUS_MIRROR="未配置"
        fi
    elif is_redhat_family; then
        local found=false
        for repo_file in "$repo_dir"/*.repo; do
            if [[ -f "$repo_file" ]] && grep -qF "$MARKER_PREFIX" "$repo_file" 2>/dev/null; then
                found=true
                break
            fi
        done
        if [[ "$found" == true ]]; then
            STATUS_MIRROR="已配置"
        else
            STATUS_MIRROR="未配置"
        fi
    elif is_arch_family; then
        if [[ -f "$mirrorlist" ]] && grep -qF "$MARKER_PREFIX" "$mirrorlist" 2>/dev/null; then
            STATUS_MIRROR="已配置"
        else
            STATUS_MIRROR="未配置"
        fi
    else
        STATUS_MIRROR="不支持"
    fi
}

check_docker_status() {
    if command_exists docker; then
        local version
        version=$(docker --version 2>/dev/null || echo "unknown")
        STATUS_DOCKER="已安装 ($version)"
    else
        STATUS_DOCKER="未安装"
    fi
}

check_all_status() {
    check_ssh_status
    check_dir_status
    check_mirror_status
    check_docker_status
}

# ==================== 显示函数 ====================

show_banner() {
    clear
    echo ""
    echo -e "${COLOR_CYAN}========================================${COLOR_NC}"
    echo -e "${COLOR_CYAN}  Linux 服务器初始化工具${COLOR_NC} v$SCRIPT_VERSION"
    echo -e "${COLOR_CYAN}========================================${COLOR_NC}"
    echo ""
}

show_system_info() {
    echo -e "${COLOR_BLUE}【系统信息】${COLOR_NC}"
    print_line
    echo -e "  发行版:   ${COLOR_GREEN}$DISTRO_NAME${COLOR_NC}"
    echo -e "  ID:       ${COLOR_GREEN}$DISTRO_ID${COLOR_NC}"
    echo -e "  版本:     ${COLOR_GREEN}$DISTRO_VERSION_ID${COLOR_NC}"
    echo -e "  包管理器: ${COLOR_GREEN}$PKG_MANAGER${COLOR_NC}"
    print_line
    echo ""
}

show_status() {
    echo -e "${COLOR_BLUE}【功能状态】${COLOR_NC}"
    print_line
    
    local status_color
    
    # SSH
    if [[ "$STATUS_SSH" == "已配置" ]]; then
        status_color=$COLOR_GREEN
    else
        status_color=$COLOR_YELLOW
    fi
    echo -e "  [1] SSH 配置          ${status_color}$STATUS_SSH${COLOR_NC}"
    
    # 默认目录
    if [[ "$STATUS_DIR" == "已配置" ]]; then
        status_color=$COLOR_GREEN
    else
        status_color=$COLOR_YELLOW
    fi
    echo -e "  [2] 默认登录目录      ${status_color}$STATUS_DIR${COLOR_NC}"
    
    # 软件源
    if [[ "$STATUS_MIRROR" == "已配置" ]]; then
        status_color=$COLOR_GREEN
    else
        status_color=$COLOR_YELLOW
    fi
    echo -e "  [3] 软件源配置        ${status_color}$STATUS_MIRROR${COLOR_NC}"
    
    # Docker
    if [[ "$STATUS_DOCKER" == "未安装" ]]; then
        status_color=$COLOR_YELLOW
    else
        status_color=$COLOR_GREEN
    fi
    echo -e "  [4] Docker 安装       ${status_color}$STATUS_DOCKER${COLOR_NC}"
    
    print_line
    echo ""
}

show_main_menu() {
    echo -e "${COLOR_BLUE}【操作菜单】${COLOR_NC}"
    print_line
    echo -e "  ${COLOR_CYAN}[1]${COLOR_NC} 配置 SSH"
    echo -e "  ${COLOR_CYAN}[2]${COLOR_NC} 配置默认登录目录"
    echo -e "  ${COLOR_CYAN}[3]${COLOR_NC} 配置软件源"
    echo -e "  ${COLOR_CYAN}[4]${COLOR_NC} 安装 Docker"
    echo -e "  ${COLOR_CYAN}[5]${COLOR_NC} 一键初始化"
    echo -e "  ${COLOR_CYAN}[6]${COLOR_NC} 检查系统状态"
    echo -e "  ${COLOR_CYAN}[0]${COLOR_NC} 退出"
    print_line
    echo ""
}

show_mirror_menu() {
    echo ""
    echo -e "${COLOR_BLUE}【选择镜像源】${COLOR_NC}"
    print_line
    echo -e "  ${COLOR_CYAN}[1]${COLOR_NC} 清华源 (TUNA) ${COLOR_GREEN}- 推荐${COLOR_NC}"
    echo -e "  ${COLOR_CYAN}[2]${COLOR_NC} 中科大源 (USTC)"
    echo -e "  ${COLOR_CYAN}[3]${COLOR_NC} 阿里源 (Aliyun)"
    echo -e "  ${COLOR_CYAN}[4]${COLOR_NC} 跳过"
    print_line
    echo ""
}

# ==================== SSH 配置 ====================

configure_ssh() {
    log_step "配置 SSH"
    
    local sshd_config="/etc/ssh/sshd_config"
    local modified=false
    
    if [[ ! -f "$sshd_config" ]]; then
        log_warn "SSH 配置文件不存在: $sshd_config"
        return 0
    fi
    
    # 检查是否已配置
    if grep -qE "^[[:space:]]*PermitRootLogin[[:space:]]+yes" "$sshd_config"; then
        log_skip "PermitRootLogin 已设置为 yes"
    else
        backup_file "$sshd_config"
        
        local tmp_file
        tmp_file=$(mktemp)
        
        local found=false
        while IFS= read -r line || [[ -n "$line" ]]; do
            if [[ "$line" =~ ^[[:space:]]*#?[[:space:]]*PermitRootLogin ]]; then
                echo "PermitRootLogin yes" >> "$tmp_file"
                found=true
            else
                echo "$line" >> "$tmp_file"
            fi
        done < "$sshd_config"
        
        if [[ "$found" == false ]]; then
            echo "" >> "$tmp_file"
            echo "# $MARKER_PREFIX - PermitRootLogin" >> "$tmp_file"
            echo "PermitRootLogin yes" >> "$tmp_file"
        fi
        
        mv "$tmp_file" "$sshd_config"
        chmod 600 "$sshd_config"
        
        modified=true
        log_done "已设置 PermitRootLogin yes"
    fi
    
    # 可选：关闭密码登录
    if confirm "是否禁用 SSH 密码登录（仅允许密钥登录）？" "n"; then
        if grep -qE "^[[:space:]]*PasswordAuthentication[[:space:]]+no" "$sshd_config"; then
            log_skip "PasswordAuthentication 已设置为 no"
        else
            backup_file "$sshd_config"
            
            local tmp_file2
            tmp_file2=$(mktemp)
            
            local found_pwd=false
            while IFS= read -r line || [[ -n "$line" ]]; do
                if [[ "$line" =~ ^[[:space:]]*#?[[:space:]]*PasswordAuthentication ]]; then
                    echo "PasswordAuthentication no" >> "$tmp_file2"
                    found_pwd=true
                else
                    echo "$line" >> "$tmp_file2"
                fi
            done < "$sshd_config"
            
            if [[ "$found_pwd" == false ]]; then
                echo "" >> "$tmp_file2"
                echo "# $MARKER_PREFIX - PasswordAuthentication" >> "$tmp_file2"
                echo "PasswordAuthentication no" >> "$tmp_file2"
            fi
            
            mv "$tmp_file2" "$sshd_config"
            chmod 600 "$sshd_config"
            
            modified=true
            log_done "已禁用密码登录"
        fi
    fi
    
    if [[ "$modified" == true ]]; then
        if restart_service "sshd" "ssh"; then
            log_done "SSH 服务已重启"
        else
            log_warn "请手动重启 SSH 服务"
        fi
    fi
    
    log_done "SSH 配置完成"
}

# ==================== 默认目录配置 ====================

configure_default_dir() {
    log_step "配置默认登录目录"
    
    local target_dir="/opt"
    local bashrc="/root/.bashrc"
    local marker="# $MARKER_PREFIX - CD_OPT"
    local content="if [[ -d $target_dir ]]; then cd $target_dir; fi"
    
    if [[ ! -d "$target_dir" ]]; then
        mkdir -p "$target_dir"
        log_info "已创建目录: $target_dir"
    fi
    
    if [[ ! -f "$bashrc" ]]; then
        touch "$bashrc"
        log_info "已创建: $bashrc"
    fi
    
    if grep -qF "$marker" "$bashrc" 2>/dev/null; then
        log_skip "默认目录已配置为 $target_dir"
        return 0
    fi
    
    if safe_append "$bashrc" "$marker" "$content"; then
        log_done "已设置 root 登录默认目录: $target_dir"
    else
        log_skip "默认目录已配置"
    fi
}

# ==================== 软件源配置 ====================

get_mirror_url() {
    local mirror="$1"
    
    case "$mirror" in
        tsinghua) echo "https://mirrors.tuna.tsinghua.edu.cn" ;;
        ustc)     echo "https://mirrors.ustc.edu.cn" ;;
        aliyun)   echo "https://mirrors.aliyun.com" ;;
        *)        echo "" ;;
    esac
}

configure_apt_mirror() {
    local mirror="$1"
    local mirror_url
    mirror_url=$(get_mirror_url "$mirror")
    
    if [[ -z "$mirror_url" ]]; then
        log_error "无效的镜像源: $mirror"
        return 1
    fi
    
    local sources_list="/etc/apt/sources.list"
    local sources_list_d="/etc/apt/sources.list.d"
    
    backup_file "$sources_list"
    
    if [[ -d "$sources_list_d" ]]; then
        backup_dir "$sources_list_d"
    fi
    
    local codename="$DISTRO_CODENAME"
    if [[ -z "$codename" ]]; then
        log_error "无法获取系统 codename"
        return 1
    fi
    
    log_info "系统 codename: $codename"
    
    if [[ "$DISTRO_ID" == "ubuntu" ]]; then
        cat > "$sources_list" <<EOF
# $MARKER_PREFIX - Ubuntu APT Sources
# Mirror: $mirror
# Codename: $codename

deb $mirror_url/ubuntu/ $codename main restricted universe multiverse
deb $mirror_url/ubuntu/ $codename-updates main restricted universe multiverse
deb $mirror_url/ubuntu/ $codename-backports main restricted universe multiverse
deb $mirror_url/ubuntu/ $codename-security main restricted universe multiverse
EOF
    elif [[ "$DISTRO_ID" == "debian" ]]; then
        local security_suffix="updates"
        if [[ "$DISTRO_VERSION_ID" -ge 12 ]]; then
            security_suffix="security"
        fi
        
        cat > "$sources_list" <<EOF
# $MARKER_PREFIX - Debian APT Sources
# Mirror: $mirror
# Codename: $codename

deb $mirror_url/debian/ $codename main contrib non-free-firmware
deb $mirror_url/debian/ $codename-updates main contrib non-free-firmware
deb $mirror_url/debian-security/ $codename-$security_suffix main contrib non-free-firmware
EOF
    fi
    
    log_done "已更新 APT 源配置"
    
    log_info "正在更新软件包缓存..."
    if apt update; then
        log_done "软件包缓存更新成功"
    else
        log_warn "软件包缓存更新失败，请检查网络连接"
    fi
}

configure_yum_mirror() {
    local mirror="$1"
    local mirror_url
    mirror_url=$(get_mirror_url "$mirror")
    
    if [[ -z "$mirror_url" ]]; then
        log_error "无效的镜像源: $mirror"
        return 1
    fi
    
    local repo_dir="/etc/yum.repos.d"
    
    backup_dir "$repo_dir"
    
    local major_version="$DISTRO_VERSION"
    log_info "系统主版本: $major_version"
    
    case "$DISTRO_ID" in
        centos)    configure_centos_repo "$mirror_url" "$major_version" "$repo_dir" ;;
        rocky)     configure_rocky_repo "$mirror_url" "$major_version" "$repo_dir" ;;
        almalinux) configure_alma_repo "$mirror_url" "$major_version" "$repo_dir" ;;
        *)
            log_error "不支持的发行版: $DISTRO_ID"
            return 1
            ;;
    esac
    
    log_done "已更新 YUM/DNF 源配置"
    
    log_info "正在更新软件包缓存..."
    if $PKG_MANAGER makecache; then
        log_done "软件包缓存更新成功"
    else
        log_warn "软件包缓存更新失败，请检查网络连接"
    fi
}

configure_pacman_mirror() {
    local mirror="$1"
    local mirror_url
    
    case "$mirror" in
        tsinghua) mirror_url="Server = https://mirrors.tuna.tsinghua.edu.cn/archlinux/\$repo/os/\$arch" ;;
        ustc)     mirror_url="Server = https://mirrors.ustc.edu.cn/archlinux/\$repo/os/\$arch" ;;
        aliyun)   mirror_url="Server = https://mirrors.aliyun.com/archlinux/\$repo/os/\$arch" ;;
        *)
            log_error "无效的镜像源: $mirror"
            return 1
            ;;
    esac
    
    local mirrorlist="/etc/pacman.d/mirrorlist"
    
    backup_file "$mirrorlist"
    
    cat > "$mirrorlist" <<EOF
# $MARKER_PREFIX - Arch Linux Mirrorlist
# Mirror: $mirror

$mirror_url
EOF

    log_done "已更新 Pacman 源配置"
    
    log_info "正在更新软件包缓存..."
    if pacman -Syy; then
        log_done "软件包缓存更新成功"
    else
        log_warn "软件包缓存更新失败，请检查网络连接"
    fi
}

configure_centos_repo() {
    local mirror_url="$1"
    local version="$2"
    local repo_dir="$3"
    
    if [[ "$version" -ge 8 ]]; then
        cat > "$repo_dir/CentOS-Stream-Base.repo" <<EOF
# $MARKER_PREFIX - CentOS Stream Repos
# Mirror: $mirror_url
# Version: $version

[baseos]
name=CentOS Stream $version - BaseOS
baseurl=$mirror_url/centos-stream/$version-stream/BaseOS/\$basearch/os/
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-centosofficial

[appstream]
name=CentOS Stream $version - AppStream
baseurl=$mirror_url/centos-stream/$version-stream/AppStream/\$basearch/os/
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-centosofficial
EOF
    else
        cat > "$repo_dir/CentOS-Base.repo" <<EOF
# $MARKER_PREFIX - CentOS Repos
# Mirror: $mirror_url
# Version: $version

[base]
name=CentOS-$version - Base
baseurl=$mirror_url/centos/$version/os/\$basearch/
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-$version

[updates]
name=CentOS-$version - Updates
baseurl=$mirror_url/centos/$version/updates/\$basearch/
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-$version

[extras]
name=CentOS-$version - Extras
baseurl=$mirror_url/centos/$version/extras/\$basearch/
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-$version
EOF
    fi
}

configure_rocky_repo() {
    local mirror_url="$1"
    local version="$2"
    local repo_dir="$3"
    
    cat > "$repo_dir/rocky.repo" <<EOF
# $MARKER_PREFIX - Rocky Linux Repos
# Mirror: $mirror_url
# Version: $version

[baseos]
name=Rocky Linux $version - BaseOS
baseurl=$mirror_url/rocky/$version/BaseOS/\$basearch/os/
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-rocky-$version

[appstream]
name=Rocky Linux $version - AppStream
baseurl=$mirror_url/rocky/$version/AppStream/\$basearch/os/
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-rocky-$version
EOF
}

configure_alma_repo() {
    local mirror_url="$1"
    local version="$2"
    local repo_dir="$3"
    
    cat > "$repo_dir/almalinux.repo" <<EOF
# $MARKER_PREFIX - AlmaLinux Repos
# Mirror: $mirror_url
# Version: $version

[baseos]
name=AlmaLinux $version - BaseOS
baseurl=$mirror_url/almalinux/$version/BaseOS/\$basearch/os/
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-AlmaLinux-$version

[appstream]
name=AlmaLinux $version - AppStream
baseurl=$mirror_url/almalinux/$version/AppStream/\$basearch/os/
gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-AlmaLinux-$version
EOF
}

configure_mirror() {
    log_step "配置软件源"
    
    show_mirror_menu
    
    local choice
    read -r -p "请输入选项 [1-4]: " choice
    
    local mirror
    case "$choice" in
        1) mirror="tsinghua" ;;
        2) mirror="ustc" ;;
        3) mirror="aliyun" ;;
        4) mirror="skip" ;;
        *) mirror="skip" ;;
    esac
    
    if [[ "$mirror" == "skip" ]]; then
        log_info "跳过软件源配置"
        return 0
    fi
    
    log_info "使用镜像: $mirror"
    
    if is_debian_family; then
        configure_apt_mirror "$mirror"
    elif is_redhat_family; then
        configure_yum_mirror "$mirror"
    elif is_arch_family; then
        configure_pacman_mirror "$mirror"
    else
        log_error "不支持的发行版: $DISTRO_ID"
        return 1
    fi
}

# ==================== Docker 安装 ====================

install_docker() {
    log_step "安装 Docker"
    
    if command_exists docker; then
        local docker_version
        docker_version=$(docker --version 2>/dev/null || echo "unknown")
        log_skip "Docker 已安装: $docker_version"
        
        if command_exists systemctl; then
            if ! systemctl is-active docker &>/dev/null; then
                systemctl start docker
                systemctl enable docker
                log_done "Docker 服务已启动并设置开机自启"
            fi
        fi
        
        return 0
    fi
    
    if is_debian_family; then
        install_docker_debian
    elif is_redhat_family; then
        install_docker_redhat
    elif is_arch_family; then
        install_docker_arch
    else
        log_error "不支持的发行版: $DISTRO_ID"
        return 1
    fi
    
    if command_exists systemctl; then
        systemctl start docker
        systemctl enable docker
        log_done "Docker 服务已启动并设置开机自启"
    fi
    
    if command_exists docker; then
        local docker_version
        docker_version=$(docker --version)
        log_done "Docker 安装成功: $docker_version"
    else
        log_error "Docker 安装失败"
        return 1
    fi
    
    if [[ -n "$SUDO_USER" ]]; then
        if confirm "是否将用户 $SUDO_USER 加入 docker 组？"; then
            if getent group docker &>/dev/null; then
                usermod -aG docker "$SUDO_USER"
                log_done "已将 $SUDO_USER 加入 docker 组（需重新登录生效）"
            else
                log_warn "docker 组不存在"
            fi
        fi
    fi
}

install_docker_debian() {
    log_info "安装 Docker (Debian/Ubuntu)..."
    
    apt update
    apt install -y ca-certificates curl gnupg lsb-release
    
    local keyring_dir="/etc/apt/keyrings"
    mkdir -p "$keyring_dir"
    
    local keyring_file="$keyring_dir/docker.gpg"
    if [[ ! -f "$keyring_file" ]]; then
        log_info "添加 Docker GPG key..."
        curl -fsSL "https://download.docker.com/linux/$DISTRO_ID/gpg" | \
            gpg --dearmor -o "$keyring_file"
        chmod a+r "$keyring_file"
    else
        log_skip "Docker GPG key 已存在"
    fi
    
    local arch
    arch=$(dpkg --print-architecture)
    
    local codename="$DISTRO_CODENAME"
    if [[ -z "$codename" ]]; then
        if command_exists lsb_release; then
            codename=$(lsb_release -cs)
        else
            log_error "无法获取系统 codename"
            return 1
        fi
    fi
    
    local docker_list="/etc/apt/sources.list.d/docker.list"
    echo "deb [arch=$arch signed-by=$keyring_file] https://download.docker.com/linux/$DISTRO_ID $codename stable" \
        > "$docker_list"
    
    log_info "已添加 Docker APT 源"
    
    apt update
    apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
}

install_docker_redhat() {
    log_info "安装 Docker (RHEL/CentOS)..."
    
    $PKG_MANAGER install -y yum-utils
    
    local docker_repo="/etc/yum.repos.d/docker-ce.repo"
    if [[ ! -f "$docker_repo" ]]; then
        log_info "添加 Docker YUM 源..."
        yum-config-manager --add-repo https://download.docker.com/linux/centos/docker-ce.repo
    else
        log_skip "Docker YUM 源已存在"
    fi
    
    $PKG_MANAGER install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
}

install_docker_arch() {
    log_info "安装 Docker (Arch Linux)..."
    # Arch 的官方仓库原生包含 docker, docker-compose 和 docker-buildx
    pacman -Sy --noconfirm docker docker-compose docker-buildx
}

# ==================== 执行全部初始化 ====================

run_all() {
    log_step "一键初始化"
    
    if confirm "即将执行所有配置和安装步骤，是否继续？" "n"; then
        configure_ssh
        configure_default_dir
        configure_mirror
        install_docker
        
        echo ""
        echo -e "${COLOR_GREEN}╔════════════════════════════════════════════════╗${COLOR_NC}"
        echo -e "${COLOR_GREEN}║${COLOR_NC}          初始化完成                            ${COLOR_GREEN}║${COLOR_NC}"
        echo -e "${COLOR_GREEN}╚════════════════════════════════════════════════╝${COLOR_NC}"
        echo ""
    else
        log_info "已取消"
    fi
}

# ==================== 主循环 ====================

main_loop() {
    while true; do
        check_all_status
        
        show_banner
        show_system_info
        show_status
        show_main_menu
        
        local choice
        read -r -p "请选择操作 [0-6]: " choice
        echo ""
        
        case "$choice" in
            1)
                configure_ssh
                ;;
            2)
                configure_default_dir
                ;;
            3)
                configure_mirror
                ;;
            4)
                install_docker
                ;;
            5)
                run_all
                ;;
            6)
                check_all_status
                show_banner
                show_system_info
                show_status
                ;;
            0)
                echo -e "${COLOR_CYAN}感谢使用，再见！${COLOR_NC}"
                echo ""
                exit 0
                ;;
            *)
                log_warn "无效选项: $choice"
                ;;
        esac
        
        echo ""
        read -r -p "按回车键继续..."
    done
}

# ==================== 入口 ====================

main() {
    check_root
    get_distro_info
    get_pkg_manager
    main_loop
}

main "$@"
