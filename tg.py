#!/usr/bin/env python3
"""Telegram bot bridge client for Muse.

Token never lives in a file: it is held by the custom.telegram connector and
applied as a surrogate in the URL path (https://api.telegram.org/bot<token>/...).

Commands:
  getme                     verify token, print bot info JSON
  poll                      long-poll getUpdates; print {"msgs":[...],"commit":{...}}
                            (does NOT advance the offset; see commit)
  commit                    read commit JSON from stdin, advance offset
  send <chat_id> -          send text from stdin (split at 4096 chars)
  proactive -               send text from stdin to the bound owner chat
  typing <chat_id>          sendChatAction typing
  bind-code                 generate a fresh one-time bind code, print it
  health                    print local state summary (no secrets)
"""
import json
import os
import secrets
import sys
import time
import urllib.error
import urllib.request

sys.path.insert(0, "/opt/muse/skills/custom-connector-setup/bin")
from dynamic_credentials import dynamic_credential_entry  # noqa: E402

DATA_DIR = os.environ.get("TG_BRIDGE_DATA_DIR", os.path.expanduser("~/telegram-bridge-data"))
STATE_PATH = os.path.join(DATA_DIR, "state.json")
UNKNOWN_PATH = os.path.join(DATA_DIR, "unknown_senders.json")
CONNECTOR = "custom.telegram"
HOSTS = ["api.telegram.org"]


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        raise RuntimeError("redirect refused")


def load_state():
    try:
        with open(STATE_PATH, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def save_state(state):
    os.makedirs(DATA_DIR, exist_ok=True)
    tmp = STATE_PATH + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(state, f, ensure_ascii=False)
    os.replace(tmp, STATE_PATH)


def api(method, params=None, timeout=35):
    # NOTE: do not URL-quote the surrogate here. The bundled
    # url_with_surrogate_path_segment quotes it (hsurr%3A...), and then the
    # egress swap does not happen for Telegram's /bot<token>/ path (404).
    # Unquoted hsurr:... in the path swaps correctly (verified 2026-12-10).
    surrogate = str(dynamic_credential_entry(CONNECTOR)["surrogate"]).strip()
    url = f"https://api.telegram.org/bot{surrogate}/{method}"
    data = json.dumps(params or {}).encode("utf-8")
    req = urllib.request.Request(
        url, data=data, headers={"Content-Type": "application/json"}, method="POST"
    )
    try:
        with urllib.request.build_opener(NoRedirect()).open(req, timeout=timeout) as resp:
            body = json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        try:
            body = json.loads(e.read().decode("utf-8"))
        except Exception:
            body = {"ok": False, "error_code": e.code, "description": str(e)}
    if not body.get("ok"):
        code = body.get("error_code")
        desc = body.get("description", "")
        if code in (401, 404):
            raise SystemExit(f"TOKEN_INVALID {code} {desc}")
        raise SystemExit(f"POLL_ERROR {code} {desc}")
    return body.get("result")


def send_text(chat_id, text):
    text = text.strip()
    if not text:
        return
    for i in range(0, len(text), 4000):
        api("sendMessage", {"chat_id": chat_id, "text": text[i:i + 4000]}, timeout=20)


def normalize(update):
    msg = update.get("message") or {}
    chat = msg.get("chat") or {}
    sender = msg.get("from") or {}
    out = {
        "update_id": update.get("update_id"),
        "message_id": msg.get("message_id"),
        "chat_id": chat.get("id"),
        "chat_type": chat.get("type"),
        "from_id": sender.get("id"),
        "from_username": sender.get("username"),
        "date": msg.get("date"),
        "text": msg.get("text") or msg.get("caption") or "",
    }
    reply = msg.get("reply_to_message") or {}
    if reply:
        out["reply_to_text"] = reply.get("text") or reply.get("caption") or ""
    for kind in ("photo", "document", "voice", "audio", "video", "sticker"):
        if msg.get(kind):
            item = msg[kind]
            if kind == "photo" and isinstance(item, list) and item:
                item = item[-1]
            out["media_kind"] = kind
            out["media_file_id"] = item.get("file_id") if isinstance(item, dict) else None
            out["media_file_name"] = item.get("file_name") if isinstance(item, dict) else None
            break
    return out


def cmd_poll():
    state = load_state()
    offset = state.get("offset")
    params = {"timeout": 25, "allowed_updates": ["message"]}
    if offset is not None:
        params["offset"] = offset
    updates = api("getUpdates", params, timeout=35) or []
    owner_id = state.get("owner_id")
    msgs = []
    next_offset = offset
    changed = False
    for update in updates:
        uid = update.get("update_id")
        if isinstance(uid, int):
            next_offset = max(next_offset or 0, uid + 1)
        m = normalize(update)
        text = (m["text"] or "").strip()
        # One-time owner binding: /bind <code> in a private chat.
        if not owner_id and m["chat_type"] == "private" and text.startswith("/bind"):
            code = text[5:].strip()
            expected = state.get("bind_code")
            expires = state.get("bind_code_expires", 0)
            if expected and code == expected and time.time() < expires:
                state["owner_id"] = m["from_id"]
                state["owner_chat_id"] = m["chat_id"]
                state["owner_username"] = m.get("from_username")
                state.pop("bind_code", None)
                state.pop("bind_code_expires", None)
                owner_id = m["from_id"]
                changed = True
                try:
                    send_text(m["chat_id"], "绑定成功 ✅ 以后直接在这里跟我说话就行。")
                except SystemExit:
                    pass
                msgs.append({**m, "text": "[系统] 主人刚完成 Telegram 机器人绑定，跟她打个招呼确认接通。"})
            else:
                try:
                    send_text(m["chat_id"], "绑定码不对或已过期，去 Muse 主聊天里重新拿一个。")
                except SystemExit:
                    pass
            continue
        if owner_id and m["from_id"] == owner_id and m["chat_type"] == "private":
            if text == "/start":
                m["text"] = "[系统] 主人在 Telegram 机器人里点了 Start，跟她打个招呼。"
            msgs.append(m)
        elif m["from_id"]:
            # Unknown sender: record, never reply, never queue.
            try:
                with open(UNKNOWN_PATH, encoding="utf-8") as f:
                    unknown = json.load(f)
            except (OSError, ValueError):
                unknown = {}
            unknown[str(m["from_id"])] = {
                "username": m.get("from_username"),
                "chat_type": m["chat_type"],
                "last_seen": int(time.time()),
            }
            os.makedirs(DATA_DIR, exist_ok=True)
            with open(UNKNOWN_PATH, "w", encoding="utf-8") as f:
                json.dump(unknown, f, ensure_ascii=False)
    if changed:
        save_state(state)
    print(json.dumps({"msgs": msgs, "commit": {"offset": next_offset}}, ensure_ascii=False))


def cmd_commit():
    payload = json.load(sys.stdin)
    state = load_state()
    if payload.get("offset") is not None:
        state["offset"] = payload["offset"]
        save_state(state)
    print("OK")


def main():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    cmd = sys.argv[1]
    if cmd == "getme":
        print(json.dumps(api("getMe", {}, timeout=20), ensure_ascii=False))
    elif cmd == "poll":
        cmd_poll()
    elif cmd == "commit":
        cmd_commit()
    elif cmd == "send":
        send_text(int(sys.argv[2]), sys.stdin.read())
        print("SENT")
    elif cmd == "proactive":
        state = load_state()
        if not state.get("owner_chat_id"):
            raise SystemExit("NO_OWNER bound yet")
        send_text(state["owner_chat_id"], sys.stdin.read())
        print("SENT")
    elif cmd == "typing":
        api("sendChatAction", {"chat_id": int(sys.argv[2]), "action": "typing"}, timeout=15)
        print("OK")
    elif cmd == "bind-code":
        state = load_state()
        code = secrets.token_hex(3)
        state["bind_code"] = code
        state["bind_code_expires"] = int(time.time()) + 1800
        save_state(state)
        print(code)
    elif cmd == "health":
        state = load_state()
        print(json.dumps({
            "owner_bound": bool(state.get("owner_id")),
            "owner_username": state.get("owner_username"),
            "offset": state.get("offset"),
            "bind_code_pending": bool(state.get("bind_code")),
        }, ensure_ascii=False))
    else:
        raise SystemExit(f"unknown command {cmd}")


if __name__ == "__main__":
    main()
