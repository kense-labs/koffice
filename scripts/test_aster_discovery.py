"""Verify discoverability through public help, offline skills and MCP tool schemas."""
import argparse
from collections import Counter
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from aster_mcp import server
from toolchain import ROOT, aster_office_baseline, sha256_file


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    def check(label, actual, expected):
        if expected != actual:
            raise AssertionError((label, str(actual)[:420], str(expected)[:420]))
        totals["checks"] += 1

    with TemporaryDirectory(prefix="KOffice 命令发现 ") as home:
        root = Path(home)
        env = dict(os.environ, HOME=home, USERPROFILE=home, TMPDIR=home)

        def call(binary, *args):
            totals["koffice" if binary == k else "aster"] += 1
            response = subprocess.run([binary, *args, "--json"], cwd=root, env=env,
                                      timeout=15, capture_output=True, input=b"")
            data = json.loads(response.stdout)
            check(args, (response.returncode, data["schemaVersion"], data["ok"]), (0, 1, True))
            return data["data"]

        for binary in (k, aster):
            version = call(binary, "version")
            check("version", bool(version["version"]), True)
            for option in ("-V", "--version"):
                check(option, call(binary, option), version)
            check("help", call(binary, "--help"), call(binary, "help"))

        catalog = call(k, "schema")
        check("help and schema", call(k, "help"), catalog)
        check("version", catalog["version"], call(k, "version")["version"])
        check("kcli", catalog["kcliApiVersion"], 1)
        commands = {item["name"]: item for item in catalog["commands"]}
        check("unique", len(commands), len(catalog["commands"]))
        groups = call(aster, "help")
        native = call(aster, "native", "help")
        check("native alias", call(k, "native", "help"), catalog)
        check("formats", set(native["formats"]) - set(catalog["formats"]), set())
        check("root formats", groups["formats"], native["formats"])
        for key in ("textReplacementModes", "runtimeDependencies", "atomicBatch"):
            check(key, catalog[key], native[key])
        for group in groups["commands"]:
            if group == "native":
                names = native["commands"]
            elif group == "mcp":
                check("mcp", commands[group]["effect"], "stdio")
                continue
            else:
                reference_group = call(aster, group, "help")
                local = call(k, group, "help")
                check(group, local, call(k, "schema", group))
                if group == "collab":
                    for key in ("formats", "modes", "encoding", "syncProtocol"):
                        check(key, local[key], reference_group[key])
                    check("group alias", call(k, commands[group]["alias"], "help"), local)
                if group == "skills":
                    for binary, target in ((k, local), (aster, reference_group)):
                        guides = call(binary, "skills", "list")
                        if binary == k:
                            guides = guides["skills"]
                        check("primary", guides[0]["name"], target["primary"])
                    for item in call(k, "skills", "list")["skills"]:
                        manifest = call(k, "skills", "manifest", item["name"])
                        content = call(k, "skills", "get", item["name"])["content"].encode("utf-8")
                        check("guide", (manifest["contentBytes"], manifest["contentSha256"]),
                              (len(content), sha256(content).hexdigest()))
                        totals["guides"] += 1
                names = [f"{group} {command}" for command in reference_group["commands"]]
            for name in names:
                desc = commands[name]
                check(name, call(k, "help", *name.split())["commands"], [desc])
                totals["commandDescriptions"] += 1

        with server(k, root) as call_mcp:
            tools = {tool["name"]: tool["inputSchema"] for tool in call_mcp("tools/list")}
        batch = commands["batch"]["inputSchema"]
        files = batch["definitions"]
        remote = tools["office_apply_batch"]["definitions"]
        check("file image descriptors", set(files) - set(remote), {"OfficeImageFormat", "OfficeImagePosition"})
        check("shared batch descriptors", set(remote) - set(files), set())
        for name, descriptor in remote.items():
            if name != "OfficeImage":
                check(name, descriptor, files[name])
        check("image bytes", files["OfficeImage"]["required"], ["format", "data"])
        check("image base64", remote["OfficeImage"]["required"], ["dataBase64"])
        check("batch limits", batch["properties"]["mutations"], tools["office_apply_batch"]["properties"]["mutations"])
        check("replica", commands["collab mutate"]["inputSchema"],
              tools["office_collaboration_mutate"]["properties"]["mutation"])
        check("no user state", list(root.iterdir()), [])
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
