#!/usr/bin/env bash
# telegram-muse-bridge 安装/更新脚本
# 把桥客户端和 hook 脚本装到 Muse 的工作目录，建好数据目录并做语法检查。
# 不处理 token：token 通过 Muse 的 custom connector 安全页面录入（见 AGENTS.md 第 2 步）。
# 重复运行安全：覆盖旧版本即完成更新，状态文件不受影响。
set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BRIDGE_DIR="$HOME/workspace/telegram-bridge"
HOOKS_DIR="$HOME/hooks/scripts"
STATE_DIR="$HOME/hooks/state"
DATA_DIR="$HOME/telegram-bridge-data"

mkdir -p "$BRIDGE_DIR" "$HOOKS_DIR" "$STATE_DIR" "$DATA_DIR"
chmod 700 "$DATA_DIR"

cp "$SRC_DIR/tg.py" "$BRIDGE_DIR/tg.py"
cp "$SRC_DIR/hooks/telegram-watch.sh" "$HOOKS_DIR/telegram-watch.sh"
chmod +x "$BRIDGE_DIR/tg.py" "$HOOKS_DIR/telegram-watch.sh"

python3 -m py_compile "$BRIDGE_DIR/tg.py"
bash -n "$HOOKS_DIR/telegram-watch.sh"

echo "安装完成："
echo "  客户端    $BRIDGE_DIR/tg.py"
echo "  hook 脚本 $HOOKS_DIR/telegram-watch.sh"
echo "  数据目录  $DATA_DIR"
echo ""
echo "下一步（见 AGENTS.md / docs/DEPLOYMENT.md）："
echo "  1. 确认 custom.telegram 连接器已注册（token 在安全页面录入，不要发到聊天里）"
echo "  2. 验证 token：python3 $BRIDGE_DIR/tg.py getme"
echo "  3. 创建 hook telegram-bridge（参数见 hooks/hook-definition.example.json），dry-run 后 enable"
echo "  4. 生成绑定码：python3 $BRIDGE_DIR/tg.py bind-code"
echo "     在机器人私聊发送 /bind <码> 完成主人绑定"
