import struct, sys


def st(ty, handle, formatted, strings):
    body = struct.pack('<BBH', ty, 4 + len(formatted), handle) + formatted
    s = b''.join(x.encode() + b'\0' for x in strings) if strings else b'\0'
    return body + s + b'\0'


out = b''

# --- type 3: system enclosure / chassis.
# QEMU builds type 3 itself but hardcodes chassis type 0x01 (Other); providing
# the whole structure here (binfile) makes QEMU skip its own, so the chassis type
# can be 0x03 (Desktop), matching the host. The <chassis> sysinfo block is dropped
# from the domain XML so libvirt emits no conflicting -smbios type=3 fields.
out += st(3, 0x0300, struct.pack(
    '<BBBBBBBBBIBBBBB',
    1,     # manufacturer
    0x03,  # chassis type: Desktop
    2,     # version
    3,     # serial number
    4,     # asset tag
    0x03,  # boot-up state: Safe
    0x03,  # power supply state: Safe
    0x03,  # thermal state: Safe
    0x03,  # security status: None
    0,     # OEM-defined
    0,     # height
    0,     # number of power cords
    0,     # contained element count
    0,     # contained element record length
    5,     # SKU number
), ['Default string', 'Default string', 'Default string', 'Default string', 'Default string'])


# --- type 7: cache information (4+15 = 19 bytes). Sizes for Ryzen 5 7600 (6 cores):
# L1 6x64 KB = 384 KB, L2 6x1 MB = 6 MB, L3 32 MB. The 15-bit size field is in 1 KB
# units unless bit 15 is set (then 64 KB units), so L3 needs the 64 KB granularity.
def cache(h, name, cfg, size_kb, ecc, assoc):
    enc = size_kb if size_kb < 0x8000 else (0x8000 | (size_kb // 64))
    f = struct.pack('<BHHHHHBBBB', 1, cfg, enc, enc, 0x0020, 0x0020, 0, ecc, 5, assoc)
    return st(7, h, f, [name])


out += cache(0x0700, 'L1 - Cache', 0x0180, 384, 4, 7)
out += cache(0x0701, 'L2 - Cache', 0x0181, 6144, 6, 7)
out += cache(0x0702, 'L3 - Cache', 0x0182, 32768, 6, 8)   # 32 MB

# --- type 8: port connector (4+5 = 9 bytes): int ref, int type, ext ref, ext type, port type
ports = [
    ('', 0x00, 'USB1', 0x12, 0x10), ('', 0x00, 'USB2', 0x12, 0x10),
    ('', 0x00, 'USB3', 0x12, 0x10), ('', 0x00, 'USB4', 0x12, 0x10),
    ('', 0x00, 'USB5', 0x23, 0x10), ('', 0x00, 'USB6', 0x23, 0x10),
    ('', 0x00, 'LAN', 0x0B, 0x1F),
    ('', 0x00, 'HDMI', 0xFF, 0x16),
    ('', 0x00, 'DisplayPort', 0xFF, 0x16),
    ('', 0x00, 'Line Out', 0x1F, 0x1D), ('', 0x00, 'Mic In', 0x1F, 0x1D),
    ('SATA6G_1', 0x22, '', 0x00, 0x20), ('SATA6G_2', 0x22, '', 0x00, 0x20),
]
for i, (ir, it, er, et, pt) in enumerate(ports):
    strs = []
    ii = ei = 0
    if ir:
        strs.append(ir)
        ii = len(strs)
    if er:
        strs.append(er)
        ei = len(strs)
    out += st(8, 0x0800 + i, struct.pack('<BBBBB', ii, it, ei, et, pt), strs)

# --- type 9: system slots (4+9 = 13 bytes)
slots = [('PCIEX16_1', 0xB7, 0x0D, 3, 4, 1), ('PCIEX16_2', 0xAF, 0x0D, 3, 4, 2), ('PCIEX1_1', 0xAD, 0x08, 3, 3, 3)]
for i, (nm, ty, w, use, ln, sid) in enumerate(slots):
    out += st(9, 0x0900 + i, struct.pack('<BBBBBHBB', 1, ty, w, use, ln, sid, 0x04, 0x01), [nm])

# --- type 20: memory device mapped address (4+31 = 35 bytes)
for i, (a, b, arr) in enumerate([(0x00000000, 0x001FFFFF, 0x1300), (0x00400000, 0x009FFFFF, 0x1301)]):
    f = struct.pack('<IIHHBBBQQ', a, b, 0x1100, arr, 0xFF, 0, 0, 0, 0)
    out += st(20, 0x1400 + i, f, [])

# --- type 13: BIOS language information (22 bytes)
out += st(13, 0x0D00, struct.pack('<BB15xB', 1, 0, 1), ['en|US|iso8859-1'])
# --- type 12: system configuration options (5 bytes)
out += st(12, 0x0C00, struct.pack('<B', 1), ['To Be Filled By O.E.M.'])
# --- type 24: hardware security (5 bytes): all "not implemented"
out += st(24, 0x1800, struct.pack('<B', 0xAA), [])


# --- type 28: temperature probes (22 bytes): desc, loc+status, max, min, res, tol, acc, oem, nominal (0.1 C)
def probe(ty, h, desc, loc, mx, mn, res, tol, acc, nom):
    f = struct.pack('<BBhhHhHIh', 1, (3 << 5) | loc, mx, mn, res, tol, acc, 0, nom)
    return st(ty, h, f, [desc])


out += probe(28, 0x1C00, 'CPU Temperature', 3, 1000, 0, 10, 20, 100, 450)
out += probe(28, 0x1C01, 'Motherboard Temperature', 7, 1000, 0, 10, 20, 100, 350)
# --- type 26: voltage probes (22 bytes), mV
out += probe(26, 0x1A00, 'CPU Vcore', 3, 1500, 800, 10, 50, 100, 1200)
out += probe(26, 0x1A01, '+12V', 7, 12600, 11400, 10, 50, 100, 12000)
out += probe(26, 0x1A02, '+5V', 7, 5250, 4750, 10, 50, 100, 5000)


# --- type 27: cooling devices (15 bytes): temp probe handle, type+status, group, oem, nominal rpm, description
def fan(h, probe_h, desc, ftype, rpm):
    f = struct.pack('<HBBIHB', probe_h, (3 << 5) | ftype, 0, 0, rpm, 1)
    return st(27, h, f, [desc])


out += fan(0x1B00, 0x1C00, 'CPU Fan', 3, 1200)
out += fan(0x1B01, 0x1C01, 'Chassis Fan 1', 6, 900)
out += fan(0x1B02, 0x1C01, 'Chassis Fan 2', 6, 900)
# --- type 41: onboard devices extended (11 bytes): designation, type|enabled, instance, segment, bus, devfn
for i, (nm, ty) in enumerate([('Onboard LAN', 0x85), ('Onboard Audio', 0x87), ('Onboard SATA', 0x89)]):
    out += st(41, 0x2900 + i, struct.pack('<BBBHBB', 1, ty, 1, 0, 0xFF, 0xFF), [nm])

open(sys.argv[1], 'wb').write(out)
print(len(out), 'bytes')
