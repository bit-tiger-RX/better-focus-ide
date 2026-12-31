# BetterFocusIDE 线协议

macOS 与 Windows 共用这一份约定。字段名不另发明。

## 入站

宿主 hook / 插件连本机套接字，发送一行 JSON，以 `\n` 结束。

- macOS：`~/Library/Application Support/BetterFocusIDE/agent-events.sock`
- Windows：`%LOCALAPPDATA%\BetterFocusIDE\agent-events.sock`

顶层字段见 `Sources/BetterFocusIDE/Models/AgentSocketMessage.swift`：

- `provider` / `product`
- `event`
- `session_id`
- `payload`
- `host`（`bundle` / `name` / `path` / `url`）
- `cwd`（必须在顶层）

事件名包括 `question_requested`、`permission_requested`、`permission_notice`、`turn_finished`、`todo_updated`、`session_ended` 等。

## 出站

岛不回写套接字。答案写到 `answers/`：

- 提问：`<session>_<question>.json`，有 `request_id` 时为 `<session>_<request>_<question>.json`
- 权限：`<session>_perm-<request>.json`

基础字段：`answer_index`、`answer_label`、`timestamp`。权限另有 `decision`。

## 设置

`settings.json` 结构为 `{ "version": 1, "values": { ... } }`。hook 读 `values.questionEnabled` 等驼峰键。
