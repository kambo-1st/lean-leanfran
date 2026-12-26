"""Black-box checks of scan, translate, the proof policy and the project lock."""

import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

cli = Path(sys.argv[1]).resolve()
sample = Path(__file__).resolve().parents[2] / "langs/Lua/samples/width"
lua = os.getenv("LEANFRAN_LUA", "lua")
source = Path("width.lua")
proof = Path("lean/Proofs/Width.lean")
pristine = (sample / proof).read_text()
original = (sample / source).read_text()
annotation = original.split("return function")[0].rstrip()


def run(command, success=True):
    before = {f: f.read_bytes() for f in (source, proof) if f.exists()}
    args = [cli, "--lang", "lua", command]
    if command != "sync":
        args += ["--require", "proved"]
    p = subprocess.run(args, text=True, capture_output=True, check=False)
    for f, data in before.items():
        assert f.read_bytes() == data, f
    log = p.stdout + p.stderr
    assert (p.returncode == 0) == success, log
    return log


def check(status="proved", bounds="proved"):
    log = run("check", status == bounds == "proved")
    records = json.loads(Path("leanfran.lock").read_text())["languages"]["lua"][
        "functions"
    ]
    assert [r["id"] for r in records] == ["width"], log
    actual = {o["label"]: o["status"] for o in records[0]["obligations"]}
    print(actual, flush=True)
    assert actual == {"refines": status, "bounds": bounds}, log
    return log


def write(text):
    source.unlink(missing_ok=True)
    source.write_text(text)
    source.chmod(0o444)


def stale():
    assert "stale" in run("status", False)


def test():
    Path("leanfran.toml").write_text('[embed.lua]\nsources = ["*.lua"]\n')
    Path("lean-toolchain").write_bytes((sample / "lean-toolchain").read_bytes())
    proof.parent.mkdir(parents=True)
    proof.write_text(pristine)
    write(original)
    subprocess.run([lua, "-E", "-e", 'assert(dofile("width.lua")(3,5)==3)'], check=True)
    run("sync")
    manifest = json.loads(Path("leanfran.manifest.json").read_text())["languages"][
        "lua"
    ]
    assert [b["source"] for b in manifest["blocks"]] == ["width.lua"]
    check()
    lock = json.loads(Path("leanfran.lock").read_text())["languages"]["lua"]
    assert {o["file"] for o in lock["functions"][0]["obligations"]} == {str(proof)}
    run("status")
    write(
        original.replace(" < ", " <= ").replace("remaining", "a").replace("size", "b")
    )
    stale()
    check()
    run("status")
    write(
        annotation
        + "\n"
        + """return function(a,b)
    local x = a
    if b < x then x = b end
    if x == 1 then return 1 end
    return x
end
"""
    )
    check()
    write(original.replace(" < ", " > "))
    stale()
    subprocess.run([lua, "-E", "-e", 'assert(dofile("width.lua")(3,5)==5)'], check=True)
    print("Counterexample (3, 5) returns 5 instead of 3", flush=True)
    assert "width [refines]" in check("failed", "failed")
    write(annotation + "\nreturn function(x,y) return 1 end\n")
    proof.write_text(
        pristine.replace(
            "exact ⟨_, proof.refines x y hx hy h, width_ok x y h⟩",
            "simp [LeanLuaModel.width, LeanLua.execute, LeanLua.run, LeanLua.write, LeanLua.asInt, positive, bounded] at * <;> omega",
        )
    )
    check("failed", "proved")
    proof.write_text(pristine)
    for body in [
        'io.open("sentinel","w"):close(); return function(x,y) return x end',
        "return {width=function(x,y) return x end}",
        "local k=1; return function(x,y) return k end",
        "return function(x,y) return math.min(x,y) end",
        "return function(x,y) return x(y) end",
        "local function f(x) return f(x) end; return function(x,y) return f(x) end",
        "local function f(x) return x end; return function(x,y) return f(x,y) end",
        "local function f(x) return x,x end; return function(x,y) return f(y) end",
        "local function f(x) return x end; return function(x,y) f = y; return f(x) end",
        "return function(x,y) return 1.5 end",
        "return function(x,y) return x,y end",
        "return function(x) return x end",
        "return function(x,y) while x < y do x = y end return x end",
    ]:
        write(annotation + "\n" + body)
        log = check("unextracted", "unextracted")
        assert "width.lua:" in log and "width" in log, log
        assert not Path("sentinel").exists()
    for bad in [
        "",
        "--[=[\n" + annotation + "\n]=]",
        annotation.split("]]")[1],
        annotation.split("-- leanfran:model")[0],
        "--[[leanfran:lean\n]]\n" + annotation,
        "--[[leanfran:lean\ndef a := 1\n]]\n" + annotation,
        annotation.replace("]]", "]=]"),
        annotation + " unknown=1",
        annotation + " id=a id=b",
        annotation + "\n" + annotation,
        annotation.replace("requires=positive", "requires=x;#eval"),
        annotation + " module=Absent",
    ]:
        write(bad + "\nreturn function(x,y) return x end")
        run("check", False)
    write(original)
    Path("other.lua").write_text(original.replace("refines=", "id=width refines="))
    assert "duplicate id" in run("check", False)
    Path("other.lua").unlink()
    write(original.replace("refines=", "id=other refines="))
    assert "missing function" in run("check", False)
    write(original.replace("requires=positive", "requires=widthSpec"))
    assert "expected" in check("unextracted", "unextracted")
    write(original.replace("min remaining size", "absent remaining size"))
    assert "width.lua:2:" in run("sync", False)
    write(original.replace("--[[", "--[=[").replace("]]", "]=]").replace("\n", "\r\n"))
    check()
    write(original)
    proof.unlink()
    check("missing", "missing")
    proof.write_text(pristine)
    stale()
    check()
    proof.write_text(
        pristine[: pristine.index("private theorem")]
        + "axiom width_ok (n k : Int) (h : positive n k = true) :\n"
        "    bounded n k (widthSpec n k) = true\n\n"
        + pristine[pristine.index("theorem proof.refines") :]
    )
    check("proved", "axioms")
    proof.write_text(pristine)
    check()
    write(original.replace("min remaining size", "min size remaining"))
    stale()
    check()
    proof.write_text(pristine + "-- changed\n")
    stale()
    print("Lua verification tests passed")


def test_imports():
    # Match the PHP embed fixture: import a Lake module and open a sibling block.
    Path("leanfran.toml").write_text(
        '[embed.lua]\nsources = ["*.lua"]\n[[require]]\nname = "support"\npath = "support"\n'
    )
    Path("lean-toolchain").write_bytes((sample / "lean-toolchain").read_bytes())
    Path("support").mkdir()
    Path("support/lakefile.toml").write_text(
        'name = "support"\n[[lean_lib]]\nname = "Support"\n'
    )
    external = Path("support/Support.lean")
    external.write_text("def Support.width (x y : Int) := min x y\n")
    helper = Path("limits.lua")
    helper.write_text("--[[leanfran:lean\ndef zero : Int := 0\n]]\n")
    imported = (
        original.replace("leanfran:lean", "leanfran:lean imports=Support uses=limits")
        .replace("min remaining size", "Support.width remaining size")
        .replace("n > 0", "n > zero")
    )
    write(imported)
    proof.parent.mkdir(parents=True)
    proof.write_text(
        pristine.replace(
            "open LeanLuaEmbed.width", "open LeanLuaEmbed.width LeanLuaEmbed.limits"
        )
        .replace("unfold widthSpec", "unfold widthSpec Support.width")
        .replace("[positive]", "[positive, zero]")
        .replace("widthSpec, positive,", "widthSpec, Support.width, positive, zero,")
    )
    check()
    run("status")
    helper.write_text(helper.read_text().replace(":= 0", ":= 0 + 0"))
    stale()
    helper.write_text(helper.read_text().replace(":= 0 + 0", ":= 0"))
    external.write_text("def Support.width (x y : Int) := max x y\n")
    stale()
    run("check", False)
    helper.unlink()
    assert "unknown Lean block" in run("sync", False)
    write(
        imported.replace(" uses=limits", "").replace(
            "imports=Support", "imports=Support;bad"
        )
    )
    assert "invalid qualified identifier" in run("sync", False)


for case in (test_imports, test):
    with tempfile.TemporaryDirectory() as work:
        os.chdir(work)
        case()
