#!/usr/bin/env bash
# Telegram 机器人桥：长轮询收消息（hook 版，仿微信 iLink 桥）
# poll 只拉取不推进 offset，批次原子落盘 pending 后才 commit。
# token 不在本脚本/文件里，由 custom.telegram 连接器以 surrogate 注入。
set -euo pipefail
source "$HATCH_HOOK_RUNTIME"

CLIENT="$HOME/workspace/telegram-bridge/tg.py"
STATE_DIR="$HOME/hooks/state"
mkdir -p "$STATE_DIR"
exec 9>"$STATE_DIR/telegram-watch.lock"
if ! flock -n 9; then
  exit 0
fi
touch "$STATE_DIR/telegram-heartbeat"
PENDING=$STATE_DIR/telegram-pending.json
PROC=$STATE_DIR/telegram-processing.json
COMMIT_PENDING=$STATE_DIR/telegram-commit-pending.json
ALERT=$HOME/telegram-bridge-data/alert-state.json
mkdir -p "$HOME/telegram-bridge-data"
DRY=${HATCH_HOOK_DRY_RUN:-0}
NOW=$(date +%s)

queue_count() {
  local path=$1 n iso
  [ -s "$path" ] || { echo 0; return; }
  if ! jq -e 'type == "object" and (.msgs | type == "array")' "$path" >/dev/null 2>&1; then
    iso="$path.corrupt-$(date +%s)-$$"
    mv "$path" "$iso" 2>/dev/null || true
    log "PENDING_CORRUPT: quarantined $path as $iso"
    echo 0
    return
  fi
  n=$(jq '[.msgs[]?] | length' "$path" 2>/dev/null || echo 0)
  echo "${n:-0}"
}

astate() { jq -r ".$1 // 0" "$ALERT" 2>/dev/null || echo 0; }
aset() {
  [ "$DRY" = "1" ] && return 0
  local tmp="$ALERT.tmp.$$"
  if [ -f "$ALERT" ]; then
    jq --argjson v "$2" ".$1 = \$v" "$ALERT" > "$tmp" 2>/dev/null || echo '{}' > "$tmp"
  else
    jq -n --argjson v "$2" "{\"$1\": \$v}" > "$tmp" 2>/dev/null || echo '{}' > "$tmp"
  fi
  mv "$tmp" "$ALERT" 2>/dev/null || true
}

flush_commit_pending() {
  [ -f "$COMMIT_PENDING" ] || return 0
  [ "$DRY" = "1" ] && return 0
  if jq -c '.' "$COMMIT_PENDING" 2>/dev/null | python3 "$CLIENT" commit >/dev/null 2>&1; then
    rm -f "$COMMIT_PENDING"
    return 0
  fi
  log "telegram commit retry failed, poll skipped"
  return 1
}

# worker 卡住回收（ctime 判断认领时间，理由同微信桥）
pending_msgs=$(queue_count "$PENDING")
if [ -f "$PROC" ] && [ "${pending_msgs:-0}" -eq 0 ] && [ -n "$(find "$PROC" -cmin +10 2>/dev/null || true)" ]; then
  mv "$PROC" "$PENDING"
  log "recovered stale telegram processing file to pending"
fi

if [ -s "$PENDING" ]; then
  cnt=$(queue_count "$PENDING")
  if [ "$cnt" -gt 0 ] 2>/dev/null; then
    wake "pending_telegram_messages" "{\"count\":$cnt,\"pending_file\":\"$PENDING\"}"
  else
    silent "telegram pending file empty"
  fi
elif ! flush_commit_pending; then
  silent "telegram commit retry pending, poll skipped"
else
  out=$(timeout 60 python3 "$CLIENT" poll 2>/dev/null || true)
  if [[ "$out" == TOKEN_INVALID* ]]; then
    last=$(astate token_last)
    if [ $((NOW - last)) -ge 3600 ]; then
      aset token_last "$NOW"
      if [ "$DRY" != "1" ]; then
        wake "telegram_token_invalid" "{}"
      else
        silent "dry-run: would wake telegram_token_invalid"
      fi
    else
      silent "telegram token invalid, alert throttled"
    fi
  elif [[ "$out" == POLL_ERROR* ]] || ! printf '%s' "$out" | jq -e 'type == "object" and has("msgs")' >/dev/null 2>&1; then
    err_since=$(astate err_since)
    if [ "$err_since" -eq 0 ]; then aset err_since "$NOW"; err_since=$NOW; fi
    err_last=$(astate err_last)
    err_dur=$((NOW - err_since))
    if [ "$err_dur" -ge 600 ] && { [ "$err_last" -eq 0 ] || [ $((NOW - err_last)) -ge 3600 ]; }; then
      aset err_last "$NOW"
      if [ "$DRY" != "1" ]; then
        wake "telegram_poll_failing" "{\"minutes\":$((err_dur / 60))}"
      else
        silent "dry-run: would wake telegram_poll_failing"
      fi
    else
      silent "telegram poll error"
    fi
  else
    recovered=""
    if [ "$(astate err_since)" -gt 0 ]; then
      if [ "$(astate err_last)" -gt 0 ]; then
        recovered="{\"kind\":\"poll_error\",\"minutes\":$(( (NOW - $(astate err_since)) / 60 ))}"
      fi
      aset err_since 0; aset err_last 0
    fi
    aset token_last 0
    cnt=$(printf '%s' "$out" | jq '[.msgs[]?] | length' 2>/dev/null || echo 0)
    commit_json=$(printf '%s' "$out" | jq -c '.commit // empty' 2>/dev/null || true)
    do_commit() {
      if [ "$DRY" != "1" ] && [ -n "$commit_json" ]; then
        local ctmp="$COMMIT_PENDING.tmp.$$"
        printf '%s' "$commit_json" > "$ctmp" && mv "$ctmp" "$COMMIT_PENDING"
        if printf '%s' "$commit_json" | python3 "$CLIENT" commit >/dev/null 2>&1; then
          rm -f "$COMMIT_PENDING"
        else
          log "telegram COMMIT_FAILED, payload kept for retry"
        fi
      fi
    }
    if [ "${cnt:-0}" -gt 0 ] 2>/dev/null; then
      if [ "$DRY" = "1" ]; then
        silent "dry-run: $cnt telegram messages fetched, left uncommitted"
      else
        tmp="$PENDING.tmp.$$"
        printf '%s' "$out" | jq -c '{msgs}' > "$tmp"
        mv "$tmp" "$PENDING"
        chat_id=$(jq -r '.msgs[0].chat_id // empty' "$PENDING" 2>/dev/null || true)
        if [ -n "$chat_id" ]; then
          python3 "$CLIENT" typing "$chat_id" >/dev/null 2>&1 || true
        fi
        do_commit
        rec_extra=""
        if [ -n "$recovered" ]; then rec_extra=",\"recovered\":$recovered"; fi
        wake "new_telegram_messages" "{\"count\":$cnt,\"pending_file\":\"$PENDING\"$rec_extra}"
      fi
    elif [ -n "$recovered" ]; then
      do_commit
      if [ "$DRY" != "1" ]; then
        wake "telegram_recovered" "$recovered"
      else
        silent "dry-run: would wake telegram_recovered"
      fi
    else
      do_commit
      silent "no new telegram messages"
    fi
  fi
fi
