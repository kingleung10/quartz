#!/usr/bin/env bash

# 多站点 Quartz 构建 + WebDAV 同步
# 用法:
#   ./deploy.sh                     构建并同步全部站点
#   ./deploy.sh obsidian            只处理 obsidian 库
#   ./deploy.sh cyber-station       只处理 Cyber-Station 库
#   ./deploy.sh --build-only        只构建不同步（本地预览用）
#   ./deploy.sh --build-only <站点>  只构建某个站点
#
# 每站产物: $QUARTZ_DIR/.deploy-out/<站点名>/
# 构建日志: $QUARTZ_DIR/.deploy-out/<站点名>.build.log

set -eo pipefail

QUARTZ_DIR="$HOME/workspace/quartz"
SITES_DIR="$QUARTZ_DIR/sites"

# 站点定义: 名称|笔记源目录|rclone WebDAV 目标|站点配置目录(留空=用项目根配置)
SITES=(
  "obsidian|/mnt/c/workspace/obsidian|nas_dav:obsidian-quartz/public|$SITES_DIR/obsidian"
  "cyber-station|/mnt/c/workspace/Cyber-Station|nas_dav:cyber-station-quartz/public|$SITES_DIR/cyber-station"
)

GREEN="\033[0;32m"
YELLOW="\033[1;33m"
RED="\033[0;31m"
CYAN="\033[0;36m"
RESET="\033[0m"

log_info()  { echo -e "${GREEN}[INFO]${RESET} $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${RESET} $1"; }
log_error() { echo -e "${RED}[ERROR]${RESET} $1"; }
log_step()  { echo -e "\n${CYAN}==== $1 ====${RESET}"; }

BUILD_ONLY=false
TARGET=""
for arg in "$@"; do
    case "$arg" in
        --build-only) BUILD_ONLY=true ;;
        -h|--help)
            echo "用法: ./deploy.sh [--build-only] [站点名]"
            echo "站点名: obsidian | cyber-station（省略=全部）"
            exit 0
            ;;
        *) TARGET="$arg" ;;
    esac
done

# 校验目录里有可用作入口的页面，否则视为构建失败
has_entry() {
    local d="$1"
    [ -f "$d/index.html" ] || [ -f "$d/readme.html" ] || [ -f "$d/README.html" ]
}

build_site() {
    local name="$1" notes="$2" remote="$3" cfgdir="$4"
    local workdir out

    log_step "$name"

    if [ ! -d "$notes" ]; then
        log_error "笔记目录不存在: $notes（检查 Windows 盘符是否已挂载）"
        return 1
    fi

    workdir="${cfgdir:-$QUARTZ_DIR}"
    if [ ! -f "$workdir/quartz.config.yaml" ]; then
        log_error "缺少站点配置: $workdir/quartz.config.yaml"
        return 1
    fi

    # 每站构建到独立目录，避免两个库的 public/ 互相覆盖
    out="$QUARTZ_DIR/.deploy-out/$name"

    log_info "笔记源: $notes"
    log_info "站点配置: $workdir/quartz.config.yaml"

    # 不把构建输出管道接进 grep：那会吃掉退出码。
    # 改为写日志文件 + 保留退出码，失败时打印末尾日志。
    # 注意：不要在这里 rm -rf 产物目录，Quartz build 自身会先清空 -o 指定的目录。
    local logf="$QUARTZ_DIR/.deploy-out/$name.build.log"
    mkdir -p "$QUARTZ_DIR/.deploy-out"
    if ! ( cd "$workdir" && ./quartz/bootstrap-cli.mjs build -d "$notes" -o "$out" ) \
            >"$logf" 2>&1; then
        log_error "构建失败，日志末尾："
        tail -n 25 "$logf"
        return 1
    fi
    log_info "构建日志: $logf"

    if ! has_entry "$out"; then
        log_error "构建产物缺少入口页（index.html / readme.html），终止同步以防覆盖线上页面"
        return 1
    fi

    local count
    count=$(find "$out" -name '*.html' | wc -l)
    log_info "构建完成: $count 个 HTML 页面"

    if $BUILD_ONLY; then
        log_info "已跳过同步 (--build-only)，产物: $out"
        return 0
    fi

    log_info "同步到 $remote ..."
    rclone sync "$out" "$remote" \
        --progress \
        --fast-list \
        --transfers 4 \
        --checkers 8 \
        --create-empty-src-dirs
    log_info "同步完成: $remote"
}

failed=0
matched=0
for entry in "${SITES[@]}"; do
    IFS='|' read -r name notes remote cfgdir <<< "$entry"
    if [ -n "$TARGET" ] && [ "$TARGET" != "$name" ]; then
        continue
    fi
    matched=1
    build_site "$name" "$notes" "$remote" "$cfgdir" || { log_error "$name 处理失败"; failed=1; }
done

if [ "$matched" -eq 0 ]; then
    log_error "未知站点: $TARGET"
    log_warn "可用站点: obsidian, cyber-station"
    exit 1
fi

if [ "$failed" -ne 0 ]; then
    log_error "有站点处理失败，请检查上面的日志"
    exit 1
fi

# 入口导航页（portal/index.html）单独同步到 WebDAV 根下的 portal/
PORTAL_SRC="$QUARTZ_DIR/portal/index.html"
PORTAL_DST="nas_dav:portal"
if [ -z "$TARGET" ] && ! $BUILD_ONLY; then
    if [ -f "$PORTAL_SRC" ]; then
        log_step "portal"
        log_info "同步入口导航页到 $PORTAL_DST ..."
        rclone copy "$PORTAL_SRC" "$PORTAL_DST/" --create-empty-src-dirs
        log_info "同步完成: $PORTAL_DST/index.html"
    else
        log_warn "未找到入口页 $PORTAL_SRC，跳过"
    fi
fi

log_info "全部完成"
