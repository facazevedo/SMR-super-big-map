"""Generate the height-patch detours for one executable.

usage: gen_caves.py <exe> <sites.json> <out.json>

sites.json: {"learn": [ea, ...], "scale_loads": [ea, ...]}
  learn        - function entry points whose rcx is a terrain object: the cave records the patched
                 terrain's height buffers (main +0x90 and overlay +0x00 when [+8] != 0) when its
                 width/height match the registered ones.
  scale_loads  - `movzx r32/r64, word ptr [mem]` instructions reading heights; on the patched buffers
                 the loaded value is scaled to floor(4x/3).

Output (consumed by the native helper): the data block layout, one record per site with its RVA, the
original bytes it replaces, the patch length, and the cave bytes with their offset in the cave region.
Every cave is position independent apart from its absolute jump back (fixup "back" = module RVA) and
the data-block references, which are RIP-relative to the data block at the start of the same allocation.
"""
import json, sys, struct
import pefile
from capstone import Cs, CS_ARCH_X86, CS_MODE_64, CS_OPT_DETAIL
from capstone.x86 import X86_OP_MEM, X86_OP_REG, X86_OP_IMM, X86_REG_RIP
from keystone import Ks, KS_ARCH_X86, KS_MODE_64

DATA = {  # data block (offsets from allocation base)
    "W": 0x00, "H": 0x04, "SIZE": 0x08,        # registered patched terrain (vertices) and byte size
    "LO": 0x10, "HI": 0x18, "LO2": 0x20, "HI2": 0x28,  # learned main and overlay buffer ranges
    "RENDER": 0x30,                            # float: render height scale of the rendered map (per frame)
    "RSCALE": 0x34,                            # float: the patched map's render scale (0.01*4/3)
    "VERSION": 0x38,
    "TERRAIN": 0x40,                           # the registered terrain object (the expanded surface's)
}
DATA_SIZE = 0x100
MAGIC_43 = 699052   # floor(x * 699052 / 2^19) == floor(4x/3) for 0 <= x < 65536

ks = Ks(KS_ARCH_X86, KS_MODE_64)
md = Cs(CS_ARCH_X86, CS_MODE_64)
md.detail = True

FLAG_READERS = {"jo", "jno", "jb", "jae", "je", "jne", "jbe", "ja", "js", "jns", "jp", "jnp", "jl", "jge",
                "jle", "jg", "cmovo", "cmovno", "cmovb", "cmovae", "cmove", "cmovne", "cmovbe", "cmova",
                "cmovs", "cmovns", "cmovp", "cmovnp", "cmovl", "cmovge", "cmovle", "cmovg", "seto", "setno",
                "setb", "setae", "sete", "setne", "setbe", "seta", "sets", "setns", "setp", "setnp", "setl",
                "setge", "setle", "setg", "adc", "sbb", "pushfq", "rcl", "rcr", "jrcxz"}
FLAG_WRITERS_PREFIX = ("add", "sub", "cmp", "test", "and", "or", "xor", "inc", "dec", "neg", "imul", "mul",
                       "shl", "shr", "sar", "sal", "rol", "ror", "bt", "ucomiss", "comiss", "ucomisd", "comisd",
                       "popcnt", "lzcnt", "tzcnt", "bsf", "bsr", "div", "idiv")


class Image:
    def __init__(self, path):
        self.pe = pefile.PE(path, fast_load=True)
        self.base = self.pe.OPTIONAL_HEADER.ImageBase
        self.data = open(path, "rb").read()

    def read(self, ea, n):
        rva = ea - self.base
        for s in self.pe.sections:
            if s.VirtualAddress <= rva < s.VirtualAddress + s.Misc_VirtualSize:
                o = rva - s.VirtualAddress + s.PointerToRawData
                return self.data[o:o + n]
        raise ValueError(hex(ea))

    def insns(self, ea, count=40):
        return list(md.disasm(self.read(ea, 16 * count), ea))[:count]


def asm(text, addr):
    enc, _ = ks.asm(text, addr)
    return bytes(enc)


def flags_live_after(img, ea_after, hops=0):
    """True when EFLAGS may be read after ea_after before being written (linear scan, conservative;
    a direct `jmp imm` is followed up to `hops` times, an indirect one counts as a read)."""
    for ins in img.insns(ea_after, 30):
        m = ins.mnemonic
        if m in FLAG_READERS or m.startswith("j") and m not in ("jmp",):
            return True
        if m == "jmp":
            op = ins.operands[0] if ins.operands else None
            if hops > 0 and op is not None and op.type == X86_OP_IMM:
                return flags_live_after(img, op.imm, hops - 1)
            return True
        if m in ("ret", "call"):
            return False
        if m.startswith(FLAG_WRITERS_PREFIX):
            return False
    return True


FUNCS = None      # sorted [(start, [[s, e], ...])] from funcs.json, for branch targets
TARGETS = {}      # function start -> set of direct branch targets


def load_funcs(path):
    global FUNCS
    FUNCS = sorted((f[0], f[1]) for f in json.load(open(path)))


def func_of(ea):
    import bisect
    i = bisect.bisect_right([f[0] for f in FUNCS], ea) - 1
    if i < 0: return None
    f = FUNCS[i]
    return f if any(a <= ea < b for a, b in f[1]) else None


def func_insns(img, f):
    out = []
    for a, b in f[1]:
        out += list(md.disasm(img.read(a, b - a), a))
    return sorted(out, key=lambda i: i.address)


def branch_targets(img, f):
    if f[0] not in TARGETS:
        t = set()
        for ins in func_insns(img, f):
            if ins.mnemonic.startswith("j") or ins.mnemonic in ("call", "loop"):
                for op in ins.operands:
                    if op.type == X86_OP_IMM: t.add(op.imm)
        TARGETS[f[0]] = t
    return TARGETS[f[0]]


def window(img, ea, need=5, max_pre=3, blocked=()):
    """(pre, first, post, total): instructions to displace around the instruction at ea, with no branch
    target strictly inside the window (its start may be one). pre run before the cave logic."""
    f = func_of(ea) if FUNCS else None
    if f is None:
        ins_list, n = displaced(img, ea, need)
        return [], ins_list[0], ins_list[1:], n
    allins = func_insns(img, f)
    idx = next(k for k, i in enumerate(allins) if i.address == ea)
    tg = branch_targets(img, f)
    for npre in range(0, max_pre + 1):
        if idx - npre < 0: break
        k, n, chosen = idx - npre, 0, []
        while (n < need or k <= idx) and k < len(allins):
            chosen.append(allins[k]); n += allins[k].size; k += 1
        if n < need: continue
        start = chosen[0].address
        if any(start < t < start + n for t in tg):
            continue
        if any(start < b_end and b_start < start + n for b_start, b_end in blocked):
            continue
        body = chosen[:-1] if is_jcc(chosen[-1]) and chosen[-1].address > ea else chosen
        if not all(relocatable(i) for i in body):
            continue
        if is_jcc(chosen[-1]):
            t = chosen[-1].operands[0].imm
            if start <= t < start + n:
                continue
        return chosen[:npre], chosen[npre], chosen[npre + 1:], n
    raise ValueError("no safe window at %x" % ea)


JCC = {"jo", "jno", "jb", "jae", "je", "jne", "jbe", "ja", "js", "jns", "jp", "jnp", "jl", "jge", "jle", "jg"}


def is_jcc(ins):
    return ins.mnemonic in JCC and ins.operands and ins.operands[0].type == X86_OP_IMM


def tail(cb, post, img):
    """Append the displaced instructions after the cave logic and the jump back; a trailing jcc is
    re-emitted as `jcc taken; jmp [back]; taken: jmp [target]`. Returns the back fixup offset."""
    jcc = post[-1] if post and is_jcc(post[-1]) else None
    body = post[:-1] if jcc else post
    cb.code += b"".join(bytes(i.bytes) for i in body)
    return tail_jcc(cb, jcc, img)


def tail_jcc(cb, jcc, img):
    if jcc:
        # jcc rel32 over the 14-byte back jump
        opcode = {"jo": 0x80, "jno": 0x81, "jb": 0x82, "jae": 0x83, "je": 0x84, "jne": 0x85, "jbe": 0x86,
                  "ja": 0x87, "js": 0x88, "jns": 0x89, "jp": 0x8A, "jnp": 0x8B, "jl": 0x8C, "jge": 0x8D,
                  "jle": 0x8E, "jg": 0x8F}[jcc.mnemonic]
        cb.code += bytes([0x0F, opcode]) + struct.pack("<i", 14)
    back_off = cb.base_off + len(cb.code)
    cb.code += b"\xff\x25\x00\x00\x00\x00" + struct.pack("<Q", 0)
    if jcc:
        stub = cb.base_off + len(cb.code)
        cb.code += b"\xff\x25\x00\x00\x00\x00" + struct.pack("<Q", 0)
        cb.img_fixups.append([stub + 6, jcc.operands[0].imm - img.base])
    return back_off


def displaced(img, ea, need=5):
    """Instructions starting at ea covering at least `need` bytes."""
    out, n = [], 0
    for ins in img.insns(ea, 8):
        out.append(ins)
        n += ins.size
        if n >= need:
            return out, n
    raise ValueError("cannot displace at %x" % ea)


def relocatable(ins):
    if ins.mnemonic.startswith("j") or ins.mnemonic in ("call", "ret", "loop"):
        return False
    for op in ins.operands:
        if op.type == X86_OP_MEM and op.mem.base == X86_REG_RIP:
            return False
    return True


def reg64(name):
    m = {"eax": "rax", "ebx": "rbx", "ecx": "rcx", "edx": "rdx", "esi": "rsi", "edi": "rdi", "ebp": "rbp",
         "ax": "rax", "bx": "rbx", "cx": "rcx", "dx": "rdx", "si": "rsi", "di": "rdi", "bp": "rbp", "sp": "rsp",
         "al": "rax", "bl": "rbx", "cl": "rcx", "dl": "rdx", "ah": "rax", "bh": "rbx", "ch": "rcx", "dh": "rdx",
         "sil": "rsi", "dil": "rdi", "bpl": "rbp", "spl": "rsp", "esp": "rsp"}
    if name in m:
        return m[name]
    if name.startswith("r") and name[-1] in "dwb" and name[1:-1].isdigit():
        return name[:-1]
    return name


def reg32(r64):
    m = {"rax": "eax", "rbx": "ebx", "rcx": "ecx", "rdx": "edx", "rsi": "esi", "rdi": "edi", "rbp": "ebp"}
    return m.get(r64, r64 + "d")


def data_ref(name, cave_base_off, here_text):
    return name


class CaveBuilder:
    """Caves live in one region after the data block: allocation layout [DATA][caves...]."""
    PLACE = 0x7EEE0000

    IMG_TAG = 0x5A5A5A5A00000000

    def __init__(self):
        self.code = bytearray()
        self.base_off = DATA_SIZE  # offset of the cave region from the allocation base
        self.img_fixups = []       # [allocation offset of an imm64, module RVA]: helper writes base+rva

    def emit(self, lines):
        """Assemble lines (keystone labels allowed, `{NAME}` = data-block field) at the current offset.
        Data references are assembled as [rip + PLACE+off] and then re-pointed at the data block."""
        start = self.base_off + len(self.code)
        text = []
        imgs = []
        for line in lines:
            if "{IMG:" in line:   # movabs reg, {IMG:rva} -> absolute module address, fixed up at install
                a = line.index("{IMG:"); b = line.index("}", a)
                imgs.append(int(line[a + 5:b], 16))
                line = line[:a] + "0x%x" % (self.IMG_TAG | (len(imgs) - 1)) + line[b + 1:]
            for k, v in DATA.items():
                line = line.replace("{%s}" % k, "[rip + 0x%x]" % (self.PLACE + v))
            text.append(line.replace("@", ""))
        enc = asm("; ".join(text), 0x10000000 + start)
        out = bytearray(enc)
        for ins in md.disasm(bytes(out), 0x10000000 + start):
            for op in ins.operands:
                if op.type == X86_OP_MEM and op.mem.base == X86_REG_RIP:
                    disp = op.mem.disp & 0xFFFFFFFF
                    if self.PLACE <= disp < self.PLACE + DATA_SIZE:
                        field = disp - self.PLACE
                        end_off = ins.address - 0x10000000 + ins.size   # allocation offset of next ip
                        rel = field - end_off
                        pos = ins.address - 0x10000000 - start + ins.disp_offset
                        out[pos:pos + 4] = struct.pack("<i", rel)
        for k, rva in enumerate(imgs):
            tag = struct.pack("<Q", self.IMG_TAG | k)
            pos = bytes(out).find(tag)
            if pos < 0 or bytes(out).find(tag, pos + 1) >= 0:
                raise ValueError("image fixup tag not found once")
            out[pos:pos + 8] = b"\0" * 8
            self.img_fixups.append([start + pos, rva])
        self.code += out
        return start


def snippet_scale_load_sat(img, ins):
    """scale_load whose world value saturates at 0xFFFF (sites that keep the height in 16 bits)."""
    return snippet_scale_load(img, ins, sat=True)


def snippet_scale_load(img, ins, sat=False):
    ops = ins.operands
    if ins.mnemonic != "movzx" or ops[1].type != X86_OP_MEM or ops[1].size != 2 or ops[0].type != X86_OP_REG:
        return None, "unsupported load form %s %s" % (ins.mnemonic, ins.op_str)
    dst = reg64(ins.reg_name(ops[0].reg)); d32 = reg32(dst)
    addr_expr = ins.op_str.split(",", 1)[1].strip().replace("word ptr ", "")
    live = flags_live_after(img, ins.address + ins.size)
    lines = ["lea %s, %s" % (dst, addr_expr)] + (["pushfq"] if live else []) + [
        "cmp %s, qword ptr {LO}" % dst, "jb @chk2",
        "cmp %s, qword ptr {HI}" % dst, "jb @scale",
        "chk2:",
        "cmp %s, qword ptr {LO2}" % dst, "jb @raw",
        "cmp %s, qword ptr {HI2}" % dst, "jae @raw",
        "scale:",
        "movzx %s, word ptr [%s]" % (d32, dst),
        "imul %s, %s, %d" % (dst, dst, MAGIC_43),
        "shr %s, 19" % dst] + (["cmp %s, 0xffff" % d32, "jbe @done", "mov %s, 0xffff" % d32] if sat else []) + [
        "jmp @done",
        "raw:",
        "movzx %s, word ptr [%s]" % (d32, dst),
        "done:"] + (["popfq"] if live else [])
    return lines, None


def snippet_unscale_store(img, ins, wide=False):
    """Store of a world height into a patched buffer: convert to stored units (clamped to 0xFFFF).
    wide: the source register's full 32 bits are the world value (a 16-bit store of it would wrap
    above 65535), so convert from the 32-bit register; elsewhere its low 16 bits are stored as before."""
    ops = ins.operands
    if ins.mnemonic != "mov" or ops[0].type != X86_OP_MEM or ops[0].size != 2 or \
            ops[1].type not in (X86_OP_REG, X86_OP_IMM):
        return None, "unsupported store form %s %s" % (ins.mnemonic, ins.op_str)
    used = {reg64(ins.reg_name(r)) for r in (ops[0].mem.base, ops[0].mem.index) if r}
    if ops[1].type == X86_OP_REG:
        used.add(reg64(ins.reg_name(ops[1].reg)))
    if "rsp" in used:
        return None, "rsp-relative store"
    a, v = [r for r in ("rax", "rcx", "rdx", "r8", "r9", "r10", "r11") if r not in used][:2]
    v32 = reg32(v)
    v16 = {"rax": "ax", "rcx": "cx", "rdx": "dx"}.get(v, v + "w")
    addr_expr = ins.op_str.split(",", 1)[0].strip().replace("word ptr ", "")
    if wide and ops[1].type != X86_OP_REG:
        return None, "wide store needs a register source"
    if wide:
        load_v = "mov %s, %s" % (v32, reg32(reg64(ins.reg_name(ops[1].reg))))
    else:
        load_v = ("movzx %s, %s" % (v32, ins.reg_name(ops[1].reg))) if ops[1].type == X86_OP_REG \
            else ("mov %s, %d" % (v32, ops[1].imm & 0xFFFF))
    live = flags_live_after(img, ins.address + ins.size)
    lines = ["push %s" % a, "push %s" % v] + (["pushfq"] if live else []) + [
        "lea %s, %s" % (a, addr_expr), load_v,
        "cmp %s, qword ptr {LO}" % a, "jb @chk2",
        "cmp %s, qword ptr {HI}" % a, "jb @conv",
        "chk2:",
        "cmp %s, qword ptr {LO2}" % a, "jb @store",
        "cmp %s, qword ptr {HI2}" % a, "jae @store",
        "conv:",
        "lea %s, [%s + %s*2 + 2]" % (v32, v, v),
        "shr %s, 2" % v32,
        "cmp %s, 0xffff" % v32, "jbe @store",
        "mov %s, 0xffff" % v32,
        "store:",
        "mov word ptr [%s], %s" % (a, v16)] + (["popfq"] if live else []) + ["pop %s" % v, "pop %s" % a]
    return lines, None


def snippet_scale_cmp(img, ins):
    ops = ins.operands
    if ins.mnemonic != "cmp" or len(ops) != 2 or {ops[0].type, ops[1].type} != {X86_OP_MEM, X86_OP_REG} \
            or ops[0].size != 2:
        return None, "unsupported cmp form %s %s" % (ins.mnemonic, ins.op_str)
    mem_first = ops[0].type == X86_OP_MEM
    m = ops[0] if mem_first else ops[1]
    r = ops[1] if mem_first else ops[0]
    rname = ins.reg_name(r.reg)
    used = {reg64(ins.reg_name(x)) for x in (m.mem.base, m.mem.index) if x} | {reg64(rname)}
    if "rsp" in used:
        return None, "rsp-relative cmp"
    a, b = [x for x in ("rax", "rcx", "rdx", "r8", "r9", "r10", "r11") if x not in used][:2]
    a32, b32 = reg32(a), reg32(b)
    mtxt = [t.strip() for t in ins.op_str.split(",")]
    addr_expr = (mtxt[0] if mem_first else mtxt[1]).replace("word ptr ", "")
    return ["push %s" % a, "push %s" % b,
            "lea %s, %s" % (a, addr_expr),
            "movzx %s, word ptr [%s]" % (b32, a),
            "cmp %s, qword ptr {LO}" % a, "jb @chk2",
            "cmp %s, qword ptr {HI}" % a, "jb @scale",
            "chk2:",
            "cmp %s, qword ptr {LO2}" % a, "jb @cmpnow",
            "cmp %s, qword ptr {HI2}" % a, "jae @cmpnow",
            "scale:",
            "imul %s, %s, %d" % (b, b, MAGIC_43),
            "shr %s, 19" % b,
            "cmpnow:",
            "movzx %s, %s" % (a32, rname),
            ("cmp %s, %s" % (b32, a32)) if mem_first else ("cmp %s, %s" % (a32, b32)),
            "pop %s" % b, "pop %s" % a], None


def snippet_scale_regs(img, ins, spec):
    """When the height buffer pointer `spec["ptr"]` (a register, or memory loaded into `spec["scratch"]`)
    lies in a patched buffer, scale the zero-extended raw heights in `spec["regs"]` to world. Emitted
    before the kept instruction at ea, or after it with spec["after"] (e.g. after `movzx ecx, cx`).
    The flags must be dead at that point (checked)."""
    after = spec.get("after", False)
    if flags_live_after(img, ins.address + (ins.size if after else 0)):
        return None, "flags live at scale_regs %x" % ins.address
    t = spec.get("scratch")
    lines = []
    if t:
        lines.append("mov %s, %s" % (t, spec["ptr"]))
    else:
        t = spec["ptr"]
    lines += ["cmp %s, qword ptr {LO}" % t, "jb @chk2",
              "cmp %s, qword ptr {HI}" % t, "jb @scale",
              "chk2:",
              "cmp %s, qword ptr {LO2}" % t, "jb @done",
              "cmp %s, qword ptr {HI2}" % t, "jae @done",
              "scale:"]
    for r in spec["regs"]:
        r64 = reg64(r)
        lines += ["imul %s, %s, %d" % (r64, r64, MAGIC_43), "shr %s, 19" % r64]
    return lines + ["done:"], None


ZGRID_MAX = 65533   # stored buildable z ceiling: 65535 is UnbuildableZ, 65534 InitBuildableGrid's marker


def snippet_terrain_regs(img, ins, spec):
    """Buildable z-grid unit bridge. On the registered terrain the 16-bit buildable z grid holds STORED
    heights (world*3/4) so hexes up to the patched ceiling fit. `spec["terrain"]` is the memory operand
    holding the function's terrain object; when it is the registered TERRAIN the 32-bit registers in
    spec["regs"] are converted: op "unscale" (evaluator result, world -> stored, capped at ZGRID_MAX) or
    "scale" (z read from the grid, stored -> world; values >= 0xFFFF are sentinels and kept) or "height"
    (a raw 16-bit terrain height or average, stored -> world, no sentinel). spec["terrain_off"], when
    given, dereferences the operand once more at that offset (map object -> its terrain). Emitted
    before the kept instruction at ea, or after it with spec["after"]. spec["scratch"] is a free 64-bit
    register (spec["push"] saves it; then the terrain operand must not be rsp-relative). Flags must be
    dead at that point (checked)."""
    after = spec.get("after", False)
    if flags_live_after(img, ins.address + (ins.size if after else 0), hops=2):
        return None, "flags live at terrain_regs %x" % ins.address
    t, push, op = spec["scratch"], spec.get("push", False), spec["op"]
    if push and "rsp" in spec["terrain"]:
        return None, "rsp-relative terrain operand with a pushed scratch"
    if t in [reg64(r) for r in spec["regs"]]:
        return None, "scratch is converted"
    lines = (["push %s" % t] if push else []) + [
        "mov %s, %s" % (t, spec["terrain"])] + (
        ["mov %s, qword ptr [%s + 0x%x]" % (t, t, spec["terrain_off"])] if "terrain_off" in spec else []) + [
        "cmp %s, qword ptr {TERRAIN}" % t] + (["pop %s" % t] if push else []) + ["jne @done"]
    for k, r in enumerate(spec["regs"]):
        r64 = reg64(r)
        if op == "scale":
            lines += ["cmp %s, 0xffff" % r, "jae @next%d" % k,
                      "imul %s, %s, %d" % (r64, r64, MAGIC_43), "shr %s, 19" % r64]
        elif op == "height":
            lines += ["imul %s, %s, %d" % (r64, r64, MAGIC_43), "shr %s, 19" % r64]
        elif op == "unscale":
            lines += ["lea %s, [%s + %s*2 + 2]" % (r, r64, r64), "shr %s, 2" % r,
                      "cmp %s, %d" % (r, ZGRID_MAX), "jbe @next%d" % k, "mov %s, %d" % (r, ZGRID_MAX)]
        else:
            return None, "unknown terrain_regs op %s" % op
        lines.append("next%d:" % k)
    return lines + ["done:"], None


def snippet_replace(img, ins, spec):
    """Replace the instruction at spec["ea"] (pinned by spec["expect"], its disassembly) with
    spec["lines"]. spec["flags"]: the lines write EFLAGS, so they must be dead after it (checked)."""
    text = "%s %s" % (ins.mnemonic, ins.op_str)
    if text != spec["expect"]:
        return None, "replace %x: found %s" % (ins.address, text)
    if spec.get("flags", False) and flags_live_after(img, ins.address + ins.size):
        return None, "flags live at replace %x" % ins.address
    return list(spec["lines"]), None


SNIPPETS = {"scale_loads": snippet_scale_load, "scale_loads_sat": snippet_scale_load_sat, "unscale_stores": snippet_unscale_store,
            "scale_cmps": snippet_scale_cmp, "scale_regs": snippet_scale_regs, "terrain_regs": snippet_terrain_regs,
            "unscale_stores32": lambda img, ins: snippet_unscale_store(img, ins, wide=True),
            "replace": snippet_replace}


def build(exe, sites, outp):
    img = Image(exe)
    cb = CaveBuilder()
    records = []
    problems = []
    claimed = []
    for ea in sites.get("learn", []):
        ins_list, n = displaced(img, ea)
        if not all(relocatable(i) for i in ins_list):
            problems.append("learn %x: displaced code not relocatable" % ea); continue
        disp = b"".join(bytes(i.bytes) for i in ins_list)
        lines = [
            "cmp rcx, qword ptr {TERRAIN}",
            "jne @skip",
            "mov eax, dword ptr [rcx + 0x28]",
            "cmp eax, dword ptr {W}",
            "jne @skip",
            "mov eax, dword ptr [rcx + 0x2c]",
            "cmp eax, dword ptr {H}",
            "jne @skip",
            "mov rax, qword ptr [rcx + 0x90]",
            "mov qword ptr {LO}, rax",
            "add rax, qword ptr {SIZE}",
            "mov qword ptr {HI}, rax",
            # overlay range: an empty range (0, 0) when the terrain has none, so a freed
            # overlay buffer reused by another allocation is never scaled.
            # r10/r11 are written before read in both learn-hooked samplers.
            "xor r10d, r10d",
            "xor r11d, r11d",
            "cmp byte ptr [rcx + 8], 0",
            "je @store2",
            "mov r10, qword ptr [rcx]",
            "test r10, r10",
            "je @store2",
            "mov r11, r10",
            "add r11, qword ptr {SIZE}",
            "store2:",
            "mov qword ptr {LO2}, r10",
            "mov qword ptr {HI2}, r11",
            "skip:",
        ]
        start = cb.emit(lines)
        cb.code += disp
        back_off = cb.base_off + len(cb.code)
        cb.code += b"\xff\x25\x00\x00\x00\x00" + struct.pack("<Q", 0)
        records.append({"kind": "learn", "rva": ea - img.base, "orig": disp.hex(), "len": n,
                        "cave": start, "back_fixup": back_off + 6, "back_rva": ea - img.base + n})
    for r in records:
        claimed.append((img.base + r["rva"], img.base + r["rva"] + r["len"]))
    # transforms: composite windows; every requested instruction inside a window is rewritten there
    req, specs = {}, {}
    for kind in SNIPPETS:
        for ea in sites.get(kind, []):
            if isinstance(ea, dict):
                specs[ea["ea"]] = ea
                ea = ea["ea"]
            req[ea] = kind
    covered = set()
    for ea in sorted(req):
        if ea in covered:
            continue
        try:
            pre, first, post, n = window(img, ea, blocked=claimed)
        except (ValueError, StopIteration) as e:
            problems.append("%s %x: %s" % (req[ea], ea, e)); continue
        win = pre + [first] + post
        jcc = win[-1] if is_jcc(win[-1]) and win[-1].address != ea else None
        body = win[:-1] if jcc else win
        save_len, save_fix = len(cb.code), len(cb.img_fixups)
        cave_start = cb.base_off + len(cb.code)
        done, failed = [], None
        for ins in body:
            if ins.address in req:
                kind = req[ins.address]
                spec_kind = kind in ("scale_regs", "terrain_regs", "replace")
                if spec_kind:
                    lines, why = SNIPPETS[kind](img, ins, specs[ins.address])
                else:
                    lines, why = SNIPPETS[kind](img, ins)
                if why:
                    failed = "%s %x: %s" % (kind, ins.address, why); break
                after = spec_kind and specs[ins.address].get("after", False)
                if after:
                    cb.code += bytes(ins.bytes)
                cb.emit(lines); done.append(ins.address)
                if spec_kind and not after and kind != "replace":
                    cb.code += bytes(ins.bytes)
            else:
                cb.code += bytes(ins.bytes)
        if failed:
            del cb.code[save_len:]; del cb.img_fixups[save_fix:]
            problems.append(failed); continue
        back_off = tail_jcc(cb, jcc, img)
        site = win[0].address
        covered.update(done)
        claimed.append((site, site + n))
        records.append({"kind": "window", "rva": site - img.base,
                        "orig": b"".join(bytes(i.bytes) for i in win).hex(), "len": n,
                        "cave": cave_start, "back_fixup": back_off + 6, "back_rva": site - img.base + n,
                        "transforms": [[hex(a), req[a]] for a in done],
                        "insn": "; ".join("%s %s" % (i.mnemonic, i.op_str) for i in win)})
    missing = [hex(a) for a in req if a not in covered]
    if missing:
        problems.append("not covered: %s" % ", ".join(missing))
    for ea in sites.get("render_scale", []):
        # FrameParams::TerrainHeightScale store (mov dword [rcx+disp], 0x3C23D70A): store RSCALE when the
        # renderer's terrain (global sites["render_terrain_rva"]) is the registered terrain, else 0.01,
        # and publish the value in RENDER for the renderer's culling sites.
        ins_list, n = displaced(img, ea)
        first = ins_list[0]
        if first.mnemonic != "mov" or first.operands[1].type == X86_OP_MEM or \
                (first.operands[1].imm & 0xFFFFFFFF) != 0x3C23D70A or first.operands[0].type != X86_OP_MEM:
            problems.append("render %x: unexpected %s %s" % (ea, first.mnemonic, first.op_str)); continue
        if not all(relocatable(i) for i in ins_list[1:]):
            problems.append("render %x: displaced code not relocatable" % ea); continue
        dst = first.op_str.split(",")[0].replace("dword ptr ", "")
        live = flags_live_after(img, ea + n)
        lines = ["push rax", "push rdx"] + (["pushfq"] if live else []) + [
            "mov edx, 0x3c23d70a",
            "movabs rax, {IMG:%s}" % sites["render_terrain_rva"],
            "mov rax, qword ptr [rax]",
            "test rax, rax", "je @store",
            "cmp rax, qword ptr {TERRAIN}", "jne @store",
            "mov edx, dword ptr {RSCALE}",
            "store:",
            "mov dword ptr %s, edx" % dst,
            "mov dword ptr {RENDER}, edx",
        ] + (["popfq"] if live else []) + ["pop rdx", "pop rax"]
        start = cb.emit(lines)
        cb.code += b"".join(bytes(i.bytes) for i in ins_list[1:])
        back_off = cb.base_off + len(cb.code)
        cb.code += b"\xff\x25\x00\x00\x00\x00" + struct.pack("<Q", 0)
        records.append({"kind": "render_scale", "rva": ea - img.base,
                        "orig": b"".join(bytes(i.bytes) for i in ins_list).hex(), "len": n,
                        "cave": start, "back_fixup": back_off + 6, "back_rva": ea - img.base + n,
                        "flags_saved": live, "insn": "%s %s" % (first.mnemonic, first.op_str)})
    redirects = []
    for ea in sites.get("render_loads", []):
        # height-only `movss/mulss xmm, dword [rip+0.01]`: re-point the disp32 at RENDER in place.
        ins = img.insns(ea, 1)[0]
        mems = [op for op in ins.operands if op.type == X86_OP_MEM and op.mem.base == X86_REG_RIP]
        if ins.mnemonic not in ("movss", "mulss") or len(mems) != 1 or \
                ea + ins.size + mems[0].mem.disp != sites["render_const"]:
            problems.append("redirect %x: unexpected %s %s" % (ea, ins.mnemonic, ins.op_str)); continue
        redirects.append({"rva": ea - img.base, "len": ins.size, "disp_off": ins.disp_offset,
                          "field": "RENDER", "orig": bytes(ins.bytes).hex(), "insn": "%s %s" % (ins.mnemonic, ins.op_str)})
    out = {"exe": exe, "image_base": img.base, "data": DATA, "data_size": DATA_SIZE,
           "cave_region": cb.base_off, "code": cb.code.hex(), "alloc_size": DATA_SIZE + len(cb.code),
           "records": records, "redirects": redirects, "img_fixups": cb.img_fixups, "problems": problems,
           "render_terrain_rva": sites.get("render_terrain_rva", "0")}
    json.dump(out, open(outp, "w"), indent=1)
    print("records", len(records), "problems", len(problems), "cave bytes", len(cb.code))
    for p in problems:
        print("  ", p)


if __name__ == "__main__":
    if len(sys.argv) > 4:
        load_funcs(sys.argv[4])
    build(sys.argv[1], json.load(open(sys.argv[2])), sys.argv[3])
