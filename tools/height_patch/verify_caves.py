import json, sys, bisect
from capstone import *
from capstone.x86 import *
import pefile
caves = json.load(open(sys.argv[1])); funcs = json.load(open(sys.argv[2])); exe = caves["exe"]
pe = pefile.PE(exe, fast_load=True); base = pe.OPTIONAL_HEADER.ImageBase; data = open(exe, "rb").read()
def off(va):
    rva = va - base
    for s in pe.sections:
        if s.VirtualAddress <= rva < s.VirtualAddress + s.Misc_VirtualSize: return rva - s.VirtualAddress + s.PointerToRawData
md = Cs(CS_ARCH_X86, CS_MODE_64); md.detail = True
starts = sorted(f[0] for f in funcs); fmap = {f[0]: f for f in funcs}
def func_of(ea):
    i = bisect.bisect_right(starts, ea) - 1
    if i < 0: return None
    f = fmap[starts[i]]
    return f if any(c[0] <= ea < c[1] for c in f[1]) else None
bad = 0
for r in caves["records"]:
    ea = base + r["rva"]; f = func_of(ea)
    targets = set()
    for (s, e) in (f[1] if f else []):
        for ins in md.disasm(data[off(s):off(s) + (e - s)], s):
            if ins.mnemonic.startswith("j") or ins.mnemonic == "call":
                for op in ins.operands:
                    if op.type == X86_OP_IMM: targets.add(op.imm)
    inside = [t for t in targets if ea < t < ea + r["len"]]
    if inside:
        bad += 1; print("BRANCH INTO DISPLACED", hex(ea), [hex(t) for t in inside])
    # original bytes still match the file
    if data[off(ea):off(ea) + r["len"]].hex() != r["orig"]:
        bad += 1; print("ORIG MISMATCH", hex(ea))
print("records", len(caves["records"]), "bad", bad)
# disassemble two caves for eyeballing
code = bytes.fromhex(caves["code"]); region = caves["cave_region"]
for r in [caves["records"][0], caves["records"][2]]:
    o = r["cave"] - region
    print("--- cave for", r["kind"], hex(base + r["rva"]), r.get("insn", ""))
    for ins in md.disasm(code[o:o + 140], 0x10000000 + r["cave"]):
        txt = "%s %s" % (ins.mnemonic, ins.op_str)
        if "rip" in ins.op_str:
            tgt = ins.address + ins.size + ins.disp - 0x10000000
            txt += "    ; data+0x%x" % tgt
        print("  %x: %s" % (ins.address - 0x10000000, txt))
        if ins.mnemonic == "jmp" and "qword ptr [rip]" in ins.op_str: break
