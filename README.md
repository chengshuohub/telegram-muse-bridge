# telegram-muse-bridge

把 Muse 接入 Telegram 的机器人桥：在 Telegram 里给自己的机器人发消息，Muse 收到后回复，也能主动推送。思路和微信 iLink 桥一致，走 Muse 的 hook 长轮询机制。

它只能收到发给机器人本人的私聊，看不到你账号里的其他聊天、联系人和群聊。

## 别人怎么用这个项目

**最简单的方式**：把这个仓库链接发给你的 Muse，说一句「按这个仓库的 AGENTS.md 把 Telegram 桥部署好」。仓库根目录的 `AGENTS.md` 就是写给 Muse 的部署指令，它会一步步带你建机器人、录 token、装文件、绑主人，你只需要配合扫码式的操作（建机器人、在安全页面填 token、发绑定码）。

**自己动手**：照 `docs/DEPLOYMENT.md` 完整手册走一遍，含原理图、每一步的验证方法和排障表。

仓库里有什么：

- `AGENTS.md` — 给部署 Muse 的指令（安全红线 + 7 步部署 + 运维）
- `docs/DEPLOYMENT.md` — 完整部署手册（原理、验证、排障、卸载）
- `install.sh` — 一键安装/更新脚本（装文件、建目录、语法检查，不碰 token）
- `tg.py` — 桥客户端
- `hooks/telegram-watch.sh` — hook 长轮询脚本
- `hooks/worker-prompt.md` — worker 契约全文
- `hooks/hook-definition.example.json` — hook 创建参数模板
- `connector.example.json` — token 连接器注册参数

## 工作原理

```
Telegram Bot API (getUpdates 长轮询)
        │
hooks/telegram-watch.sh   每 5 秒触发一轮，内含 25 秒长轮询
        │  有新消息 → 原子写入 pending 队列 → wake
Muse hook worker          认领队列、生成回复
        │
tg.py send                通过 Bot API 回复到 Telegram
```

- `tg.py` 是桥客户端：`getme / poll / commit / send / proactive / typing / bind-code / health`。
- `poll` 只拉取不推进 offset，批次落盘后才 `commit`，崩溃时消息会被重新拉到，宁可重复不丢失。
- 主人绑定：`tg.py bind-code` 生成 30 分钟有效的一次性码，在机器人私聊发送 `/bind <码>` 后绑定为唯一主人；陌生人消息只记录、不回复、不入队。
- token 不进任何文件：通过 Muse 的 custom connector 安全存储（`custom.telegram`，placement `url_path_segment:/bot{}`，host `api.telegram.org`），请求时以 surrogate 注入 URL 路径。

## 部署步骤

1. 在 Telegram 里找 @BotFather，发 `/newbot` 创建自己的机器人，拿到 token（不要发到任何聊天里）。
2. 在 Muse 里用 `credentials.request_api_access` 注册连接：provider `telegram`，auth_scheme `api_key`，placement `url_path_segment:/bot{}`，api_hosts `["api.telegram.org"]`，在安全页面填入 token。
3. 把 `tg.py` 放到 `~/workspace/telegram-bridge/tg.py`，把 `hooks/telegram-watch.sh` 放到 `~/hooks/scripts/` 并加可执行权限。
4. 创建 hook（id `telegram-bridge`，每 5 秒轮询，交付到主聊天），worker 契约见 `hooks/worker-prompt.md`；先 dry-run，确认无误后 enable。
5. 运行 `python3 ~/workspace/telegram-bridge/tg.py bind-code` 拿到绑定码，在机器人私聊发送 `/bind <码>` 完成绑定。

## 踩过的坑

- surrogate 必须**不加 URL 编码**地拼进 `https://api.telegram.org/bot<surrogate>/<method>`。用自带的 `url_with_surrogate_path_segment` 会把 surrogate 编码成 `hsurr%3A...`，凭据交换不发生，Telegram 返回 404（token 格式不对时是 404，格式对但无效时是 401，可以据此区分）。
- 发送失败不要手动重试，防重复消息。
- Telegram 只保留未确认的 update 24 小时，桥停机超过一天会丢消息。

## 已知限制

- 只处理主人私聊的文本消息；图片/文件/语音目前只记录 file_id，还不能下载。
- 单主人，不支持群聊。
