#!/usr/bin/env bash
# R-Flashcards 构建验证脚本
# 用法: ./build.sh [clean|test|eval|install|ios]
#   clean   - 清理构建缓存
#   test    - 运行单元测试
#   eval    - 运行需要真实 API 的评估测试（RFC_LIVE_EVAL=1；密钥按变量名从环境转发，不输出值）
#   install - 构建 Mac 版并安装到 /Applications，注销其他副本（「快捷指令」只收录这一份）
#   ios     - 构建并无线安装到 iPhone（IOS_DEVICE_UDID、RFC_IOS_DEVICE 或 .build-device）
#   version - 对比 /Applications 已装副本与当前仓库的版本

set -eo pipefail

# 颜色输出
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
NC='\033[0m' # No Color

# 项目配置
PROJECT="R_Flashcards.xcodeproj"
SCHEME="R_Flashcards"
LOG_FILE="build_errors.log"
# 标识写在 Config.xcconfig，Local.xcconfig 里的优先
BUNDLE_ID=$(awk -F' *= *' '$1 == "APP_BUNDLE_ID" { id = $2 } END { print id }' Config.xcconfig $(ls Local.xcconfig 2>/dev/null))
APP_NAME="R_Flashcards.app"
MAC_INSTALL_PATH="/Applications/$APP_NAME"
INSTALL_DERIVED_DATA="build/install"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# 构建成功时清理日志
cleanup_log() {
    if [ -f "$LOG_FILE" ]; then
        rm "$LOG_FILE"
    fi
}

echo -e "${GREEN}🔨 R-Flashcards 构建开始...${NC}"

# 参数处理
case "${1:-}" in
    clean)
        echo -e "${YELLOW}🧹 清理构建缓存...${NC}"
        xcodebuild clean -project "$PROJECT" -scheme "$SCHEME"
        # install / ios 使用的独立 DerivedData
        rm -rf "$INSTALL_DERIVED_DATA"
        cleanup_log
        exit 0
        ;;
    eval)
        echo -e "${YELLOW}🧪 运行 live eval...${NC}"
        # xcodebuild 只把 TEST_RUNNER_ 前缀的变量传给测试进程
        export TEST_RUNNER_RFC_LIVE_EVAL=1
        for v in FLASHCARDS_OPENAI_API_KEY FLASHCARDS_DEEPSEEK_API_KEY FLASHCARDS_STEPFUN_API_KEY; do
            [ -n "${!v:-}" ] && export "TEST_RUNNER_$v=${!v}"
        done
        xcodebuild test \
            -project "$PROJECT" \
            -scheme "$SCHEME" \
            -destination 'platform=macOS' \
            ${EVAL_ONLY:+-only-testing:"$EVAL_ONLY"} \
            2>&1 | tee "$LOG_FILE"
        exit "${PIPESTATUS[0]}"
        ;;
    test)
        echo -e "${YELLOW}🧪 运行测试...${NC}"
        # 以 xcodebuild 退出码为准（不吞掉失败），日志仅用于排查
        if xcodebuild test \
            -project "$PROJECT" \
            -scheme "$SCHEME" \
            -destination 'platform=macOS' \
            2>&1 | tee "$LOG_FILE"; then
            echo -e "${GREEN}✅ 测试通过${NC}"
            cleanup_log
            exit 0
        else
            echo -e "${RED}❌ 测试失败 - 详见 $LOG_FILE${NC}"
            exit 1
        fi
        ;;
    install)
        # 「快捷指令」只收录 /Applications 中的 App；同一 bundle ID 的其他副本要从 LaunchServices 注销
        echo -e "${YELLOW}📦 构建并安装到 ${MAC_INSTALL_PATH}...${NC}"
        # 构建号 = commit 数：装机副本可与仓库直接比对
        if ! xcodebuild build -project "$PROJECT" -scheme "$SCHEME" -destination 'platform=macOS' \
            -derivedDataPath "$INSTALL_DERIVED_DATA" \
            CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" 2>&1 | tee "$LOG_FILE" >/dev/null; then
            echo -e "${RED}❌ 构建失败 - 详见 $LOG_FILE${NC}"
            exit 1
        fi
        osascript -e "quit app id \"$BUNDLE_ID\"" 2>/dev/null || true
        # 等旧进程完全退出，否则替换后 open 会报 -600
        for _ in $(seq 1 20); do pgrep -f "$MAC_INSTALL_PATH/Contents/MacOS/" >/dev/null || break; sleep 0.5; done
        # 有未关闭的面板（如编辑中）时 App 会拒绝退出：停下，不覆盖正在运行的副本
        if pgrep -f "$MAC_INSTALL_PATH/Contents/MacOS/" >/dev/null; then
            echo -e "${RED}❌ R-Flashcards 没有退出（可能有打开的编辑面板），请关闭后重试${NC}"
            exit 1
        fi
        # 先完整复制到临时位置，成功后再替换：复制失败时 /Applications 里的旧版本仍然可用
        STAGING_PATH="$MAC_INSTALL_PATH.installing"
        rm -rf "$STAGING_PATH"
        if ! ditto "$INSTALL_DERIVED_DATA/Build/Products/Debug/$APP_NAME" "$STAGING_PATH"; then
            rm -rf "$STAGING_PATH"
            echo -e "${RED}❌ 复制失败，/Applications 中的版本未改动${NC}"
            exit 1
        fi
        rm -rf "$MAC_INSTALL_PATH"
        mv "$STAGING_PATH" "$MAC_INSTALL_PATH"
        # 注销 Xcode / build.sh 构建出的其他副本（不删文件，只从 LaunchServices 移除）
        for copy in "$HOME"/Library/Developer/Xcode/DerivedData/R_Flashcards-*/Build/Products/Debug/"$APP_NAME" \
                    "$INSTALL_DERIVED_DATA/Build/Products/Debug/$APP_NAME"; do
            [ -d "$copy" ] && { "$LSREGISTER" -u "$copy" 2>/dev/null || true; }
        done
        "$LSREGISTER" -f "$MAC_INSTALL_PATH"
        open "$MAC_INSTALL_PATH"
        cleanup_log
        echo -e "${GREEN}✅ 已安装并启动 ${MAC_INSTALL_PATH}${NC}"
        exit 0
        ;;
    ios)
        # 无线安装到 iPhone（免费账号，每 7 天需重新安装）
        cd "$(dirname "${BASH_SOURCE[0]}")"
        IOS_DEVICE="${IOS_DEVICE_UDID:-${RFC_IOS_DEVICE:-$(cat .build-device 2>/dev/null || true)}}"
        if [[ ! $IOS_DEVICE =~ ^([[:xdigit:]]{8}-[[:xdigit:]]{16}|[[:xdigit:]]{40})$ ]]; then
            echo '请通过 IOS_DEVICE_UDID、RFC_IOS_DEVICE 或 .build-device 指定真机 UDID。' >&2
            exit 1
        fi
        echo -e "${YELLOW}📱 构建并安装到设备 ${IOS_DEVICE}...${NC}"
        # 构建号 = commit 数
        BUILD_NUMBER=$(git rev-list --count HEAD)
        xcodebuild build -project "$PROJECT" -scheme "$SCHEME" \
            -configuration Debug -destination "platform=iOS,id=$IOS_DEVICE" \
            -derivedDataPath "$INSTALL_DERIVED_DATA" -allowProvisioningUpdates -jobs 1 \
            CURRENT_PROJECT_VERSION="$BUILD_NUMBER" </dev/null
        IOS_APP="$INSTALL_DERIVED_DATA/Build/Products/Debug-iphoneos/$APP_NAME"
        EXPIRES=$(security cms -D -i "$IOS_APP/embedded.mobileprovision" |
            plutil -extract ExpirationDate raw -expect date -)
        xcrun devicectl device install app --device "$IOS_DEVICE" "$IOS_APP" </dev/null
        echo -e "${GREEN}✅ 已安装到 iPhone${NC}"
        printf 'EXPIRES=%s\n' "$EXPIRES"
        exit 0
        ;;
    version)
        # 对比 /Applications 已装副本与当前仓库（构建号 = commit 数）
        BUILD_NUMBER=$(git rev-list --count HEAD)
        REPO_VERSION=$(awk -F'= ' '/MARKETING_VERSION = / { gsub(/;| /, "", $2); print $2; exit }' "$PROJECT/project.pbxproj")
        echo "仓库：${REPO_VERSION} (${BUILD_NUMBER})"
        if [ ! -d "$MAC_INSTALL_PATH" ]; then
            echo -e "${YELLOW}⚠️  ${MAC_INSTALL_PATH} 不存在，未安装${NC}"
            exit 0
        fi
        INSTALLED_VERSION=$(defaults read "$MAC_INSTALL_PATH/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || echo "?")
        INSTALLED_BUILD=$(defaults read "$MAC_INSTALL_PATH/Contents/Info.plist" CFBundleVersion 2>/dev/null || echo "?")
        echo "已装：${INSTALLED_VERSION} (${INSTALLED_BUILD})"
        if [ "$INSTALLED_VERSION" = "$REPO_VERSION" ] && [ "$INSTALLED_BUILD" = "$BUILD_NUMBER" ]; then
            echo -e "${GREEN}✅ 已是当前仓库的版本${NC}"
        else
            echo -e "${YELLOW}⚠️  与仓库不一致，运行 ./build.sh install 更新${NC}"
        fi
        exit 0
        ;;
esac

# 执行构建：两个平台都要编译（iOS 能暴露 #if os(macOS) 隔离遗漏）
: > "$LOG_FILE"
for DEST in 'platform=macOS' 'generic/platform=iOS Simulator'; do
    echo -e "${YELLOW}📱 构建 ${DEST}...${NC}"
    if ! xcodebuild build \
        -project "$PROJECT" \
        -scheme "$SCHEME" \
        -destination "$DEST" \
        2>&1 | tee -a "$LOG_FILE"; then
        echo -e "${RED}❌ 构建失败（${DEST}）- 错误已记录到 $LOG_FILE${NC}"
        echo -e "${YELLOW}💡 使用 'cat build_errors.log' 查看完整错误信息${NC}"
        exit 1
    fi
done

echo -e "${GREEN}✅ 构建成功（macOS + iOS）${NC}"
cleanup_log
exit 0
