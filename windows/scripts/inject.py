#!/usr/bin/env python3
"""向 BetterFocusIDE Windows 套接字注入一条测试事件。"""
import json
import os
import socket
import sys
import time

def data_dir():
    override = os.environ.get("BETTERFOCUS_DATA_DIR")
    if override:
        return override
    if os.name == "nt":
        return os.path.join(os.environ.get("LOCALAPPDATA", os.path.expanduser("~")), "BetterFocusIDE")
    local = os.environ.get("XDG_DATA_HOME") or os.path.join(os.path.expanduser("~"), ".local", "share")
    return os.path.join(local, "BetterFocusIDE")

def main():
    event = sys.argv[1] if len(sys.argv) > 1 else "turn_finished"
    sock_path = os.path.join(data_dir(), "agent-events.sock")
    message = {
        "provider": "cursor",
        "product": "cursor",
        "event": event,
        "session_id": "inject-%d" % int(time.time()),
        "cwd": os.getcwd(),
        "host": {"name": "Cursor", "path": ""},
        "payload": {"summary": "Windows 注入测试：回合完成", "cwd": os.getcwd()},
    }
    if event == "question_requested":
        message["provider"] = "claude_code"
        message["product"] = "claude_code"
        message["payload"] = {
            "request_id": "demo",
            "questions": [{
                "id": "q1",
                "header": "选择环境",
                "question": "这次改动先在哪边验证？",
                "options": [{"label": "本机"}, {"label": "Windows 虚拟机"}],
            }],
        }
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    client.settimeout(2)
    client.connect(sock_path)
    client.sendall((json.dumps(message, ensure_ascii=False) + "\n").encode("utf-8"))
    time.sleep(1.5)
    client.close()
    print("sent", event, "to", sock_path)

if __name__ == "__main__":
    main()
