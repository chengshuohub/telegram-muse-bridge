# AGENTS.md — 给部署这个桥的 Muse

用户把这个仓库发给你，意思是：把 Telegram 机器人桥部署到**这个用户自己的** Muse 里。按下面顺序做，不要跳步。详细背景和排障见 `docs/DEPLOYMENT.md`。

## 安全红线（先读）

- bot token 是密码。**绝不**让用户把 token 发到聊天里，绝不把 token 写进任何文件、命令参数、环境变量或日志。token 只能通过 `credentials.request_api_access` 的安全页面录入。
- 桥只接收发给机器人本人的私聊。不要试图读取用户其他 Telegram 聊天、联系人或群聊，Bot API 也做不到。
- 陌生人发给机器人的消息只记录、不回复。加新发信人必须由主人在 Muse 主聊天里确认，绝不在 Telegram 对话里批准。
- 发送失败不要手动重试，防重复消息。

## 部署步骤

### 1. 让用户创建机器人

告诉用户：在 Telegram 里找官方 @BotFather，发 `/newbot`，先填显示名，再填以 `bot` 结尾且全网唯一的用户名，拿到 token 后**不要发到聊天里**，等下一步的安全页面。

### 2. 注册 token 连接器

调用 `credentials.request_api_access`，参数原样使用：

```json
{
  "provider": "telegram",
  "auth_scheme": "api_key",
  "placement": "url_path_segment:/bot{}",
  "api_hosts": ["api.telegram.org"]
}
```

把返回的安全链接发给用户填写。用户提交后对话会自动恢复，再继续下一步。连接器注册为 `custom.telegram`。

### 3. 安装文件

在仓库目录运行：

```bash
bash install.sh
```

它会把 `tg.py` 装到 `~/workspace/telegram-bridge/tg.py`，把 `hooks/telegram-watch.sh` 装到 `~/hooks/scripts/telegram-watch.sh`，建好数据目录并做语法检查。它不处理 token。

### 4. 验证 token

```bash
python3 ~/workspace/telegram-bridge/tg.py getme
```

成功会返回机器人 JSON（含 username）。如果报 `TOKEN_INVALID 404`，先检查 tg.py 里 surrogate 是否未编码拼接（见 README「踩过的坑」），不要急着让用户重填；401 才是 token 本身无效。

### 5. 创建 hook

用 hooks 工具创建，参数见 `hooks/hook-definition.example.json`：id `telegram-bridge`，脚本 `~/hooks/scripts/telegram-watch.sh`，每 5 秒轮询，脚本超时 120 秒，交付到主聊天。prompt 用 `hooks/worker-prompt.md` 的全文（按用户作息和边界适当改第 6 条）。

创建后先 `dry_run`：正常结果是 silent「no new telegram messages」（长轮询约 25 秒）。dry-run 通过再 `enable`。

### 6. 绑定主人

```bash
python3 ~/workspace/telegram-bridge/tg.py bind-code
```

把生成的一次性码（30 分钟有效）告诉用户，让他在机器人私聊发送 `/bind <码>`。绑定成功机器人会回复确认，并有一条系统消息入队，worker 会在 Telegram 里打招呼。之后用 `tg.py health` 确认 `owner_bound: true`。

### 7. 收尾

- 在 `~/workspace/telegram-bridge/DEPLOYMENT.md` 记下部署信息（机器人用户名、hook id、数据目录、停用方法），**不记 token**。
- 告诉用户：以后直接在 Telegram 里跟机器人说话；图片文件暂时读不了；休息时段不会主动推送。
- 建议给桥建一个跟踪项，桥停了或 token 失效时主动通知用户（hook 脚本已带告警 wake）。

## 日常运维

- 健康检查：`python3 ~/workspace/telegram-bridge/tg.py health`
- 主动推送：`printf '%s' "$text" | python3 ~/workspace/telegram-bridge/tg.py proactive -`（遵守用户休息时段）
- 停用：disable hook `telegram-bridge`
- token 失效：用户在 BotFather 用 `/revoke` 换新 token 后，`credentials.request_api_access` 带 `"reconnect": true` 和第 2 步同样的参数重新录入
- 更新代码：拉取本仓库新版，重跑 `install.sh`，hook 定义不变
