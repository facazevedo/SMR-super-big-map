"""Write the helper's text profile for one executable from gen_caves.py output.

usage: mkprofile.py <caves.json> <exe> <out.txt>

The profile is gated by the executable's SHA-256: the helper refuses any process whose image does not
hash to it.
"""
import hashlib, json, os, struct, sys

c = json.load(open(sys.argv[1]))
exe = sys.argv[2]
sha = hashlib.sha256(open(exe, "rb").read()).hexdigest().upper()
if c["problems"]:
    sys.exit("caves have problems: %r" % c["problems"])
rscale = struct.unpack("<I", struct.pack("<f", 0.01 * 4 / 3))[0]
lines = [
    "sbm-height-patch-profile 1",
    "exe %s" % os.path.basename(exe),
    "sha256 %s" % sha,
    "data_size %d" % c["data_size"],
    "alloc_size %d" % c["alloc_size"],
    "rscale_bits %08X" % rscale,
    "render_terrain %s" % c.get("render_terrain_rva", "0"),
]
for k, v in c["data"].items():
    lines.append("field %s %d" % (k, v))
for r in c["records"]:
    lines.append("site %s %X %d %d %d %X %s" % (r["kind"], r["rva"], r["len"], r["cave"], r["back_fixup"],
                                               r["back_rva"], r["orig"]))
for r in c.get("redirects", []):
    lines.append("redir %X %d %d %s %s" % (r["rva"], r["len"], r["disp_off"], r["field"], r["orig"]))
for off, rva in c.get("img_fixups", []):
    lines.append("img %d %X" % (off, rva))
code = c["code"]
for i in range(0, len(code), 128):
    lines.append("code %s" % code[i:i + 128])
lines.append("end")
open(sys.argv[3], "w", newline="\n").write("\n".join(lines) + "\n")
print("profile", sys.argv[3], "sites", len(c["records"]), "sha", sha)
