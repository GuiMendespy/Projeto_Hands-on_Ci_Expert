#!/usr/bin/env python3
"""
Modelo de referencia AES-128 (FIPS 197) e gerador de vetores da Semana 6.
Gera 18 cenarios (1, 2 e 256 blocos x 3 modos [ECB, CBC, CTR] x cifra/decifra)
e valida contra o vetor do Apendice B da FIPS 197.
"""

from pathlib import Path
from typing import Dict, List, Tuple

SBOX: List[int] = [
    0x63, 0x7C, 0x77, 0x7B, 0xF2, 0x6B, 0x6F, 0xC5, 0x30, 0x01, 0x67, 0x2B, 0xFE, 0xD7, 0xAB, 0x76,
    0xCA, 0x82, 0xC9, 0x7D, 0xFA, 0x59, 0x47, 0xF0, 0xAD, 0xD4, 0xA2, 0xAF, 0x9C, 0xA4, 0x72, 0xC0,
    0xB7, 0xFD, 0x93, 0x26, 0x36, 0x3F, 0xF7, 0xCC, 0x34, 0xA5, 0xE5, 0xF1, 0x71, 0xD8, 0x31, 0x15,
    0x04, 0xC7, 0x23, 0xC3, 0x18, 0x96, 0x05, 0x9A, 0x07, 0x12, 0x80, 0xE2, 0xEB, 0x27, 0xB2, 0x75,
    0x09, 0x83, 0x2C, 0x1A, 0x1B, 0x6E, 0x5A, 0xA0, 0x52, 0x3B, 0xD6, 0xB3, 0x29, 0xE3, 0x2F, 0x84,
    0x53, 0xD1, 0x00, 0xED, 0x20, 0xFC, 0xB1, 0x5B, 0x6A, 0xCB, 0xBE, 0x39, 0x4A, 0x4C, 0x58, 0xCF,
    0xD0, 0xEF, 0xAA, 0xFB, 0x43, 0x4D, 0x33, 0x85, 0x45, 0xF9, 0x02, 0x7F, 0x50, 0x3C, 0x9F, 0xA8,
    0x51, 0xA3, 0x40, 0x8F, 0x92, 0x9D, 0x38, 0xF5, 0xBC, 0xB6, 0xDA, 0x21, 0x10, 0xFF, 0xF3, 0xD2,
    0xCD, 0x0C, 0x13, 0xEC, 0x5F, 0x97, 0x44, 0x17, 0xC4, 0xA7, 0x7E, 0x3D, 0x64, 0x5D, 0x19, 0x73,
    0x60, 0x81, 0x4F, 0xDC, 0x22, 0x2A, 0x90, 0x88, 0x46, 0xEE, 0xB8, 0x14, 0xDE, 0x5E, 0x0B, 0xDB,
    0xE0, 0x32, 0x3A, 0x0A, 0x49, 0x06, 0x24, 0x5C, 0xC2, 0xD3, 0xAC, 0x62, 0x91, 0x95, 0xE4, 0x79,
    0xE7, 0xC8, 0x37, 0x6D, 0x8D, 0xD5, 0x4E, 0xA9, 0x6C, 0x56, 0xF4, 0xEA, 0x65, 0x7A, 0xAE, 0x08,
    0xBA, 0x78, 0x25, 0x2E, 0x1C, 0xA6, 0xB4, 0xC6, 0xE8, 0xDD, 0x74, 0x1F, 0x4B, 0xBD, 0x8B, 0x8A,
    0x70, 0x3E, 0xB5, 0x66, 0x48, 0x03, 0xF6, 0x0E, 0x61, 0x35, 0x57, 0xB9, 0x86, 0xC1, 0x1D, 0x9E,
    0xE1, 0xF8, 0x98, 0x11, 0x69, 0xD9, 0x8E, 0x94, 0x9B, 0x1E, 0x87, 0xE9, 0xCE, 0x55, 0x28, 0xDF,
    0x8C, 0xA1, 0x89, 0x0D, 0xBF, 0xE6, 0x42, 0x68, 0x41, 0x99, 0x2D, 0x0F, 0xB0, 0x54, 0xBB, 0x16,
]

INV_SBOX: List[int] = [0] * 256
for _i, _v in enumerate(SBOX):
    INV_SBOX[_v] = _i

RCON: List[int] = [0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1B, 0x36]


def xtime(a: int) -> int:
    a &= 0xFF
    res = (a << 1) & 0xFF
    if a & 0x80:
        res ^= 0x1B
    return res


def gmul(a: int, b: int) -> int:
    res = 0
    cur_a = a & 0xFF
    cur_b = b & 0xFF
    while cur_b:
        if cur_b & 1:
            res ^= cur_a
        cur_a = xtime(cur_a)
        cur_b >>= 1
    return res & 0xFF


def sub_word(word: List[int]) -> List[int]:
    return [SBOX[b & 0xFF] for b in word]


def rot_word(word: List[int]) -> List[int]:
    return word[1:] + word[:1]


def key_expansion_128(key: bytes) -> List[List[int]]:
    if len(key) != 16:
        raise ValueError("Chave AES-128 deve ter exatamente 16 bytes.")
    w: List[List[int]] = [list(key[4 * i : 4 * i + 4]) for i in range(4)]
    for i in range(4, 44):
        temp = list(w[i - 1])
        if i % 4 == 0:
            temp = sub_word(rot_word(temp))
            temp[0] ^= RCON[i // 4]
        prev = w[i - 4]
        w.append([prev[j] ^ temp[j] for j in range(4)])
    return w


def add_round_key(state: List[List[int]], w: List[List[int]], round_idx: int) -> List[List[int]]:
    # state[row][col] com col = 0..3, row = 0..3
    out = [[0] * 4 for _ in range(4)]
    for c in range(4):
        word = w[4 * round_idx + c]
        for r in range(4):
            out[r][c] = state[r][c] ^ word[r]
    return out


def sub_bytes(state: List[List[int]]) -> List[List[int]]:
    return [[SBOX[state[r][c]] for c in range(4)] for r in range(4)]


def inv_sub_bytes(state: List[List[int]]) -> List[List[int]]:
    return [[INV_SBOX[state[r][c]] for c in range(4)] for r in range(4)]


def shift_rows(state: List[List[int]]) -> List[List[int]]:
    out = [[0] * 4 for _ in range(4)]
    for r in range(4):
        for c in range(4):
            out[r][c] = state[r][(c + r) % 4]
    return out


def inv_shift_rows(state: List[List[int]]) -> List[List[int]]:
    out = [[0] * 4 for _ in range(4)]
    for r in range(4):
        for c in range(4):
            out[r][c] = state[r][(c - r) % 4]
    return out


def mix_columns(state: List[List[int]]) -> List[List[int]]:
    out = [[0] * 4 for _ in range(4)]
    for c in range(4):
        s0, s1, s2, s3 = state[0][c], state[1][c], state[2][c], state[3][c]
        out[0][c] = gmul(2, s0) ^ gmul(3, s1) ^ s2 ^ s3
        out[1][c] = s0 ^ gmul(2, s1) ^ gmul(3, s2) ^ s3
        out[2][c] = s0 ^ s1 ^ gmul(2, s2) ^ gmul(3, s3)
        out[3][c] = gmul(3, s0) ^ s1 ^ s2 ^ gmul(2, s3)
    return out


def inv_mix_columns(state: List[List[int]]) -> List[List[int]]:
    out = [[0] * 4 for _ in range(4)]
    for c in range(4):
        s0, s1, s2, s3 = state[0][c], state[1][c], state[2][c], state[3][c]
        out[0][c] = gmul(14, s0) ^ gmul(11, s1) ^ gmul(13, s2) ^ gmul(9, s3)
        out[1][c] = gmul(9, s0) ^ gmul(14, s1) ^ gmul(11, s2) ^ gmul(13, s3)
        out[2][c] = gmul(13, s0) ^ gmul(9, s1) ^ gmul(14, s2) ^ gmul(11, s3)
        out[3][c] = gmul(11, s0) ^ gmul(13, s1) ^ gmul(9, s2) ^ gmul(14, s3)
    return out


def bytes_to_state(block: bytes) -> List[List[int]]:
    # Ordem FIPS 197: s[r, c] = block[r + 4*c]
    return [[block[r + 4 * c] for c in range(4)] for r in range(4)]


def state_to_bytes(state: List[List[int]]) -> bytes:
    out = bytearray(16)
    for c in range(4):
        for r in range(4):
            out[r + 4 * c] = state[r][c] & 0xFF
    return bytes(out)


def aes128_encrypt_block(block: bytes, key: bytes) -> bytes:
    if len(block) != 16:
        raise ValueError("Bloco AES deve ter 16 bytes.")
    w = key_expansion_128(key)
    state = add_round_key(bytes_to_state(block), w, 0)
    for rnd in range(1, 10):
        state = sub_bytes(state)
        state = shift_rows(state)
        state = mix_columns(state)
        state = add_round_key(state, w, rnd)
    state = sub_bytes(state)
    state = shift_rows(state)
    state = add_round_key(state, w, 10)
    return state_to_bytes(state)


def aes128_decrypt_block(block: bytes, key: bytes) -> bytes:
    if len(block) != 16:
        raise ValueError("Bloco AES deve ter 16 bytes.")
    w = key_expansion_128(key)
    state = add_round_key(bytes_to_state(block), w, 10)
    for rnd in range(9, 0, -1):
        state = inv_shift_rows(state)
        state = inv_sub_bytes(state)
        state = add_round_key(state, w, rnd)
        state = inv_mix_columns(state)
    state = inv_shift_rows(state)
    state = inv_sub_bytes(state)
    state = add_round_key(state, w, 0)
    return state_to_bytes(state)


def xor_bytes(a: bytes, b: bytes) -> bytes:
    return bytes(x ^ y for x, y in zip(a, b))


def inc_counter_128(ctr: bytes) -> bytes:
    val = (int.from_bytes(ctr, byteorder="big") + 1) & ((1 << 128) - 1)
    return val.to_bytes(16, byteorder="big")


def process_blocks(
    blocks: List[bytes],
    key: bytes,
    mode: str,
    decrypt: bool,
    iv: bytes,
    counter: bytes,
) -> List[bytes]:
    mode_u = mode.upper()
    if mode_u not in {"ECB", "CBC", "CTR"}:
        raise ValueError(f"Modo nao suportado na v1.0: {mode}")

    out_blocks: List[bytes] = []
    prev = iv
    cur_ctr = counter

    for blk in blocks:
        if mode_u == "ECB":
            res = aes128_decrypt_block(blk, key) if decrypt else aes128_encrypt_block(blk, key)
        elif mode_u == "CBC":
            if not decrypt:
                res = aes128_encrypt_block(xor_bytes(blk, prev), key)
                prev = res
            else:
                res = xor_bytes(aes128_decrypt_block(blk, key), prev)
                prev = blk
        else:  # CTR
            keystream = aes128_encrypt_block(cur_ctr, key)
            res = xor_bytes(blk, keystream)
            cur_ctr = inc_counter_128(cur_ctr)

        out_blocks.append(res)

    return out_blocks


def verify_fips197_appendix_b() -> None:
    key = bytes.fromhex("2b7e151628aed2a6abf7158809cf4f3c")
    pt = bytes.fromhex("3243f6a8885a308d313198a2e0370734")
    expected_ct = bytes.fromhex("3925841d02dc09fbdc118597196a0b32")

    ct = aes128_encrypt_block(pt, key)
    dec_pt = aes128_decrypt_block(ct, key)
    assert ct == expected_ct, f"Falha FIPS 197 Ap. B: obtido {ct.hex()}, esperado {expected_ct.hex()}"
    assert dec_pt == pt, f"Falha decifra FIPS 197 Ap. B: obtido {dec_pt.hex()}, esperado {pt.hex()}"


def block_to_words_be(block: bytes) -> Tuple[int, int, int, int]:
    # Word 0 em base+0 [127:96] ... Word 3 em base+3 [31:0]
    w0 = int.from_bytes(block[0:4], "big")
    w1 = int.from_bytes(block[4:8], "big")
    w2 = int.from_bytes(block[8:12], "big")
    w3 = int.from_bytes(block[12:16], "big")
    return (w0, w1, w2, w3)


def generate_18_scenarios() -> List[Dict[str, object]]:
    key = bytes.fromhex("2b7e151628aed2a6abf7158809cf4f3c")
    iv = bytes.fromhex("000102030405060708090a0b0c0d0e0f")
    counter = bytes.fromhex("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff")

    block_counts = [1, 2, 256]
    modes = [("ECB", "3'b000"), ("CBC", "3'b001"), ("CTR", "3'b101")]
    directions = [("ENC", False), ("DEC", True)]

    scenarios: List[Dict[str, object]] = []
    idx = 0

    for nblk in block_counts:
        pt_blocks: List[bytes] = []
        for b_i in range(nblk):
            val = ((b_i * 0x11 + 0x32) & 0xFF)
            blk = bytes(((val + k * 7) & 0xFF) for k in range(16))
            pt_blocks.append(blk)

        ct_blocks = process_blocks(pt_blocks, key, "ECB", False, iv, counter)
        cbc_ct_blocks = process_blocks(pt_blocks, key, "CBC", False, iv, counter)
        ctr_ct_blocks = process_blocks(pt_blocks, key, "CTR", False, iv, counter)

        for mode_name, mode_sv in modes:
            for dir_name, is_dec in directions:
                if mode_name == "ECB":
                    in_blocks = ct_blocks if is_dec else pt_blocks
                elif mode_name == "CBC":
                    in_blocks = cbc_ct_blocks if is_dec else pt_blocks
                else:
                    in_blocks = ctr_ct_blocks if is_dec else pt_blocks

                exp_blocks = process_blocks(in_blocks, key, mode_name, is_dec, iv, counter)

                scenarios.append(
                    {
                        "id": idx,
                        "name": f"SCEN_{idx:02d}_{nblk}BLK_{mode_name}_{dir_name}",
                        "num_blocks": nblk,
                        "mode": mode_name,
                        "mode_sv": mode_sv,
                        "decrypt": 1 if is_dec else 0,
                        "key_hex": key.hex(),
                        "iv_hex": iv.hex(),
                        "counter_hex": counter.hex(),
                        "in_blocks": in_blocks,
                        "exp_blocks": exp_blocks,
                    }
                )
                idx += 1

    assert len(scenarios) == 18, f"Esperados 18 cenarios, gerados {len(scenarios)}"
    return scenarios


def emit_svh(scenarios: List[Dict[str, object]], svh_path: Path) -> None:
    lines: List[str] = []
    lines.append("`ifndef WEEK6_AES_VECTORS_SVH")
    lines.append("`define WEEK6_AES_VECTORS_SVH")
    lines.append("")
    lines.append("localparam int NUM_WEEK6_SCENARIOS = 18;")
    lines.append("localparam int MAX_WEEK6_BLOCKS    = 256;")
    lines.append("localparam int MAX_WEEK6_WORDS     = MAX_WEEK6_BLOCKS * 4;")
    lines.append("")

    for sc in scenarios:
        sid = int(sc["id"])
        nblk = int(sc["num_blocks"])
        mode_sv = str(sc["mode_sv"])
        dec_val = int(sc["decrypt"])
        key_hex = str(sc["key_hex"])
        iv_hex = str(sc["iv_hex"])
        ctr_hex = str(sc["counter_hex"])
        in_blocks: List[bytes] = sc["in_blocks"]  # type: ignore[assignment]
        exp_blocks: List[bytes] = sc["exp_blocks"]  # type: ignore[assignment]

        lines.append(f"// {sc['name']}")
        lines.append(f"localparam logic [127:0] VEC_{sid:02d}_KEY     = 128'h{key_hex};")
        lines.append(f"localparam logic [127:0] VEC_{sid:02d}_IV      = 128'h{iv_hex};")
        lines.append(f"localparam logic [127:0] VEC_{sid:02d}_COUNTER = 128'h{ctr_hex};")
        lines.append(f"localparam logic [2:0]   VEC_{sid:02d}_MODE    = {mode_sv};")
        lines.append(f"localparam logic         VEC_{sid:02d}_DECRYPT = 1'b{dec_val};")
        lines.append(f"localparam int           VEC_{sid:02d}_NBLOCKS = {nblk};")

        in_words: List[int] = []
        exp_words: List[int] = []
        for blk in in_blocks:
            in_words.extend(block_to_words_be(blk))
        for blk in exp_blocks:
            exp_words.extend(block_to_words_be(blk))

        in_list_str = ", ".join(f"32'h{w:08x}" for w in in_words)
        exp_list_str = ", ".join(f"32'h{w:08x}" for w in exp_words)

        lines.append(f"localparam logic [31:0] VEC_{sid:02d}_IN_MEM  [0:{len(in_words)-1}] = '{{{in_list_str}}};")
        lines.append(f"localparam logic [31:0] VEC_{sid:02d}_EXP_MEM [0:{len(exp_words)-1}] = '{{{exp_list_str}}};")
        lines.append("")

    lines.append("`endif // WEEK6_AES_VECTORS_SVH")
    svh_path.write_text("\n".join(lines), encoding="utf-8")


def main() -> None:
    verify_fips197_appendix_b()
    scenarios = generate_18_scenarios()
    out_dir = Path(__file__).resolve().parent
    svh_file = out_dir / "week6_aes_vectors.svh"
    emit_svh(scenarios, svh_file)
    print(f"FIPS 197 Apendice B OK. Gerados {len(scenarios)} cenarios em {svh_file}.")


if __name__ == "__main__":
    main()