"""Rehearse two verified local SDK builds in a disposable, offline prefix."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile

from sdk_build import LIBRARY, SERVER, check, inventory
from sdk_package import unpack_verified
from toolchain import sha256_file


def install(artifact, expected, destination):
    # Both digests are supplied by the calling release job. Never trust one
    # embedded in an unreviewed archive. This does not establish a signer.
    check(sha256_file(artifact)==expected, "untrusted archive digest")
    files = {}
    with tarfile.open(artifact, "r:gz") as tar:
        for member in tar:
            name = member.name.removeprefix("koffice/")
            check(member.isfile() and name not in files and member.name=="koffice/"+name, "unexpected file")
            with tar.extractfile(member) as stream:
                files[name]=hashlib.sha256(stream.read()).hexdigest()
    unpack_verified(artifact, destination, files)
    check(sha256_file(artifact)==expected, "archive changed during installation")
    return files


def rehearse(old, new):
    check(old[1]!=new[1], "two distinct builds required")
    with tempfile.TemporaryDirectory(prefix="KOffice SDK 升级 ") as name:
        root=Path(name)
        first,second=root/"first",root/"second"
        current=root/"current"
        personal=root/"user.md"
        personal.write_bytes(b"# Local document\n")
        before=sha256_file(personal)
        history=[]

        def switch(directory, files, phase):
            pending=root/"pending"
            pending.symlink_to(directory.name, target_is_directory=True)
            pending.replace(current)
            check(inventory(current.resolve())==files, "installed files differ")
            subprocess.run(["codesign","--verify","--strict",current/LIBRARY],check=True,timeout=30)
            version=json.loads(subprocess.check_output([current/SERVER,"--version"],cwd=root,timeout=30))
            check(version["app"]=="koffice-server" and sha256_file(personal)==before, "failed relocated startup")
            history.append(dict(phase=phase,library=sha256_file(current/LIBRARY)))

        previous=install(*old,first)
        switch(first,previous,"install")
        candidate=install(*new,second)
        check(previous[LIBRARY]!=candidate[LIBRARY],"the library did not change")
        switch(second,candidate,"upgrade")
        switch(first,previous,"rollback")
        current.unlink()
        shutil.rmtree(first)
        shutil.rmtree(second)
        check(list(root.iterdir())==[personal] and sha256_file(personal)==before,"unexpected residue")
        return dict(history=history,uninstalled=True,document_preserved=True,
                    archives=[old[1],new[1]],publisher_verified=False,files=candidate)


if __name__=="__main__":
    args=argparse.ArgumentParser(description=__doc__)
    for name in ("old","new"):
        args.add_argument(name,type=Path)
        args.add_argument(name+"_sha256")
    values=args.parse_args()
    print(json.dumps(rehearse((values.old,values.old_sha256),(values.new,values.new_sha256)),indent=2))
