"""Server-side merchant example. Defaults to printing a non-secret request."""
import argparse
import json
import os
import pathlib
import ssl
import stat
import urllib.error
import urllib.parse
import urllib.request

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", required=True, help="HTTPS FWD origin")
    parser.add_argument("--operation", required=True)
    parser.add_argument("--order-key", required=True)
    parser.add_argument("--idempotency-key", required=True)
    parser.add_argument("--amount", required=True)
    parser.add_argument("--currency", choices=["USD", "EUR"], required=True)
    parser.add_argument("--send", action="store_true", help="Submit the order")
    args = parser.parse_args()
    origin = urllib.parse.urlsplit(args.base)
    if origin.scheme != "https" or not origin.hostname or origin.username or origin.password or origin.path not in ("", "/") or origin.query or origin.fragment:
        parser.error("base must be an HTTPS origin")
    payload = {"operationId": args.operation, "orderKey": args.order_key,
               "amount": args.amount, "currency": args.currency}
    if not args.send:
        print(json.dumps(payload))
        return
    path = pathlib.Path(os.environ["FWD_MERCHANT_TOKEN_FILE"])
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_mode & 0o077:
        raise SystemExit("Unsafe credential file")
    with path.open("rb") as f:
        opened = os.fstat(f.fileno())
        if (opened.st_dev, opened.st_ino) != (info.st_dev, info.st_ino):
            raise SystemExit("Credential file changed")
        token = f.read(256).decode("ascii").strip()
        if f.read(1) or not token.startswith("fwd_live_"):
            raise SystemExit("Invalid production credential")
    req = urllib.request.Request(args.base.rstrip("/") + "/v1/merchant/orders",
        data=json.dumps(payload).encode(), method="POST",
        headers={"Authorization": "Bearer " + token, "Content-Type": "application/json",
                 "Idempotency-Key": args.idempotency_key})
    opener = urllib.request.build_opener(NoRedirect(), urllib.request.HTTPSHandler(context=ssl.create_default_context()))
    try:
        with opener.open(req, timeout=15) as response:
            result = json.load(response)
            print(json.dumps({k: result.get(k) for k in ("orderId", "reference", "state")}))
    except (urllib.error.URLError, TimeoutError, ValueError):
        raise SystemExit("Outcome unknown or rejected. Query the operation and retry with the same key.") from None

if __name__ == "__main__":
    main()
