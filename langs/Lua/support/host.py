"""Embedded scan/translate host for PUC Lua 5.4.9."""

import json
import os
import re
import struct
import subprocess
import sys
from pathlib import Path


def require(ok, message):
    if not ok:
        raise ValueError(message)


class Dump:
    """Read only dumps produced in this process, following ldump.c."""

    def __init__(self, data):
        self.data = data
        self.pos = 0
        header = b"\x1bLua\x54\0\x19\x93\r\n\x1a\n\x04\x08\x08" + struct.pack(
            "<qdB", 0x5678, 370.5, 1
        )
        require(self.take(len(header)) == header, "unsupported Lua dump version or ABI")

    def take(self, n):
        start = self.pos
        self.pos += n
        require(self.pos <= len(self.data), "truncated Lua dump")
        return self.data[start : self.pos]

    def size(self):
        n = 0
        while True:
            byte = self.take(1)[0]
            n = n * 128 + (byte & 127)
            if byte & 128:
                return n

    def string(self):
        return self.take(max(0, self.size() - 1))

    def proto(self, main=True):
        self.string()
        first, last = self.size(), self.size()
        params, vararg, slots = self.take(3)
        count = self.size()
        words = struct.unpack(f"<{count}I", self.take(count * 4))
        constants = []
        for _ in range(self.size()):
            tag = self.take(1)[0]
            if tag == 3:
                constants.append(struct.unpack("<q", self.take(8))[0])
            elif tag in (4, 20):
                constants.append(self.string().decode("utf8"))
            elif tag == 19:
                self.take(8)
                constants.append(None)
            else:
                require(tag in (0, 1, 17), "unsupported constant")
                constants.append(None)
        captures = [list(self.take(3)) for _ in range(self.size())]
        count_children = self.size()
        require(main or not count_children, f"line {first}: nested function")
        children = [self.proto(False) for _ in range(count_children)]
        delta = self.take(self.size())
        absolute = {self.size(): self.size() for _ in range(self.size())}
        lines = []
        line = first
        for pc, d in enumerate(delta):
            line = absolute.get(pc, line + (d if d < 128 else d - 256))
            lines.append(line)
        for _ in range(self.size()):
            self.string()
            self.size()
            self.size()
        for _ in range(self.size()):
            self.string()
        require(len(lines) == count, "missing line information")
        if main:
            return exports(words, constants, children, lines)
        return {
            "first": first,
            "last": last,
            "params": params,
            "vararg": vararg,
            "captures": captures,
            "constants": constants,
            "words": words,
            "lines": lines,
            "slots": slots,
        }


def exports(words, constants, children, lines):
    # Bind by the actual registers returned by the compiled chunk. Only allow
    # constructing closures and a fresh, flat table of named exports.
    require(
        [w & 127 for w in words[:1] + words[-2:]] == [81, 70, 70]
        and words[-2] >> 16 & 255 == 2,
        "expected one return at top level",
    )
    closures, fields, captured = {}, {}, set()
    table = None
    for pc in range(1, len(words) - 2):
        word = words[pc]
        op, a, b, c = word & 127, word >> 7 & 255, word >> 16 & 255, word >> 24
        error = f"line {lines[pc]}: unsupported top-level initialization or export"
        if op == 79:
            require(a != table and a not in captured, error)
            index = word >> 15
            child = children[index]
            # Links always point to earlier closures, so the call graph is a DAG.
            if child["captures"]:
                links = []
                for stack, slot, _ in child["captures"]:
                    if stack == 1 and slot < a and slot in closures:
                        links.append(closures[slot])
                        captured.add(slot)
                    else:
                        links.append(None)
                child["links"] = links
            closures[a] = index
        elif op == 19:
            require(
                table is None and a not in closures and words[pc + 1] & 127 == 82, error
            )
            table = a
        elif op == 82 and words[pc - 1] & 127 == 19:
            continue
        elif op == 18:
            require(a == table and not word & 32768 and c in closures, error)
            key = constants[b]
            require(isinstance(key, str) and key not in fields, error)
            fields[key] = closures[c]
        else:
            raise ValueError(error)
    if captured:
        require(
            not any(w & 127 == 10 for child in children for w in child["words"]),
            "mutable upvalue in a returned function",
        )
    returned = words[-2] >> 7 & 255
    if returned == table:
        return fields, children
    require(table is None and returned in closures, "expected a returned closure")
    return {None: closures[returned]}, children


def literal(value):
    if isinstance(value, int):
        return f"(.int ({value}))"
    require(isinstance(value, str), "unsupported constant")
    chars = ", ".join(f"Char.ofNat {ord(x)}" for x in value)
    return f"(.str (String.ofList [{chars}]))"


def decode(proto, children):
    words = proto["words"]
    require(not proto["vararg"], "unsupported varargs")
    # A register is either a scalar (None) or a known closure index. Keep only
    # bindings agreed on by every incoming edge. Calls invalidate their frame.
    incoming = {0: dict.fromkeys(range(proto["params"]))}
    callees = set()
    open_results = {}
    constants = proto["constants"]
    code = []
    for pc, word in enumerate(words):
        line = proto["lines"][pc]
        op, a, k, b = word & 127, word >> 7 & 255, word >> 15 & 1, word >> 16 & 255
        c = word >> 24
        where = f"line {line}, PC {pc + 1}"
        live = incoming.get(pc, {}).copy()
        reads, targets, dst = [], [pc + 1], None
        binding = None
        if op == 9:
            binding = proto["links"][b]
            require(binding is not None, where + ": unsupported upvalue")
            ins, dst = f".prepare {a}", a
        elif op in (68, 69):
            index = live.get(a)
            require(index is not None, where + ": unresolved call target")
            callee = children[index]
            argc = b - 1
            if b == 0:
                require(pc in open_results, where + ": unknown argument count")
                argc = open_results[pc] - a
            require(argc == callee["params"], where + ": call arity mismatch")
            reads = range(a + 1, a + 1 + argc)
            callees.add(index)
            tail = op == 69
            ins = f".invoke {a} {argc} {str(tail).lower()} helper{index}"
            if tail:
                targets = []
            else:
                require(c in (0, 2), where + ": expected a single call result")
                if c == 0:
                    require(
                        pc + 1 < len(words)
                        and words[pc + 1] & 127 in (68, 69)
                        and words[pc + 1] >> 16 & 255 == 0
                        and pc + 1 not in incoming,
                        where + ": ambiguous open results",
                    )
                    open_results[pc + 1] = a
                dst = a
        elif op == 70 and pc not in incoming and pc and words[pc - 1] & 127 == 69:
            ins, targets = ".empty", []
        elif op == 0:
            ins, reads, dst = f".move {a} {b}", [b], a
        elif op in (1, 3, 5, 6, 7):
            if op in (1, 3):
                value = literal(
                    (word >> 15) - 65535 if op == 1 else constants[word >> 15]
                )
            else:
                value = f"(.bool {str(op == 7).lower()})"
            ins, dst = f".literal {a} {value} {str(op == 6).lower()}", a
            targets = [pc + 2 if op == 6 else pc + 1]
        elif op in (21, 22, 23, 24, 25, 28, 34, 35, 36, 37, 40):
            kind = 0 if op == 21 else op - (22 if op < 34 else 34)
            fallback = 47 if op == 21 else 48 if op < 34 else 46
            require(
                pc + 1 < len(words) and words[pc + 1] & 127 == fallback,
                where + ": missing metamethod fallback",
            )
            rhs = (
                f"(.reg {c})"
                if op >= 34
                else f"(.const {literal(c - 127 if op == 21 else constants[c])})"
            )
            ins, reads, dst = (
                f".arithmetic {kind} {a} {b} {rhs}",
                [b, c] if op >= 34 else [b],
                a,
            )
            targets = [pc + 2]
        elif op in (46, 47, 48) and pc not in incoming:
            ins, targets = ".empty", []
        elif op in (49, 51, 52):
            name = {49: "negate", 51: "logicalNot", 52: "length"}[op]
            ins, reads, dst = f".{name} {a} {b}", [b], a
        elif op == 53:
            ins, reads, dst = f".concat {a} {b}", list(range(a, a + b)), a
        elif op == 66:
            ins, reads, targets = (
                f".branch {a} {str(bool(k)).lower()}",
                [a],
                [pc + 1, pc + 2],
            )
        elif op == 56:
            offset = (word >> 7) - 16777215
            ins, targets = f".jump {offset}", [pc + 1 + offset]
        elif op in (57, 58, 59, 60, 61, 62, 63, 64, 65):
            require(
                pc + 1 < len(words) and words[pc + 1] & 127 == 56,
                where + ": comparison without JMP",
            )
            imm = op >= 61
            require(
                not imm or word >> 24 == 0, where + ": unsupported float comparison"
            )
            kind = 0 if op == 60 else op - (61 if imm else 57)
            rhs = (
                f"(.reg {b})"
                if op < 60
                else f"(.const {literal(b - 127 if imm else constants[b])})"
            )
            ins = f".compare {kind} {a} {rhs} {str(bool(k)).lower()}"
            reads, targets = ([a] if op >= 60 else [a, b]), [pc + 1, pc + 2]
        elif op == 72:
            ins, reads, targets = f".ret {a}", [a], []
        elif op == 71 and pc not in incoming:
            ins, targets = ".empty", []
        else:
            raise ValueError(
                f"{where}: unsupported opcode {op} (expected one scalar result)"
            )
        for reg in reads:
            require(
                reg in live and live[reg] is None, f"{where}: expected scalar in R{reg}"
            )
        if op == 68:
            live = {reg: value for reg, value in live.items() if reg < a}
        if dst is not None:
            require(dst < proto["slots"], where + ": invalid destination")
            live[dst] = binding
        for target in targets:
            require(pc < target < len(words), where + ": invalid jump or fallthrough")
            previous = incoming.get(target, live)
            incoming[target] = {
                i: v for i, v in live.items() if i in previous and previous[i] == v
            }
        code.append(ins)
    return "[" + ", ".join(code) + "]", callees


def compiler_path():
    lua = os.environ.get("LEANFRAN_LUA", "lua")
    version = subprocess.check_output([lua, "-E", "-v"], stderr=subprocess.STDOUT)
    require(version.split()[:2] == [b"Lua", b"5.4.9"], "expected stock Lua 5.4.9")
    return lua


def compile_chunk(lua, source):
    # Text-only loadfile handles the same BOM and shebang as normal file startup.
    compiler = (
        'local f,e=loadfile(nil,"t"); assert(f,e); io.write(string.dump(f,false))'
    )
    p = subprocess.run(
        [lua, "-E", "-e", compiler], input=source, capture_output=True, check=False
    )
    require(p.returncode == 0, p.stderr.decode(errors="replace"))
    dump = Dump(p.stdout)
    proto = dump.proto()
    require(dump.pos == len(p.stdout), "trailing bytes in dump")
    return proto


def identifier(value):
    require(
        isinstance(value, str)
        and re.fullmatch(r"[A-Za-z][A-Za-z0-9_']*(?:\.[A-Za-z][A-Za-z0-9_']*)*", value),
        f"invalid qualified identifier {value!r}",
    )
    return value


def quoted(name):
    return ".".join(f"«{part}»" for part in identifier(name).split("."))


def local(path):
    require(
        isinstance(path, str)
        and path
        and not Path(path).is_absolute()
        and ".." not in Path(path).parts
        and Path(path).resolve().is_relative_to(Path.cwd()),
        f"invalid project path {path!r}",
    )
    return Path(path)


HEADER = f"-- Code generated by leanfran --lang lua (generator {os.environ['LEANFRAN_GENERATOR_VERSION']}). DO NOT EDIT.\n"


TYPES = {"Int": "int", "Bool": "bool", "String": "str"}


def generate(f, name, index, children):
    name, mod = quoted(name), quoted(f["module"])
    code, pending = decode(children[index], children)
    helpers = {}
    while pending:
        i = pending.pop()
        if i not in helpers:
            helpers[i], calls = decode(children[i], children)
            pending.update(calls)
    args, result = f["args"], f["result"]
    lines = [
        HEADER.rstrip(),
        f"import {mod}",
        "import LeanLuaLib.Bindings",
        "import LeanLuaLib.VM",
    ]

    def binding(decl, types):
        lines.append(f"lua_binding {mod} {quoted(decl)} : " + " → ".join(types))
        return "_root_." + quoted(decl)

    spec = binding(f["refines"], [*args, result]) if "refines" in f else None
    pre = binding(f["requires"], [*args, "Bool"]) if "requires" in f else None
    posts = {
        label: binding(post, [*args, result, "Bool"])
        for label, post in f["ensures"].items()
    }
    xs = [f"x{i}" for i in range(len(args))]
    params = " ".join(f"({x} : _root_.{t})" for x, t in zip(xs, args))
    values = ", ".join(f".{TYPES[t]} {x}" for t, x in zip(args, xs))
    call = " ".join(xs)
    assumptions = f"∀ {params}, " if params else ""
    for x, t in zip(xs, args):
        if t == "Int":
            assumptions += f"_root_.LeanLua.signed {x} → "
    if pre:
        assumptions += f"{pre} {call} = true → "
    lines.append(f"def {name} {params} : _root_.Option _root_.{result} :=")
    for i in sorted(helpers):
        lines.append(f"  let helper{i} := _root_.LeanLua.execute {helpers[i]}")
    lines.append(
        f"  (_root_.LeanLua.execute {code} [{values}]).bind _root_.LeanLua.as{result}"
    )
    lines.append(f"namespace {name}")
    lhs = f"_root_.{name} {call} = _root_.Option.some"
    if spec:
        lines.append(
            f"def obligation.refines : Prop := {assumptions}{lhs} ({spec} {call})"
        )
    for label, post in posts.items():
        lines.append(
            f"def obligation.«{label}» : Prop := {assumptions}∃ z, {lhs} z ∧ {post} {call} z = true"
        )
    return "\n".join(lines) + "\n", sorted(helpers)


def directive(raw, path):
    """Only inspect the leading comment block, never strings or function bodies."""
    text = raw.removeprefix(b"\xef\xbb\xbf").decode("latin1")
    text = re.sub(r"\r\n|\n\r|\r", "\n", text)
    pos = text.find("\n") + 1 if text.startswith("#") else 0
    found, block = [], None
    while pos < len(text):
        if text[pos].isspace():
            pos += 1
            continue
        if not text.startswith("--", pos):
            break
        bracket = re.compile(r"--\[(=*)\[").match(text, pos)
        if bracket:
            end = "]" + bracket[1] + "]"
            close = text.find(end, bracket.end())
            require(close != -1, f"{path}: unfinished long comment")
            body = text[bracket.end() : close]
            marker, _, lean = body.partition("\n")
            options = marker.split()
            if options and options[0] == "leanfran:lean":
                line = text.count("\n", 0, pos) + 1
                require(block is None, f"{path}:{line}: duplicate leanfran:lean")
                require(lean.strip(), f"{path}:{line}: empty leanfran:lean")
                block = line + 1, lean.encode("latin1").decode("utf8"), options[1:]
            pos = close + len(end)
            continue
        stop = text.find("\n", pos)
        if stop == -1:
            stop = len(text)
        fields = text[pos + 2 : stop].split()
        if fields and fields[0] == "leanfran:model":
            line = text.count("\n", 0, pos) + 1
            found.append((line, fields[1:]))
        pos = stop
    return (found, block) if found or block else None


def contract(fields, base):
    f = {"ensures": {}}
    for field in fields:
        key, sep, value = field.partition("=")
        require(
            sep
            and key
            in (
                "id",
                "name",
                "spec",
                "args",
                "result",
                "requires",
                "refines",
                "ensures",
            ),
            f"unknown directive option {field!r}",
        )
        if key == "ensures":
            label, _, post = value.partition(":")
            require(
                re.fullmatch("[a-z][a-z0-9_]*", label)
                and label != "refines"
                and label not in f[key],
                f"invalid or duplicate postcondition {label}",
            )
            f[key][label] = identifier(post)
        else:
            require(key not in f, f"duplicate {key}")
            f[key] = value.split(",") if key == "args" else identifier(value)
    require("refines" in f or f["ensures"], "expected refines or ensures")
    f.setdefault("result", "Int")
    require(
        all(t in TYPES for t in [*f.get("args", []), f["result"]]),
        "expected Int, Bool or String",
    )
    f.setdefault("id", base + ("." + f["name"] if "name" in f else ""))
    mod = "LeanLuaEmbed." + f.setdefault("spec", base)
    f["module"] = mod
    for key in ("requires", "refines"):
        if key in f:
            f[key] = mod + "." + f[key]
    f["ensures"] = {label: mod + "." + name for label, name in f["ensures"].items()}
    return f


def lean_block(path, fid, line, text, options):
    mod = "LeanLuaEmbed." + fid
    imports, uses = [], []
    for option in options:
        key, sep, names = option.partition("=")
        require(
            sep and key in ("imports", "uses"), f"unknown Lean block option {option!r}"
        )
        target = imports if key == "imports" else uses
        for name in names.split(","):
            require(name not in target, f"duplicate {key} entry {name}")
            target.append(identifier(name))
    dependencies = ["LeanLuaEmbed." + name for name in uses]
    prelude = HEADER
    for name in imports + dependencies:
        prelude += f"import {quoted(name)}\n"
    prelude += f"namespace {quoted(mod)}\n"
    for name in dependencies:
        prelude += f"open {quoted(name)}\n"
    positions = []
    offset = 0
    for row, content in enumerate(text.split("\n"), line):
        positions.append([offset, row, 1])
        offset += len(content.encode()) + 1
    return {
        "name": fid,
        "module": mod,
        "path": mod.replace(".", "/") + ".lean",
        "prelude": prelude,
        "text": text,
        "postlude": f"\nend {quoted(mod)}\n",
        "origin": {"file": str(path), "line": line, "column": 1},
        "map": positions,
        "uses": uses,
        "hash": "",
        "job": {},
        "output": {"dir": "."},
    }


def paths(patterns, suffix):
    found = set()
    for pattern in patterns:
        local(pattern)
        for path in Path(".").glob(pattern):
            if path.suffix == suffix and not any(p.startswith(".") for p in path.parts):
                found.add(local(str(path)))
    return sorted(found)


def lua_string(value):
    # Quote bytes, including newlines, without opening a long comment or string.
    return (
        '"'
        + "".join(
            chr(b) if 32 <= b < 127 and b not in (34, 92) else f"\\{b:03}"
            for b in value
        )
        + '"'
    )


def lua_value(value):
    if isinstance(value, list):
        return "{" + ",".join(map(lua_value, value)) + "}"
    if isinstance(value, dict):
        return (
            "{"
            + ",".join(
                "[" + lua_value(k) + "]=" + lua_value(v) for k, v in value.items()
            )
            + "}"
        )
    return lua_string(value.encode())


def runtime(blocks, functions):
    # One native module per specification block. Renaming roots avoids collisions
    # between nested Lean namespaces. Only the public Lua wrapper may substitute.
    jobs, models = [], []
    sources = {b["origin"]["file"] for b in blocks}
    for block in blocks:
        mod = block["module"]
        stem = f"lua{len(jobs)}_@key@"
        names = {}
        for fun in functions:
            data = fun["data"]
            f = data["contract"]
            if mod != f["module"]:
                continue
            path = fun["origin"]["file"]
            sources.add(path)
            if "error" in data:
                continue

            def symbol(key, names=names):
                return names.setdefault(key, f"f{len(names)}")

            model = {
                "id": fun["id"],
                "source": path,
                "args": f["args"],
                "result": f["result"],
                "library": stem,
            }
            if "refines" in f:
                model["spec"] = f["refines"]
            if "name" in f:
                model["name"] = f["name"]
            for key in ("refines", "requires"):
                if key in f:
                    model[key] = symbol(f[key])
            model["ensures"] = [
                [label, symbol(post)] for label, post in f["ensures"].items()
            ]
            models.append(model)
        if names:
            jobs.append(
                {
                    "module": mod,
                    "prefix": stem,
                    "roots": list(names),
                    "rename": names,
                    "output_dir": "native/" + stem,
                }
            )
    snapshots = ",\n".join(
        f"  [{lua_value(file)}] = {lua_string(Path(file).read_bytes())}"
        for file in sorted(sources)
    )
    return {
        "models": lua_value(models),
        "snapshots": snapshots,
        "jobs": json.dumps(jobs),
        "modules": "".join(j["prefix"] + "\n" for j in jobs),
    }


def scan(config):
    lua = compiler_path()
    blocks, functions = [], []
    ids, sources, block_ids = set(), set(), set()
    for path in paths(config.get("sources", ["**/*.lua"]), ".lua"):
        raw = path.read_bytes()
        annotation = directive(raw, path)
        if not annotation:
            continue
        directives, block = annotation
        base = identifier(".".join(path.with_suffix("").parts))
        require(path.resolve() not in sources, f"ambiguous binding {path}")
        sources.add(path.resolve())
        if block:
            require(base not in block_ids, f"duplicate block {base}")
            block_ids.add(base)
            blocks.append(lean_block(path, base, *block))
        if not directives:
            continue
        try:
            exported, children = compile_chunk(lua, raw)
            failure = None
        except ValueError as e:
            failure = str(e)
        seen = set()
        for line, fields in directives:
            try:
                f = contract(fields, base)
                fid = f["id"]
                require(fid not in ids, f"duplicate id {fid}")
                ids.add(fid)
                key = f.get("name")
                require(
                    key not in seen and (key or len(directives) == 1),
                    "duplicate or unnamed export",
                )
                seen.add(key)
            except ValueError as e:
                raise ValueError(f"{path}:{line}:1: {e}") from e
            origin = {"file": str(path), "line": line, "column": 1}
            name = "LeanLuaModel." + fid
            data = {"contract": f, "source": raw.hex(), "lua": "5.4.9", "name": name}
            try:
                if failure:
                    raise ValueError(failure)
                require(key in exported, f"missing returned function {key or fid}")
                index = exported[key]
                proto = children[index]
                origin["line"] = proto["first"]
                f.setdefault("args", ["Int"] * proto["params"])
                require(len(f["args"]) == proto["params"], "signature arity mismatch")
                model, helpers = generate(f, name, index, children)
                data.update(proto=proto, model=model, index=index)
                if helpers:
                    data["helpers"] = {str(i): children[i] for i in helpers}
            except ValueError as e:
                loc = re.search(r"line (\d+)", str(e))
                if loc:
                    origin["line"] = int(loc[1])
                data["error"] = str(e)
            functions.append(
                {
                    "id": fid,
                    "hash": "",
                    "labels": (["refines"] if "refines" in f else [])
                    + list(f["ensures"]),
                    "origin": origin,
                    "data": data,
                }
            )
    for function in functions:
        f = function["data"]["contract"]
        require(
            f["spec"] in block_ids, f"{function['id']}: unknown Lean block {f['spec']}"
        )
    for block in blocks:
        for name in block["uses"]:
            require(
                name in block_ids,
                f"{block['origin']['file']}: unknown Lean block {name}",
            )
    require(functions, "no Lua functions selected by -- leanfran:model")
    return {
        "format": 1,
        "scope": ["."],
        "inputs": "",
        "proof_inputs": "",
        "workspace": [],
        "data": runtime(blocks, functions),
        "blocks": blocks,
        "files": [],
        "stray": [],
        "functions": functions,
    }


def translate(scan):
    functions, modules = [], []
    exported = {}
    for f in scan["functions"]:
        if "index" in f["data"]:
            key = f["origin"]["file"], str(f["data"]["index"])
            exported.setdefault(key, []).append(f["id"])
    for f in scan["functions"]:
        data = f["data"]
        name = data["name"]
        fun = {"id": f["id"], "model": name}
        if "error" in data:
            fun["error"] = dict(**f["origin"], message=data["error"])
        else:
            fun["data"] = {"lua": data["lua"], "prototype": data["proto"]}
            if "helpers" in data:
                fun["data"]["helpers"] = data["helpers"]
                fun["dependencies"] = sorted(
                    dep
                    for index in data["helpers"]
                    for dep in exported.get((f["origin"]["file"], index), [])
                )
            contract = data["contract"]
            if "refines" in contract and "requires" not in contract:
                fun["csimp"] = [
                    {
                        "spec": contract["refines"],
                        "label": "refines",
                        "extern": "lua:" + f["id"],
                    }
                ]
            modules.append(
                {
                    "module": name,
                    "path": name.replace(".", "/") + ".lean",
                    "text": data["model"],
                    "functions": [f["id"]],
                }
            )
        functions.append(fun)
    aggregates = [
        {
            "module": "LeanLuaModels",
            "path": "LeanLuaModels.lean",
            "text": HEADER + "".join("import " + m["module"] + "\n" for m in modules),
        }
    ]
    return {
        "format": 1,
        "modules": modules,
        "aggregates": aggregates,
        "functions": functions,
    }


if __name__ == "__main__":
    try:
        request = json.load(sys.stdin)
        if sys.argv[1] == "scan":
            print(json.dumps(scan(request["config"])))
        else:
            print(json.dumps(translate(request["scan"])))
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"lua: error: {error}", file=sys.stderr)
        sys.exit(254)
