"""Synchronous stdio MCP client for local Office comparison scripts."""
from contextlib import contextmanager
import json
import os
import subprocess
from threading import Timer


@contextmanager
def server(binary, root, *, accept_rpc_errors=False):
    env = dict(os.environ, HOME=str(root), USERPROFILE=str(root), TMPDIR=str(root))
    with subprocess.Popen([binary, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env,
                          cwd=root, encoding="utf-8") as proc:
        watchdog = Timer(60, proc.kill)
        watchdog.start()
        seq = 0

        def send(method, params, notify=False):
            nonlocal seq
            request = dict(jsonrpc="2.0", method=method, params=params)
            if not notify:
                seq += 1
                request["id"] = seq
            proc.stdin.write(json.dumps(request) + "\n")
            proc.stdin.flush()
            if not notify:
                for line in proc.stdout:
                    reply = json.loads(line)
                    if reply.get("id") == seq:
                        if accept_rpc_errors and "error" in reply:
                            return reply["error"]
                        return reply["result"]
                raise AssertionError(f"{binary.name} exited during {method}")

        def tool(name, **args):
            if name == "tools/list":
                return send(name, {})["tools"]
            result = send("tools/call", dict(name="office_" + name, arguments=args))
            if accept_rpc_errors and "code" in result:
                return result
            data = result["structuredContent"]
            if bool(result.get("isError")) != ("code" in data) or json.loads(result["content"][0]["text"]) != data:
                raise AssertionError((name, data))
            return data

        try:
            send("initialize", dict(protocolVersion="2024-11-05", capabilities={},
                                    clientInfo=dict(name="path-tests", version="1")))
            send("notifications/initialized", {}, True)
            yield tool
        finally:
            proc.stdin.close()
            try:
                proc.wait(timeout=10)
            finally:
                watchdog.cancel()
