"""Observe KOffice's native provider in an isolated HOME. No third-party installer."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

import gate_ga as ga

KEY = "mcp.office_install_compat"
NAME = "office_install_compat"
CALL = dict(method="tools/call", params=dict(name=NAME, arguments={}))


def sandbox(folder):
    env = {k: v for k, v in os.environ.items() if k.upper() in ("PATH", "SYSTEMROOT", "WINDIR")}
    env.update(HOME=str(folder), USERPROFILE=str(folder), TMPDIR=str(folder), TMP=str(folder), TEMP=str(folder))
    return dict(cwd=folder, env=env, timeout=30, stderr=subprocess.PIPE)


def rpc(cli, options, *, reject=None, **flags):
    # Only called after the read-only native CLI probe in observe().
    init = dict(id=1, method="initialize", params=dict(protocolVersion="2024-11-05", capabilities={},
                                                     clientInfo=dict(name="koffice-candidate", version="1")))
    messages = [init, dict(method="notifications/initialized"), dict(id=2, method="tools/list", params={}),
                dict(CALL, id=3), dict(CALL, id=4)]
    request = "".join(json.dumps(dict(m, jsonrpc="2.0")) + "\n" for m in messages).encode()
    env = {**options["env"], **flags}
    result = subprocess.check_output([cli, "mcp"], input=request, **{**options, "env": env})
    rows = [ga.parse(line) for line in result.splitlines()]
    ga.require([r["id"] for r in rows] == [1, 2, 3, 4] and all(r["jsonrpc"] == "2.0" for r in rows),
               "unexpected MCP transcript")
    server = rows[0]["result"]["serverInfo"]
    tools = rows[1]["result"]["tools"]
    inventory = ga.parse((ga.ROOT / "verification/baseline/office.json").read_bytes())["mcp"]
    ga.require(sorted(item["name"] for item in tools) == sorted(inventory), "unexpected tool inventory")
    schema = next(t["inputSchema"] for t in tools if t["name"] == NAME)
    results = []
    for reply in rows[2:]:
        payload = reply["result"]
        ga.require(payload["isError"] is (reject is not None) and len(payload["content"]) == 1
                   and payload["content"][0]["type"] == "text", f"unexpected compatibility result: {payload}")
        data = ga.parse(payload["content"][0]["text"])
        if reject:
            ga.require(data["code"] == reject, f"expected {reject}: {data}")
        results.append(data)
    ga.require(ga.canonical(results[0]) == ga.canonical(results[1]), "repeated request was inconsistent")
    return server, schema, results[0]


def status(cli, options):
    return ga.parse(subprocess.check_output([cli, "compat", "status", "--json"], **options))["data"]


def observe(cli):
    cli = cli.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="koffice compat ") as temp:
        home = Path(temp).resolve()
        options = sandbox(home)
        version = ga.parse(subprocess.check_output([cli, "--version", "--json"], **options))["data"]["version"]
        missing = status(cli, options)
        ga.require(missing["runtime"] == "koffice-pure-k" and missing["source"] == "missing" and missing["available"] is False
                   and missing["path"] is None and missing["version"] is None, "unexpected initial state")
        for name in ("ASTER_NO_AUTO_INSTALL", "ASTER_OFFLINE", "KOFFICE_NO_AUTO_INSTALL"):
            rpc(cli, options, reject="use.office.auto_install_disabled", **{name: "yes"})
        rpc(cli, options, reject="use.first_use.policy_invalid", ASTER_OFFLINE="sometimes")
        rpc(cli, options, reject="use.office.explicit_provider_invalid", ASTER_OFFICECLI_EXECUTABLE=str(home / "absent"))
        ga.require(not list(home.iterdir()), "status or denied installation changed the private home")
        server, schema, info = rpc(cli, options)
        managed = home / ".koffice-compat"
        installed = managed / version / "koffice-cli"
        ga.require(info["source"] == "managed" and info["path"] == str(installed) and
                   info["managedRoot"] == str(managed) and info["available"] is True,
                   "installation path or availability mismatch")
        ga.require(not installed.is_symlink() and installed.stat().st_mode & 0o777 == 0o700
                   and ga.hash_file(installed) == ga.hash_file(cli) == info["artifactSha256"]
                   and installed.stat().st_size == info["artifactBytes"], "incorrect installed bytes")
        ga.require(status(cli, options) == info, "CLI status disagrees with MCP")
        invoked = ga.parse(subprocess.check_output([installed, "--version", "--json"], **options))
        stamp = installed.stat()
        _, _, again = rpc(cli, options, ASTER_OFFLINE="true")
        ga.require(again == info and installed.stat().st_ino == stamp.st_ino
                   and installed.stat().st_mtime_ns == stamp.st_mtime_ns, "an idempotent request rewrote the provider")
        _, _, explicit = rpc(cli, options, KOFFICE_COMPAT_EXECUTABLE=str(cli), ASTER_NO_AUTO_INSTALL="1")
        ga.require(explicit["source"] == "environment" and explicit["path"] == str(cli),
                   "explicit trusted provider was ignored")
        rpc(cli, options, reject="use.office.explicit_provider_invalid", KOFFICE_COMPAT_EXECUTABLE=str(home / "absent-other"))
        installed.write_bytes(b"damaged")
        ga.require(status(cli, options)["available"] is False, "damage was not detected")
        rpc(cli, options, reject="use.office.auto_install_disabled", KOFFICE_NO_AUTO_INSTALL="1")
        ga.require(installed.read_bytes() == b"damaged", "disabled repair changed the installation")
        _, _, repaired = rpc(cli, options)
        ga.require(repaired == info and ga.hash_file(installed) == info["artifactSha256"], "repair mismatch")
        installed.unlink()
        outside = home / "protected"
        outside.write_bytes(b"preserve")
        installed.symlink_to(outside)
        rpc(cli, options, reject="use.office.install_failed")
        ga.require(installed.is_symlink() and outside.read_bytes() == b"preserve" and
                   list(installed.parent.iterdir()) == [installed], "failed replacement changed unrelated files")
        return dict(server=server["name"], inputSchema=schema, response={
            k: info[k] for k in ("compatible", "runtime", "tools", "yjsWireVersion", "available", "source")},
            versionsMatch=version == info["version"] == server["version"] == invoked["data"]["version"],
            repeatIdentical=again == info, exactArtifact=True, deniedWithoutWrites=True, explicitProvider=True,
            corruptionRepaired=True, failedReplacementPreserved=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    binary = "koffice-cli.exe" if os.name == "nt" else "koffice-cli"
    parser.add_argument("--cli", type=Path, default=ga.ROOT / "target/bin" / binary)
    observation = observe(parser.parse_args().cli)
    print(json.dumps(observation, ensure_ascii=False))
    oracle = ga.inventory(ga.ROOT)[KEY]["binding"]["assertions"][0]["expected"]
    ga.require(ga.canonical(observation) == ga.canonical(oracle), "compatibility oracle mismatch")
