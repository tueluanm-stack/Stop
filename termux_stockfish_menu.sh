#!/data/data/com.termux/files/usr/bin/bash
# Termux Pro Menu: scan device, auto-build Stockfish, kill Python, reset Termux
# Save as: menu.sh
# Run: chmod +x menu.sh && ./menu.sh

set -u

BASE_DIR="$HOME/.termux_stockfish_menu"
DATA_FILE="$BASE_DIR/device_info.conf"
LOG_FILE="$BASE_DIR/build.log"
STOCKFISH_DIR="$BASE_DIR/Stockfish"
INSTALL_DIR="$BASE_DIR/install"
STOCKFISH_BIN="$INSTALL_DIR/stockfish"
mkdir -p "$BASE_DIR" "$INSTALL_DIR"

pause() {
    printf "\n[Enter] để tiếp tục..."
    read -r _
}

banner() {
    clear
    cat <<'EOF'
=========================================
   TERMUX PRO MENU - STOCKFISH BUILDER
=========================================
EOF
}

msg() { printf "\n[%s] %s\n" "$1" "$2"; }

run_or_fail() {
    "$@"
    local code=$?
    if [ $code -ne 0 ]; then
        msg "LỖI" "Lệnh thất bại (exit=$code): $*"
        return $code
    fi
    return 0
}

have_cmd() { command -v "$1" >/dev/null 2>&1; }

detect_arch() {
    local m
    m="$(uname -m 2>/dev/null || echo unknown)"
    case "$m" in
        aarch64|arm64) echo "armv8" ;;
        armv7l|armv7) echo "armv7" ;;
        armv6l) echo "armv7" ;;
        x86_64|amd64) echo "x86-64-modern" ;;
        i?86) echo "x86-64-modern" ;;
        *) echo "armv8" ;;
    esac
}

detect_comp() {
    if have_cmd clang; then
        echo "clang"
    else
        echo "gcc"
    fi
}

get_logical_cores() {
    local n
    n="$(getconf _NPROCESSORS_ONLN 2>/dev/null || nproc 2>/dev/null || echo 1)"
    [ -z "${n:-}" ] && n=1
    echo "$n"
}

get_physical_ram_mib() {
    awk '/MemTotal:/ {printf "%.0f\n", $2/1024}' /proc/meminfo 2>/dev/null || echo "?"
}

get_available_ram_mib() {
    awk '/MemAvailable:/ {printf "%.0f\n", $2/1024}' /proc/meminfo 2>/dev/null || echo "?"
}

get_cpu_model() {
    awk -F': ' '/Hardware|model name|Processor|cpu part|CPU architecture/ {
        if ($2 != "") { print $2; exit }
    }' /proc/cpuinfo 2>/dev/null | sed 's/[[:space:]]\+$//' || echo "?"
}

get_cpu_max_freq_mhz() {
    local f
    f="$(cat /sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq 2>/dev/null || true)"
    if [ -n "${f:-}" ] && [ "$f" != "0" ]; then
        awk -v x="$f" 'BEGIN { printf "%.0f\n", x/1000 }'
    else
        echo "?"
    fi
}

save_device_info() {
    local arch cores ram avail model freq uname_m compiler
    uname_m="$(uname -m 2>/dev/null || echo unknown)"
    arch="$(detect_arch)"
    compiler="$(detect_comp)"
    cores="$(get_logical_cores)"
    ram="$(get_physical_ram_mib)"
    avail="$(get_available_ram_mib)"
    model="$(get_cpu_model)"
    freq="$(get_cpu_max_freq_mhz)"

    cat > "$DATA_FILE" <<EOF
UNAME_M="$uname_m"
RECOMMENDED_ARCH="$arch"
COMPILER="$compiler"
LOGICAL_CORES="$cores"
PHYSICAL_RAM_MIB="$ram"
AVAILABLE_RAM_MIB="$avail"
CPU_MODEL="$model"
CPU_MAX_FREQ_MHZ="$freq"
RECORDED_AT="$(date '+%Y-%m-%d %H:%M:%S')"
EOF

    msg "OK" "Đã lưu thông số vào: $DATA_FILE"
}

load_device_info() {
    [ -f "$DATA_FILE" ] && . "$DATA_FILE"
}

show_device_info() {
    banner
    if [ ! -f "$DATA_FILE" ]; then
        msg "THÔNG BÁO" "Chưa có dữ liệu. Đang quét và lưu..."
        save_device_info
    fi
    load_device_info

    printf '%s\n' "===== THÔNG SỐ MÁY ====="
    printf 'Device arch thật : %s\n' "${UNAME_M:-?}"
    printf 'ARCH build đề xuất: %s\n' "${RECOMMENDED_ARCH:-?}"
    printf 'Compiler đề xuất  : %s\n' "${COMPILER:-?}"
    printf 'CPU logical cores : %s\n' "${LOGICAL_CORES:-?}"
    printf 'RAM vật lý        : %s MiB\n' "${PHYSICAL_RAM_MIB:-?}"
    printf 'RAM khả dụng      : %s MiB\n' "${AVAILABLE_RAM_MIB:-?}"
    printf 'CPU model         : %s\n' "${CPU_MODEL:-?}"
    printf 'CPU max freq      : %s MHz\n' "${CPU_MAX_FREQ_MHZ:-?}"
    printf 'File lưu          : %s\n' "$DATA_FILE"
    pause
}

ensure_packages() {
    msg "1/5" "Cập nhật package list"
    pkg update -y || return 1
    pkg upgrade -y || return 1

    msg "2/5" "Cài gói cần thiết"
    pkg install -y git clang make cmake python wget nano sed grep coreutils util-linux || return 1

    msg "3/5" "Nâng pip và thư viện Python"
    python -m pip install --upgrade pip setuptools wheel || return 1
    python -m pip install --upgrade flask chess || return 1

    msg "4/5" "Tạo thư mục làm việc"
    mkdir -p "$BASE_DIR" "$INSTALL_DIR" || return 1

    msg "5/5" "Xong phần chuẩn bị"
    return 0
}

clone_or_update_stockfish() {
    if [ -d "$STOCKFISH_DIR/.git" ]; then
        msg "INFO" "Đang cập nhật Stockfish"
        git -C "$STOCKFISH_DIR" pull --ff-only || return 1
    else
        msg "INFO" "Đang clone Stockfish"
        rm -rf "$STOCKFISH_DIR"
        git clone https://github.com/official-stockfish/Stockfish.git "$STOCKFISH_DIR" || return 1
    fi
}

build_stockfish() {
    save_device_info
    load_device_info

    local arch comp cores extra_flags jobs target_src_dir
    arch="${RECOMMENDED_ARCH:-$(detect_arch)}"
    comp="${COMPILER:-$(detect_comp)}"
    cores="${LOGICAL_CORES:-$(get_logical_cores)}"
    jobs="$cores"

    if [ "$jobs" -lt 1 ] 2>/dev/null; then
        jobs=1
    fi

    if [ "${PHYSICAL_RAM_MIB:-0}" -lt 1500 ] 2>/dev/null; then
        extra_flags="-j1"
    else
        extra_flags="-j${jobs}"
    fi

    msg "INFO" "Bắt đầu build với ARCH=$arch, COMP=$comp, JOBS=$jobs"
    : > "$LOG_FILE"

    cd "$STOCKFISH_DIR/src" || return 1

    {
        echo "===== BUILD START ====="
        echo "ARCH=$arch"
        echo "COMP=$comp"
        echo "JOBS=$jobs"
        echo "DATE=$(date '+%Y-%m-%d %H:%M:%S')"
        echo
    } >> "$LOG_FILE"

    make clean >> "$LOG_FILE" 2>&1 || true

    if make build ARCH="$arch" COMP="$comp" -j"$jobs" >> "$LOG_FILE" 2>&1; then
        if [ -f "stockfish" ]; then
            cp -f stockfish "$STOCKFISH_BIN" || return 1
            chmod +x "$STOCKFISH_BIN" || true
            msg "OK" "Build xong: $STOCKFISH_BIN"
            return 0
        fi
    fi

    msg "CẢNH BÁO" "Build tự động đầu tiên chưa xong, thử lại theo chế độ an toàn."
    {
        echo
        echo "===== RETRY SAFE MODE ====="
    } >> "$LOG_FILE"

    make clean >> "$LOG_FILE" 2>&1 || true

    if make build ARCH="$arch" COMP="$comp" -j1 >> "$LOG_FILE" 2>&1; then
        if [ -f "stockfish" ]; then
            cp -f stockfish "$STOCKFISH_BIN" || return 1
            chmod +x "$STOCKFISH_BIN" || true
            msg "OK" "Build xong ở chế độ an toàn: $STOCKFISH_BIN"
            return 0
        fi
    fi

    msg "LỖI" "Build thất bại. Xem log: $LOG_FILE"
    return 1
}

auto_setup_stockfish() {
    banner
    msg "AUTO" "Đang quét máy, cài gói, clone và build tối ưu"
    save_device_info
    ensure_packages || { pause; return; }
    clone_or_update_stockfish || { pause; return; }
    build_stockfish || { pause; return; }
    pause
}

kill_python_processes() {
    banner
    msg "INFO" "Đang dừng Python và các tiến trình liên quan"
    pkill -9 -f 'python' 2>/dev/null || true
    pkill -9 -f 'app.py' 2>/dev/null || true
    pkill -9 -f 'flask' 2>/dev/null || true
    pkill -9 -f 'gunicorn' 2>/dev/null || true
    pkill -9 -f 'uvicorn' 2>/dev/null || true
    msg "OK" "Đã cố gắng tắt toàn bộ tiến trình Python/app phổ biến"
    pause
}

reset_termux() {
    banner
    cat <<EOF
⚠ CẢNH BÁO MẠNH
Chức năng này sẽ xoá dữ liệu trong thư mục home Termux và file cấu hình/menu.
EOF
    printf "\nNhập CHINH XAC 'RESET' để tiếp tục: "
    read -r confirm1
    [ "$confirm1" = "RESET" ] || { msg "HUỶ" "Không xoá."; pause; return; }

    printf "Nhập lại 'XOA HET' để xác nhận lần cuối: "
    read -r confirm2
    [ "$confirm2" = "XOA HET" ] || { msg "HUỶ" "Không xoá."; pause; return; }

    msg "INFO" "Đang dọn dẹp..."
    pkill -9 -f 'python' 2>/dev/null || true
    pkill -9 -f 'app.py' 2>/dev/null || true

    # Giữ khả năng tự phục hồi tối thiểu bằng cách xoá có chọn lọc.
    rm -rf "$HOME"/* "$HOME"/.[!.]* "$HOME"/..?* 2>/dev/null || true
    rm -rf /data/data/com.termux/files/usr/tmp/* 2>/dev/null || true

    msg "OK" "Đã xoá dữ liệu người dùng Termux. Có thể cần khởi động lại app."
    pause
}

view_log() {
    banner
    if [ -f "$LOG_FILE" ]; then
        sed -n '1,220p' "$LOG_FILE"
    else
        msg "THÔNG BÁO" "Chưa có log."
    fi
    pause
}

open_stockfish() {
    banner
    if [ -x "$STOCKFISH_BIN" ]; then
        msg "OK" "Stockfish đã có tại: $STOCKFISH_BIN"
        printf "Chạy thử? (y/n): "
        read -r ans
        if [ "$ans" = "y" ] || [ "$ans" = "Y" ]; then
            "$STOCKFISH_BIN"
        fi
    else
        msg "THÔNG BÁO" "Chưa có binary Stockfish. Hãy chạy chức năng build."
    fi
    pause
}

main_menu() {
    while true; do
        banner
        load_device_info
        printf "1. Quét thông số máy chi tiết và lưu file\n"
        printf "2. Auto cài gói + build Stockfish tối ưu theo máy\n"
        printf "3. Tắt toàn bộ tiến trình Python/app liên quan\n"
        printf "4. Xoá dữ liệu Termux về gần như mới\n"
        printf "5. Xem file thông số đã lưu\n"
        printf "6. Xem log build\n"
        printf "7. Chạy Stockfish nếu đã build xong\n"
        printf "0. Thoát\n"
        printf "\nChọn: "
        read -r choice

        case "$choice" in
            1) banner; save_device_info; pause ;;
            2) auto_setup_stockfish ;;
            3) kill_python_processes ;;
            4) reset_termux ;;
            5) show_device_info ;;
            6) view_log ;;
            7) open_stockfish ;;
            0) exit 0 ;;
            *) msg "LỖI" "Lựa chọn không hợp lệ"; sleep 1 ;;
        esac
    done
}

main_menu
