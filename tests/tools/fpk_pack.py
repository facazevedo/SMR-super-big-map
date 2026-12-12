"""Read-only parser for the game's FLPK packs (Packs/*.fpk), Python 3.14+ stdlib only.

Layout (reverse-engineered 2026-11-06 from Shaders.fpk and validated against all 282 sources the
game itself reads from it):
  header  "FLPK", u32 32, u32 1, u32 32, u32 0, u32 table_bytes, u32 table_bytes, then entries
  entry   u32 ?, u32 data_offset, u16 0, u8 flags (0x30), u8 name_len, u32 ?, name bytes
  data    "ZSTD", u32 uncompressed_size, u32 block_size, u32 header_size (16), zstd frame(s)
Used to find the compiled-shader cache entries (ShaderCached3d12.fpk) a modified shader source
must bypass: the cache is keyed by shader name + defines, never by source.

  python tests/tools/fpk_pack.py list <pack>
  python tests/tools/fpk_pack.py grep <pack> <ascii-needle> [<needle>...]   # entries containing all
"""
import struct
import sys
from compression import zstd

ENTRY_START = 0x1C


def entries(data):
    if data[:4] != b"FLPK":
        raise ValueError("not an FLPK pack")
    table_bytes = struct.unpack_from("<I", data, 0x14)[0]
    pos, end = ENTRY_START, 0x20 + table_bytes
    while pos + 16 <= end:
        _, offset, _, flags, name_len, _ = struct.unpack_from("<IIHBBI", data, pos)
        name = data[pos + 16:pos + 16 + name_len]
        if name_len == 0 or len(name) != name_len:
            break
        yield name.decode("utf-8", "replace"), offset, flags
        pos += 16 + name_len


def read(data, offset):
    if data[offset:offset + 4] != b"ZSTD":
        raise ValueError("entry at %d is not a ZSTD block" % offset)
    usize, _block, header = struct.unpack_from("<III", data, offset + 4)
    out, pos = bytearray(), offset + header
    while len(out) < usize:
        # A frame never decodes to more than one block; its compressed size is at most that too.
        chunk = data[pos:pos + _block + 4096]
        dec = zstd.ZstdDecompressor()
        out += dec.decompress(chunk)
        if not dec.eof:
            raise ValueError("truncated zstd frame at %d" % pos)
        pos += len(chunk) - len(dec.unused_data)
    if len(out) != usize:
        raise ValueError("decoded %d bytes, header says %d" % (len(out), usize))
    return bytes(out)


def main(argv):
    mode, pack = argv[0], argv[1]
    data = open(pack, "rb").read()
    if mode == "list":
        for name, offset, flags in entries(data):
            print(name, offset, hex(flags))
    elif mode == "grep":
        needles = [n.encode() for n in argv[2:]]
        for name, offset, _ in entries(data):
            blob = read(data, offset)
            if all(n in blob for n in needles):
                print(name)
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
