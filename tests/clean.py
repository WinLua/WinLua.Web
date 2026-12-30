"""Rebuild from application sources in isolation, using staged dependencies."""
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import shutil
import subprocess

root = Path(__file__).resolve().parents[1]
with TemporaryDirectory(prefix="winlua-clean-") as folder:
    project = Path(folder)
    for name in ("xmake.lua", "bootstrap.lua", "README.md"):
        shutil.copy(root/name, project/name)
    for name in ("examples", "native", "lua", "tests"):
        shutil.copytree(root/name, project/name, ignore=shutil.ignore_patterns("__pycache__"))
    xm = os.environ.get("XM","xmake")
    def run(*args):
        subprocess.run(args,cwd=project,check=True)
    run(xm,"f","-m","release","-y")
    run("python3","tests/site.py")
    assert not (project/"build/modules/web_native.so").exists()
    run(xm,"build","web_native")
    run(xm,"run","checks")
    if os.name=="posix":
        (project/"examples/chat/public/link.js").symlink_to("../../chat/store.lua")
        (project/"tests/links.lua").write_text(
            'assert(not pcall(require("web_native").resource,"examples/chat/public/link.js"))')
        run(os.environ.get("WEB_LUA","lua"),"bootstrap.lua","tests/links.lua")
    print("Clean site, optional native build, application checks and asset policy passed")
