#!/usr/bin/env python3
"""Verify bot identity; set the webhook only with --apply. Never print tokens."""
import argparse
import http.client
import json
import os
import re
import stat

p = argparse.ArgumentParser()
p.add_argument("--token-file", required=True)
p.add_argument("--secret-file", required=True)
p.add_argument("--apply", action="store_true")
args = p.parse_args()

def read_private(path):
    info = os.lstat(path)
    if not stat.S_ISREG(info.st_mode) or info.st_mode & 0o077:
        raise ValueError("Unsafe secret file")
    with open(path, encoding="utf-8") as f:
        return f.read(4097).strip()

def call(token, method, body):
    conn = http.client.HTTPSConnection("api.telegram.org", timeout=20)
    try:
        conn.request("POST", "/bot" + token + "/" + method,
                     json.dumps(body), {"Content-Type": "application/json"})
        response = conn.getresponse()
        data = json.loads(response.read(65536))
        if response.status != 200 or not data.get("ok"):
            raise ValueError("Telegram API rejected request")
        return data["result"]
    finally:
        conn.close()

try:
    token = read_private(args.token_file)
    secret = read_private(args.secret_file)
    if not re.fullmatch(r"[0-9]+:[A-Za-z0-9_-]+", token):
        raise ValueError("Invalid token format")
    if not re.fullmatch(r"[A-Za-z0-9_-]{32,256}", secret):
        raise ValueError("Invalid webhook secret")
    if call(token, "getMe", {}).get("username", "").lower() != "vchapp":
        raise ValueError("Unexpected bot")
    if args.apply:
        call(token, "setWebhook", {"url": "https://fwd.foxwd.tech/telegram/webhook",
             "secret_token": secret, "drop_pending_updates": False,
             "allowed_updates": ["message", "callback_query"]})
        call(token, "setChatMenuButton", {"menu_button": {"type": "web_app", "text": "FWD",
             "web_app": {"url": "https://fwd.foxwd.tech/production/"}}})
        if call(token, "getWebhookInfo", {}).get("url") != "https://fwd.foxwd.tech/telegram/webhook":
            raise ValueError("Webhook verification failed")
    print("Bot verified." if not args.apply else "Bot verified and webhook configured.")
except Exception:
    raise SystemExit("Telegram verification or configuration failed; check private inputs and connectivity.")
