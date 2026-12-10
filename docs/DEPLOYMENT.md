# 部署手册

这份手册写给两类读者：想自己动手的人，和被主人派来部署的 Muse。给 Muse 的精简指令在仓库根目录 `AGENTS.md`，这里是完整版，含原理、验证和排障。

## 你需要什么

- 一个 Telegram 账号
- 一个 Muse（能用 hooks 和 custom connector 的版本）
- 不需要服务器、不需要公网 IP、不需要域名。桥是主动长轮询 Telegram 的，不接 webhook

## 第 0 步：理解它怎么工作

```
你 ──私聊──▶ Telegram 机器人 ──getUpdates 长轮询──▶ hook 脚本
                                                      │ 有消息：写入 pending 队列并 wake
                                                 Muse worker 生成回复
                                                      │ tg.py send
你 ◀──私聊── Telegram 机器人 ◀────────────────────────┘
```

三个部件各管一段：

| 部件 | 位置 | 职责 |
|---|---|---|
| `tg.py` | `~/workspace/telegram-bridge/tg.py` | 和 Bot API 说话：拉消息、发消息、绑定主人 |
| `telegram-watch.sh` | `~/hooks/scripts/` | 每 5 秒被 hook 触发一轮，内含 25 秒长轮询；有消息就落盘队列并唤醒 worker |
| hook worker | Muse 内部 | 认领队列、理解消息、生成回复、调用 `tg.py send` |

token 不在任何部件里。它存在 Muse 的安全存储（custom connector `custom.telegram`），发请求时由系统把 surrogate 换成真 token，脚本和 Muse 都看不到原文。

## 第 1 步：创建机器人（你来做，1 分钟）

1. Telegram 里搜索 **@BotFather**（官方机器人，认准蓝色对勾），发 `/newbot`
2. 按提示填显示名（比如 `Muse`），再填用户名：必须以 `bot` 结尾、全网唯一（比如 `yourname_muse_bot`）
3. BotFather 回复一串 token，形如 `123456789:AAH...`

**token 就是机器人的密码**：谁拿到它谁就能冒充机器人收发消息。不要把它发到任何聊天里（包括和 Muse 的聊天）、不要截图、不要写进文件。下一步有专门的安全页面填它。

## 第 2 步：把 token 存进 Muse（Muse 来做）

Muse 调用 `credentials.request_api_access` 注册连接，参数固定如下（见 `connector.example.json`）：

- provider：`telegram`
- auth_scheme：`api_key`
- placement：`url_path_segment:/bot{}`（Telegram 把 token 放在 URL 路径里：`https://api.telegram.org/bot<token>/<方法>`）
- api_hosts：`["api.telegram.org"]`

你会收到一个安全页面链接，在页面里粘贴 token 提交。提交后对话自动恢复，Muse 继续部署。

## 第 3 步：安装文件

在仓库目录运行：

```bash
bash install.sh
```

它做四件事：把 `tg.py` 和 hook 脚本复制到 Muse 的工作目录、建数据目录 `~/telegram-bridge-data`（权限 700）和队列目录 `~/hooks/state`、加可执行权限、跑语法检查。重复运行安全，会覆盖旧版本（这也是更新方式）。

## 第 4 步：验证 token 通不通

```bash
python3 ~/workspace/telegram-bridge/tg.py getme
```

返回机器人信息 JSON（含 `username`）就是通了。报错看文末排障表。

## 第 5 步：创建并启用 hook

Muse 用 hooks 工具创建（参数模板见 `hooks/hook-definition.example.json`，prompt 全文见 `hooks/worker-prompt.md`）：

- id：`telegram-bridge`
- 脚本：`~/hooks/scripts/telegram-watch.sh`
- 轮询间隔：5 秒（脚本内部长轮询 25 秒，有消息立刻返回，实际延迟约 1 秒级）
- 脚本超时：120 秒
- 交付：主聊天（worker 的执行摘要回到主聊天，回复本身发到 Telegram）

先 dry-run 验证：正常是等约 25 秒后 silent，原因是 `no new telegram messages`。通过后再 enable。

## 第 6 步：绑定主人

```bash
python3 ~/workspace/telegram-bridge/tg.py bind-code
```

输出一个 6 位十六进制一次性码，30 分钟有效。你在 Telegram 打开自己的机器人，点 Start，发送：

```
/bind <码>
```

机器人回复「绑定成功」即完成。为什么要绑定码：机器人用户名是公开的，任何人都能给它发消息；绑定码保证第一个成为「主人」的是你本人。绑定后陌生人的消息只记录在 `~/telegram-bridge-data/unknown_senders.json`，不回复、不入队。

验证：`python3 ~/workspace/telegram-bridge/tg.py health` 应显示 `"owner_bound": true`。

## 第 7 步：开始用

直接在 Telegram 里跟机器人聊天。Muse 也能主动推送（`tg.py proactive`），但应遵守你的休息时段，不要半夜打扰。

## 文件清单

仓库内：

- `tg.py` — 桥客户端（getme/poll/commit/send/proactive/typing/bind-code/health）
- `hooks/telegram-watch.sh` — hook 轮询脚本（队列、去重、告警状态机）
- `hooks/worker-prompt.md` — worker 契约全文
- `hooks/hook-definition.example.json` — hook 创建参数模板
- `connector.example.json` — token 连接器注册参数
- `install.sh` — 安装/更新脚本
- `AGENTS.md` — 给部署 Muse 的指令
- `docs/DEPLOYMENT.md` — 本手册

部署后生成（不在仓库里，也不要提交到任何仓库）：

- `~/telegram-bridge-data/state.json` — offset、主人 id、绑定码
- `~/telegram-bridge-data/unknown_senders.json` — 陌生人记录
- `~/telegram-bridge-data/alert-state.json` — 告警节流状态
- `~/hooks/state/telegram-pending.json` — 待处理消息队列
- `~/hooks/state/telegram-heartbeat` — 存活心跳

## 排障

| 症状 | 原因 | 处理 |
|---|---|---|
| `TOKEN_INVALID 404` | 请求 URL 里 token 格式不对，多半是 surrogate 被 URL 编码了（`hsurr%3A...`），凭据交换没发生 | 确认 tg.py 用未编码方式拼 URL（仓库版已修好）；别用自带 `url_with_surrogate_path_segment` |
| `TOKEN_INVALID 401` | token 本身无效：填错了、或在 BotFather 里 revoke 过 | BotFather `/mybots` 查看或 `/revoke` 换新，再用 reconnect 重新录入 |
| 机器人不回复 | hook 没启用 / worker 卡住 / 没绑定 | 依次查：hook 是否 enabled；`tg.py health` 是否已绑定；队列文件是否积压（processing 超 10 分钟会被脚本自动回收） |
| 绑定码不对 | 码过期（30 分钟）或已用过 | 重新 `bind-code` 生成 |
| 发消息很久才回 | 长轮询被网络切断后重试 | 一般自愈；连续失败 10 分钟 hook 会主动告警到主聊天 |
| 主聊天收到 token_invalid 告警 | token 被 revoke 或连接器被删 | 按 401 处理；告警每小时最多一次，不会刷屏 |

## 停用与卸载

- 暂停：disable hook `telegram-bridge`，机器人立刻不再回复（消息在 Telegram 服务器保留 24 小时）
- 彻底卸载：disable 并删除 hook，删 `~/hooks/scripts/telegram-watch.sh`、`~/workspace/telegram-bridge`、`~/telegram-bridge-data`，在 Muse 连接器设置里断开 `custom.telegram`，最后在 BotFather 用 `/deletebot` 删掉机器人

## 已知限制

- 只处理主人私聊文本；图片/文件/语音只记录 file_id，还不能下载（欢迎 PR）
- 单主人，不支持群聊（机器人被拉进群也不会回复）
- Telegram 只保留未确认 update 24 小时，桥停机超过一天会丢消息
- 回复是纯文本，不渲染 Markdown（避免转义错误导致发送失败）
