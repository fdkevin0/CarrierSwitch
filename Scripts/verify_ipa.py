#!/usr/bin/env python3
"""Independent Mach-O, CodeDirectory, CoreEntitlements DER, and CodeResources verifier.

Verifies ad-hoc signed iOS .ipa/.tipa bundles produced by either Apple codesign
(macOS) or rcodesign (Linux) using Python 3 standard library only.
"""

from __future__ import annotations

import argparse
import hashlib
import plistlib
import re
import struct
import sys
import zipfile
from pathlib import Path, PurePosixPath
from typing import Any

# Mach-O magic numbers and constants
FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF
MH_MAGIC = 0xFEEDFACE
MH_CIGAM = 0xCEFAEDFE
MH_MAGIC_64 = 0xFEEDFACF
MH_CIGAM_64 = 0xCFFAEDFE
CPU_TYPE_ARM64 = 0x0100000C
LC_CODE_SIGNATURE = 0x1D

# Code signing magic numbers, slots, and flags (Apple CSCommon.h)
CSMAGIC_EMBEDDED_SIGNATURE = 0xFADE0CC0
CSMAGIC_CODEDIRECTORY = 0xFADE0C02
CSMAGIC_EMBEDDED_ENTITLEMENTS = 0xFADE7171
CSMAGIC_EMBEDDED_DER_ENTITLEMENTS = 0xFADE7172

CSSLOT_CODEDIRECTORY = 0
CSSLOT_ENTITLEMENTS = 5
CSSLOT_DER_ENTITLEMENTS = 7

CS_ADHOC = 0x00000002
CS_HASH_TYPE_SHA256 = 2
CS_EXECSEG_MAIN_BINARY = 0x00000001
MIN_CD_VERSION = 0x20400

APP_PREFIX = "Payload/CarrierSwitch.app/"
EXPECTED_EXECUTABLE = "CarrierSwitch"
REQUIRED_ASSETS = (
    "Assets.car",
    "AppIcon60x60@2x.png",
    "AppIcon76x76@2x~ipad.png",
)
ALWAYS_OMITTED_FILES = frozenset(
    {
        "Info.plist",
        "PkgInfo",
        "version.plist",
        "embedded.provisionprofile",
        "embedded.mobileprovision",
    }
)


class VerificationError(Exception):
    """Raised when any cryptographic or structural invariant fails."""


# ---------------------------------------------------------------------------
# ASN.1 DER parser for Apple CoreEntitlements (0xFADE7172 payload)
# ---------------------------------------------------------------------------


def _read_tlv(buf: bytes, offset: int) -> tuple[int, bytes, int]:
    if offset >= len(buf):
        raise VerificationError(f"Truncated DER TLV at offset {offset}")
    tag = buf[offset]
    pos = offset + 1
    if (tag & 0x1F) == 0x1F:
        raise VerificationError(f"Unsupported multi-byte DER tag {tag:#x} at offset {offset}")
    if pos >= len(buf):
        raise VerificationError(f"Truncated DER length at offset {pos}")

    first_len = buf[pos]
    pos += 1
    if first_len < 0x80:
        length = first_len
    elif first_len == 0x80:
        raise VerificationError(f"Indefinite DER length not allowed at offset {pos - 1}")
    else:
        num_octets = first_len & 0x7F
        if pos + num_octets > len(buf):
            raise VerificationError(f"Truncated DER multi-byte length at offset {pos}")
        len_bytes = buf[pos : pos + num_octets]
        if len_bytes[0] == 0:
            raise VerificationError(f"Non-canonical DER length leading zero at offset {pos}")
        length = int.from_bytes(len_bytes, "big")
        if length < 0x80:
            raise VerificationError(f"Non-canonical DER long-form length {length} at offset {pos}")
        pos += num_octets

    end = pos + length
    if end > len(buf):
        raise VerificationError(
            f"DER value exceeds buffer (offset={pos}, length={length}, total={len(buf)})"
        )
    return tag, buf[pos:end], end


def _decode_der_integer(val: bytes) -> int:
    if not val:
        raise VerificationError("Empty DER INTEGER value")
    if len(val) > 1:
        # Canonical DER requires minimal two's-complement encoding:
        # first 9 bits cannot be all 0s or all 1s.
        if (val[0] == 0x00 and (val[1] & 0x80) == 0) or (
            val[0] == 0xFF and (val[1] & 0x80) == 0x80
        ):
            raise VerificationError(f"Non-canonical DER INTEGER encoding: {val.hex()}")
    return int.from_bytes(val, "big", signed=True)


def _decode_der_value(tag: int, val: bytes) -> Any:
    if tag == 0x01:  # BOOLEAN
        if len(val) != 1 or val[0] not in (0x00, 0xFF):
            raise VerificationError(f"Non-canonical DER BOOLEAN value: {val.hex()}")
        return val[0] == 0xFF
    if tag == 0x02:  # INTEGER
        return _decode_der_integer(val)
    if tag == 0x04:  # OCTET STRING
        return bytes(val)
    if tag == 0x0C:  # UTF8String
        try:
            return val.decode("utf-8")
        except UnicodeDecodeError as exc:
            raise VerificationError(f"Invalid UTF-8 in DER UTF8String: {exc}") from exc
    if tag == 0x30:  # SEQUENCE (array)
        items: list[Any] = []
        pos = 0
        while pos < len(val):
            item_tag, item_val, pos = _read_tlv(val, pos)
            items.append(_decode_der_value(item_tag, item_val))
        return items
    if tag == 0xB0:  # [CONTEXT 16] dictionary
        return _decode_der_dict(val)
    raise VerificationError(f"Unsupported CoreEntitlements DER value tag: {tag:#x}")


def _decode_der_dict(buf: bytes) -> dict[str, Any]:
    result: dict[str, Any] = {}
    keys: list[str] = []
    pos = 0
    while pos < len(buf):
        entry_tag, entry_val, pos = _read_tlv(buf, pos)
        if entry_tag != 0x30:
            raise VerificationError(
                f"Expected SEQUENCE (0x30) for DER dict entry, got {entry_tag:#x}"
            )
        key_tag, key_val, inner_pos = _read_tlv(entry_val, 0)
        if key_tag != 0x0C:
            raise VerificationError(
                f"Expected UTF8String (0x0C) for DER dict key, got {key_tag:#x}"
            )
        try:
            key = key_val.decode("utf-8")
        except UnicodeDecodeError as exc:
            raise VerificationError(f"Invalid UTF-8 in DER dict key: {exc}") from exc
        val_tag, val_bytes, inner_pos = _read_tlv(entry_val, inner_pos)
        if inner_pos != len(entry_val):
            raise VerificationError(f"Trailing bytes in DER dict entry for key {key!r}")
        if key in result:
            raise VerificationError(f"Duplicate key in DER entitlements: {key!r}")
        keys.append(key)
        result[key] = _decode_der_value(val_tag, val_bytes)

    expected_order = sorted(keys, key=lambda k: k.encode("utf-8"))
    if keys != expected_order:
        raise VerificationError(
            f"Non-canonical DER entitlement key order: got {keys}, expected {expected_order}"
        )
    return result


def parse_core_entitlements_der(der: bytes) -> dict[str, Any]:
    """Parse an Apple CoreEntitlements ASN.1 DER payload (0x70 -> version 1, 0xB0 dict)."""
    top_tag, top_val, end = _read_tlv(der, 0)
    if end != len(der):
        raise VerificationError(
            f"Trailing bytes after CoreEntitlements DER root ({len(der) - end} bytes)"
        )
    if top_tag != 0x70:
        raise VerificationError(
            f"Expected CoreEntitlements [APPLICATION 16] (0x70), got {top_tag:#x}"
        )

    ver_tag, ver_val, pos = _read_tlv(top_val, 0)
    if ver_tag != 0x02:
        raise VerificationError(
            f"Expected INTEGER (0x02) for CoreEntitlements version, got {ver_tag:#x}"
        )
    version = _decode_der_integer(ver_val)
    if version != 1:
        raise VerificationError(f"Unsupported CoreEntitlements DER version: {version}")

    dict_tag, dict_val, pos = _read_tlv(top_val, pos)
    if dict_tag != 0xB0:
        raise VerificationError(
            f"Expected [CONTEXT 16] (0xB0) for CoreEntitlements dict, got {dict_tag:#x}"
        )
    if pos != len(top_val):
        raise VerificationError(
            f"Unexpected trailing elements in CoreEntitlements DER root ({len(top_val) - pos} bytes)"
        )
    return _decode_der_dict(dict_val)


def _strict_equal(left: Any, right: Any) -> bool:
    """Type-strict deep equality (prevents Python bool/int conflation like True == 1)."""
    if type(left) is not type(right):
        return False
    if isinstance(left, dict):
        if left.keys() != right.keys():
            return False
        return all(_strict_equal(left[k], right[k]) for k in left)
    if isinstance(left, list):
        if len(left) != len(right):
            return False
        return all(_strict_equal(a, b) for a, b in zip(left, right))
    return left == right


# ---------------------------------------------------------------------------
# Mach-O & LC_CODE_SIGNATURE parsing
# ---------------------------------------------------------------------------


def _extract_macho_slices(binary: bytes) -> list[tuple[int, bytes]]:
    if len(binary) < 8:
        raise VerificationError("Mach-O binary is too small")

    be_magic = struct.unpack_from(">I", binary, 0)[0]
    slices: list[tuple[int, bytes]] = []

    if be_magic == FAT_MAGIC:
        nfat_arch = struct.unpack_from(">I", binary, 4)[0]
        if nfat_arch < 1 or 8 + nfat_arch * 20 > len(binary):
            raise VerificationError(f"Invalid fat Mach-O header (nfat_arch={nfat_arch})")
        for idx in range(nfat_arch):
            cputype, _cpusubtype, offset, size, _align = struct.unpack_from(
                ">IIIII", binary, 8 + idx * 20
            )
            if offset + size > len(binary) or size < 28:
                raise VerificationError(
                    f"Fat slice {idx} out of bounds (offset={offset}, size={size})"
                )
            slices.append((cputype, binary[offset : offset + size]))
    elif be_magic == FAT_MAGIC_64:
        nfat_arch = struct.unpack_from(">I", binary, 4)[0]
        if nfat_arch < 1 or 8 + nfat_arch * 32 > len(binary):
            raise VerificationError(f"Invalid fat64 Mach-O header (nfat_arch={nfat_arch})")
        for idx in range(nfat_arch):
            cputype, _cpusubtype, offset, size, _align, _reserved = struct.unpack_from(
                ">IIQQII", binary, 8 + idx * 32
            )
            if offset + size > len(binary) or size < 28:
                raise VerificationError(
                    f"Fat64 slice {idx} out of bounds (offset={offset}, size={size})"
                )
            slices.append((cputype, binary[offset : offset + size]))
    else:
        endian, is_64 = _macho_format(binary)
        header_size = 32 if is_64 else 28
        if len(binary) < header_size:
            raise VerificationError("Truncated thin Mach-O header")
        cputype = struct.unpack_from(f"{endian}I", binary, 4)[0]
        slices.append((cputype, binary))

    if not any(cpu == CPU_TYPE_ARM64 for cpu, _ in slices):
        found = [hex(cpu) for cpu, _ in slices]
        raise VerificationError(f"No arm64 (0x100000c) Mach-O slice found; saw {found}")
    return slices


def _macho_format(macho: bytes) -> tuple[str, bool]:
    if len(macho) < 4:
        raise VerificationError("Mach-O slice shorter than 4 bytes")
    raw_be = struct.unpack_from(">I", macho, 0)[0]
    if raw_be == MH_MAGIC_64:
        return ">", True
    if raw_be == MH_CIGAM_64:
        return "<", True
    if raw_be == MH_MAGIC:
        return ">", False
    if raw_be == MH_CIGAM:
        return "<", False
    raise VerificationError(f"Unrecognized Mach-O magic: {raw_be:#010x}")


def _find_code_signature(macho: bytes) -> tuple[int, int]:
    endian, is_64 = _macho_format(macho)
    header_size = 32 if is_64 else 28
    if len(macho) < header_size:
        raise VerificationError("Truncated Mach-O header")

    _magic, _cputype, _cpusubtype, _filetype, ncmds, sizeofcmds, _flags = struct.unpack_from(
        f"{endian}IIIIIII", macho, 0
    )
    cmds_end = header_size + sizeofcmds
    if cmds_end > len(macho):
        raise VerificationError("Mach-O load commands exceed slice length")

    offset = header_size
    found: tuple[int, int] | None = None
    for _ in range(ncmds):
        if offset + 8 > cmds_end:
            raise VerificationError("Truncated Mach-O load command")
        cmd, cmdsize = struct.unpack_from(f"{endian}II", macho, offset)
        if cmdsize < 8 or offset + cmdsize > cmds_end:
            raise VerificationError(f"Invalid Mach-O load command size {cmdsize} at {offset}")
        if cmd == LC_CODE_SIGNATURE:
            if cmdsize != 16:
                raise VerificationError(f"Unexpected LC_CODE_SIGNATURE cmdsize: {cmdsize}")
            if found is not None:
                raise VerificationError("Duplicate LC_CODE_SIGNATURE load command")
            dataoff, datasize = struct.unpack_from(f"{endian}II", macho, offset + 8)
            if dataoff + datasize > len(macho):
                raise VerificationError(
                    f"LC_CODE_SIGNATURE out of bounds (dataoff={dataoff}, datasize={datasize})"
                )
            found = (dataoff, datasize)
        offset += cmdsize

    if found is None:
        raise VerificationError("Missing LC_CODE_SIGNATURE load command")
    return found


def _parse_superblob(sig_bytes: bytes) -> dict[int, tuple[int, bytes]]:
    if len(sig_bytes) < 12:
        raise VerificationError("LC_CODE_SIGNATURE too small for SuperBlob header")
    sb_magic, sb_len, sb_count = struct.unpack_from(">III", sig_bytes, 0)
    if sb_magic != CSMAGIC_EMBEDDED_SIGNATURE:
        raise VerificationError(
            f"Expected SuperBlob magic {CSMAGIC_EMBEDDED_SIGNATURE:#x}, got {sb_magic:#x}"
        )
    if sb_len < 12 or sb_len > len(sig_bytes):
        raise VerificationError(
            f"Invalid SuperBlob length {sb_len} (datasize={len(sig_bytes)})"
        )
    if 12 + sb_count * 8 > sb_len:
        raise VerificationError(f"SuperBlob index table exceeds length (count={sb_count})")

    blobs: dict[int, tuple[int, bytes]] = {}
    for idx in range(sb_count):
        slot_type, slot_offset = struct.unpack_from(">II", sig_bytes, 12 + idx * 8)
        if slot_offset + 8 > sb_len:
            raise VerificationError(
                f"SuperBlob slot {slot_type:#x} header out of bounds (offset={slot_offset})"
            )
        blob_magic, blob_len = struct.unpack_from(">II", sig_bytes, slot_offset)
        if blob_len < 8 or slot_offset + blob_len > sb_len:
            raise VerificationError(
                f"SuperBlob slot {slot_type:#x} length {blob_len} out of bounds"
            )
        if slot_type in blobs:
            raise VerificationError(f"Duplicate SuperBlob slot type {slot_type:#x}")
        blobs[slot_type] = (blob_magic, sig_bytes[slot_offset : slot_offset + blob_len])
    return blobs


def _verify_macho_slice(
    macho: bytes,
    *,
    bundle_id: str,
    info_plist_bytes: bytes,
    code_resources_bytes: bytes,
    variant: str,
    app_group: str | None,
    trollstore_app_id: str | None,
) -> bytes:
    dataoff, datasize = _find_code_signature(macho)
    blobs = _parse_superblob(macho[dataoff : dataoff + datasize])

    if CSSLOT_CODEDIRECTORY not in blobs:
        raise VerificationError("SuperBlob missing CodeDirectory (slot 0)")
    cd_magic, cd_blob = blobs[CSSLOT_CODEDIRECTORY]
    if cd_magic != CSMAGIC_CODEDIRECTORY:
        raise VerificationError(f"Invalid CodeDirectory magic: {cd_magic:#x}")
    if len(cd_blob) < 88:
        raise VerificationError(f"CodeDirectory too short for version >= 0x20400 ({len(cd_blob)}B)")

    (
        _magic,
        cd_len,
        version,
        flags,
        hash_offset,
        ident_offset,
        n_special_slots,
        n_code_slots,
        code_limit,
        hash_size,
        hash_type,
        _platform,
        page_size_log2,
        _spare2,
    ) = struct.unpack_from(">IIIIIIIIIBBBBI", cd_blob, 0)

    if cd_len != len(cd_blob):
        raise VerificationError(f"CodeDirectory length mismatch ({cd_len} vs {len(cd_blob)})")
    if version < MIN_CD_VERSION:
        raise VerificationError(
            f"CodeDirectory version {version:#x} < required {MIN_CD_VERSION:#x}"
        )
    if (flags & CS_ADHOC) == 0:
        raise VerificationError(f"CodeDirectory missing CS_ADHOC flag (flags={flags:#x})")
    if hash_type != CS_HASH_TYPE_SHA256 or hash_size != 32:
        raise VerificationError(
            f"Expected SHA-256 CodeDirectory (hashType=2, hashSize=32), "
            f"got hashType={hash_type}, hashSize={hash_size}"
        )
    if page_size_log2 == 0 or page_size_log2 > 24:
        raise VerificationError(f"Invalid CodeDirectory pageSize shift: {page_size_log2}")

    _scatter, _team, _spare3, code_limit64, _exec_base, _exec_limit, exec_seg_flags = (
        struct.unpack_from(">IIIQQQQ", cd_blob, 44)
    )
    if (exec_seg_flags & CS_EXECSEG_MAIN_BINARY) == 0:
        raise VerificationError(
            f"CodeDirectory missing CS_EXECSEG_MAIN_BINARY (execSegFlags={exec_seg_flags:#x})"
        )

    if ident_offset >= len(cd_blob):
        raise VerificationError(f"CodeDirectory identOffset {ident_offset} out of bounds")
    try:
        ident_end = cd_blob.index(b"\x00", ident_offset)
    except ValueError as exc:
        raise VerificationError("CodeDirectory identifier is not NUL-terminated") from exc
    identifier = cd_blob[ident_offset:ident_end].decode("utf-8", errors="strict")
    if identifier != bundle_id:
        raise VerificationError(
            f"CodeDirectory identifier {identifier!r} != expected {bundle_id!r}"
        )

    effective_limit = code_limit64 if code_limit64 != 0 else code_limit
    if effective_limit <= 0 or effective_limit > dataoff:
        raise VerificationError(
            f"Invalid CodeDirectory codeLimit {effective_limit} (LC_CODE_SIGNATURE dataoff={dataoff})"
        )

    page_bytes = 1 << page_size_log2
    expected_code_slots = (effective_limit + page_bytes - 1) // page_bytes
    if n_code_slots != expected_code_slots:
        raise VerificationError(
            f"CodeDirectory nCodeSlots={n_code_slots} != expected {expected_code_slots}"
        )
    if n_special_slots < 7:
        raise VerificationError(
            f"CodeDirectory nSpecialSlots={n_special_slots} < 7 (missing DER slot -7)"
        )
    if hash_offset < n_special_slots * hash_size:
        raise VerificationError(
            f"CodeDirectory hashOffset {hash_offset} too small for {n_special_slots} special slots"
        )
    if hash_offset + n_code_slots * hash_size > len(cd_blob):
        raise VerificationError("CodeDirectory code hash array exceeds blob length")

    # Verify every code page up to codeLimit
    for idx in range(n_code_slots):
        start = idx * page_bytes
        end = min(start + page_bytes, effective_limit)
        actual = hashlib.sha256(macho[start:end]).digest()
        slot_pos = hash_offset + idx * hash_size
        expected = cd_blob[slot_pos : slot_pos + hash_size]
        if actual != expected:
            raise VerificationError(
                f"Code page {idx} (bytes {start}..{end}) SHA-256 mismatch: "
                f"actual={actual.hex()} expected={expected.hex()}"
            )

    def read_special_slot(slot_number: int) -> bytes:
        pos = hash_offset - slot_number * hash_size
        return cd_blob[pos : pos + hash_size]

    # Special slot -1: Info.plist
    info_hash = hashlib.sha256(info_plist_bytes).digest()
    if read_special_slot(1) != info_hash:
        raise VerificationError("CodeDirectory special slot -1 (Info.plist) SHA-256 mismatch")

    # Special slot -3: _CodeSignature/CodeResources
    cr_hash = hashlib.sha256(code_resources_bytes).digest()
    if read_special_slot(3) != cr_hash:
        raise VerificationError(
            "CodeDirectory special slot -3 (_CodeSignature/CodeResources) SHA-256 mismatch"
        )

    # Special slot -5: XML entitlements (0xFADE7171)
    if CSSLOT_ENTITLEMENTS not in blobs:
        raise VerificationError("SuperBlob missing XML entitlements (slot 5 / 0xFADE7171)")
    xml_magic, xml_blob = blobs[CSSLOT_ENTITLEMENTS]
    if xml_magic != CSMAGIC_EMBEDDED_ENTITLEMENTS:
        raise VerificationError(f"Invalid XML entitlements magic: {xml_magic:#x}")
    if read_special_slot(5) != hashlib.sha256(xml_blob).digest():
        raise VerificationError("CodeDirectory special slot -5 (XML entitlements) SHA-256 mismatch")

    # Special slot -7: DER entitlements (0xFADE7172)
    if CSSLOT_DER_ENTITLEMENTS not in blobs:
        raise VerificationError("SuperBlob missing DER entitlements (slot 7 / 0xFADE7172)")
    der_magic, der_blob = blobs[CSSLOT_DER_ENTITLEMENTS]
    if der_magic != CSMAGIC_EMBEDDED_DER_ENTITLEMENTS:
        raise VerificationError(f"Invalid DER entitlements magic: {der_magic:#x}")
    if read_special_slot(7) != hashlib.sha256(der_blob).digest():
        raise VerificationError("CodeDirectory special slot -7 (DER entitlements) SHA-256 mismatch")

    try:
        xml_entitlements = plistlib.loads(xml_blob[8:])
    except Exception as exc:
        raise VerificationError(f"Failed to parse XML entitlements plist: {exc}") from exc
    if not isinstance(xml_entitlements, dict):
        raise VerificationError("XML entitlements root is not a dictionary")

    der_payload = der_blob[8:]
    der_entitlements = parse_core_entitlements_der(der_payload)

    if not _strict_equal(xml_entitlements, der_entitlements):
        raise VerificationError(
            f"DER entitlements do not match XML entitlements:\n"
            f"  XML: {xml_entitlements!r}\n"
            f"  DER: {der_entitlements!r}"
        )

    _verify_variant_entitlements(
        der_entitlements,
        variant=variant,
        app_group=app_group,
        trollstore_app_id=trollstore_app_id,
    )
    return der_payload


def _verify_variant_entitlements(
    entitlements: dict[str, Any],
    *,
    variant: str,
    app_group: str | None,
    trollstore_app_id: str | None,
) -> None:
    if variant == "standard":
        if not app_group:
            raise VerificationError("--app-group is required for --variant standard")
        groups = entitlements.get("com.apple.security.application-groups")
        if not _strict_equal(groups, [app_group]):
            raise VerificationError(
                f"standard variant com.apple.security.application-groups={groups!r}, "
                f"expected {[app_group]!r}"
            )
        if "com.apple.private.security.no-sandbox" in entitlements:
            raise VerificationError(
                "standard variant must NOT contain com.apple.private.security.no-sandbox"
            )
        if "platform-application" in entitlements:
            raise VerificationError("standard variant must NOT contain platform-application")
    elif variant == "hotdog":
        if entitlements != {}:
            raise VerificationError(
                f"hotdog variant must have empty entitlements {{}}, got {entitlements!r}"
            )
    elif variant == "trollstore":
        if not trollstore_app_id:
            raise VerificationError("--trollstore-app-id is required for --variant trollstore")
        if entitlements.get("com.apple.private.security.no-sandbox") is not True:
            raise VerificationError(
                "trollstore variant must have com.apple.private.security.no-sandbox == True"
            )
        if entitlements.get("platform-application") is not True:
            raise VerificationError(
                "trollstore variant must have platform-application == True"
            )
        if entitlements.get("application-identifier") != trollstore_app_id:
            raise VerificationError(
                f"trollstore variant application-identifier="
                f"{entitlements.get('application-identifier')!r}, expected {trollstore_app_id!r}"
            )
    else:
        raise VerificationError(f"Unsupported variant: {variant!r}")


# ---------------------------------------------------------------------------
# CodeResources v2 and app bundle asset verification
# ---------------------------------------------------------------------------


def _is_omitted_by_rules2(relpath: str, rules2: Any) -> bool:
    if relpath in ALWAYS_OMITTED_FILES:
        return True
    if not isinstance(rules2, dict):
        return False

    best_weight = -1.0
    best_omit = False
    matched = False
    for pattern, rule in rules2.items():
        if not isinstance(pattern, str):
            continue
        if re.search(pattern, relpath) is None:
            continue
        if isinstance(rule, dict):
            weight = float(rule.get("weight", 1.0))
            omit = bool(rule.get("omit", False))
        else:
            weight = 1.0
            omit = False
        if not matched or weight > best_weight:
            matched = True
            best_weight = weight
            best_omit = omit
    return matched and best_omit


def _verify_code_resources(
    zf: zipfile.ZipFile,
    code_resources_bytes: bytes,
    executable_name: str,
) -> None:
    try:
        cr = plistlib.loads(code_resources_bytes)
    except Exception as exc:
        raise VerificationError(f"Failed to parse _CodeSignature/CodeResources: {exc}") from exc
    if not isinstance(cr, dict):
        raise VerificationError("_CodeSignature/CodeResources root is not a dictionary")

    files2 = cr.get("files2")
    if not isinstance(files2, dict) or not files2:
        raise VerificationError("_CodeSignature/CodeResources missing non-empty files2 dictionary")

    members = {info.filename: info for info in zf.infolist() if not info.is_dir()}

    # Verify required icon/asset files are present, non-empty, and sealed in files2
    for asset in REQUIRED_ASSETS:
        zip_path = APP_PREFIX + asset
        info = members.get(zip_path)
        if info is None:
            raise VerificationError(f"Missing required asset: {zip_path}")
        if info.file_size <= 0:
            raise VerificationError(f"Required asset is empty: {zip_path}")
        if asset not in files2:
            raise VerificationError(f"Required asset is not sealed in CodeResources files2: {asset}")

    # Verify every files2 entry against the archive contents
    for relpath, entry in files2.items():
        if not isinstance(relpath, str) or not relpath:
            raise VerificationError(f"Invalid CodeResources files2 key: {relpath!r}")
        if relpath.startswith("/") or ".." in PurePosixPath(relpath).parts:
            raise VerificationError(f"Unsafe path in CodeResources files2: {relpath!r}")

        zip_path = APP_PREFIX + relpath
        is_optional = isinstance(entry, dict) and bool(entry.get("optional", False))

        if isinstance(entry, dict) and "symlink" in entry:
            if zip_path not in members and not is_optional:
                raise VerificationError(f"Missing sealed symlink in archive: {zip_path}")
            continue

        if not isinstance(entry, dict) or not isinstance(entry.get("hash2"), bytes):
            raise VerificationError(
                f"CodeResources files2 entry for {relpath!r} missing bytes 'hash2'"
            )
        expected_sha256 = entry["hash2"]
        if len(expected_sha256) != 32:
            raise VerificationError(
                f"CodeResources files2 hash2 for {relpath!r} has length {len(expected_sha256)}, expected 32"
            )

        if zip_path not in members:
            if is_optional:
                continue
            raise VerificationError(f"Missing sealed file in archive: {zip_path}")

        file_bytes = zf.read(zip_path)
        actual_sha256 = hashlib.sha256(file_bytes).digest()
        if actual_sha256 != expected_sha256:
            raise VerificationError(
                f"CodeResources files2 SHA-256 mismatch for {relpath!r}: "
                f"actual={actual_sha256.hex()} expected={expected_sha256.hex()}"
            )

        if "hash" in entry:
            expected_sha1 = entry["hash"]
            if not isinstance(expected_sha1, bytes) or len(expected_sha1) != 20:
                raise VerificationError(f"Invalid SHA-1 'hash' in files2 for {relpath!r}")
            if hashlib.sha1(file_bytes).digest() != expected_sha1:
                raise VerificationError(f"CodeResources files2 SHA-1 mismatch for {relpath!r}")

    # Ensure no unexpected unsealed regular files exist inside the app bundle
    rules2 = cr.get("rules2")
    for full_path in sorted(members):
        if not full_path.startswith(APP_PREFIX):
            continue
        relpath = full_path[len(APP_PREFIX) :]
        if relpath == executable_name or relpath.startswith("_CodeSignature/"):
            continue
        if relpath in files2:
            continue
        if _is_omitted_by_rules2(relpath, rules2):
            continue
        raise VerificationError(f"Unsealed file in app bundle not covered by files2: {relpath}")


# ---------------------------------------------------------------------------
# Top-level archive verifier & CLI
# ---------------------------------------------------------------------------


def verify_ipa(
    archive_path: str | Path,
    *,
    variant: str,
    bundle_id: str,
    app_group: str | None = None,
    trollstore_app_id: str | None = None,
    dump_der_path: str | Path | None = None,
) -> bytes:
    """Verify an .ipa or .tipa archive and return its CoreEntitlements DER payload bytes."""
    path = Path(archive_path)
    if not path.is_file():
        raise VerificationError(f"Archive not found: {path}")

    try:
        zf = zipfile.ZipFile(path, "r")
    except zipfile.BadZipFile as exc:
        raise VerificationError(f"Invalid zip archive {path}: {exc}") from exc

    with zf:
        info_path = APP_PREFIX + "Info.plist"
        cr_path = APP_PREFIX + "_CodeSignature/CodeResources"
        exe_path = APP_PREFIX + EXPECTED_EXECUTABLE

        for required in (info_path, cr_path, exe_path):
            if required not in zf.namelist():
                raise VerificationError(f"Archive missing required entry: {required}")

        info_plist_bytes = zf.read(info_path)
        try:
            info_plist = plistlib.loads(info_plist_bytes)
        except Exception as exc:
            raise VerificationError(f"Failed to parse Info.plist: {exc}") from exc
        if not isinstance(info_plist, dict):
            raise VerificationError("Info.plist root is not a dictionary")

        actual_bundle_id = info_plist.get("CFBundleIdentifier")
        if actual_bundle_id != bundle_id:
            raise VerificationError(
                f"Info.plist CFBundleIdentifier={actual_bundle_id!r} != expected {bundle_id!r}"
            )
        executable_name = info_plist.get("CFBundleExecutable")
        if executable_name != EXPECTED_EXECUTABLE:
            raise VerificationError(
                f"Info.plist CFBundleExecutable={executable_name!r} != expected {EXPECTED_EXECUTABLE!r}"
            )

        code_resources_bytes = zf.read(cr_path)
        _verify_code_resources(zf, code_resources_bytes, executable_name)

        macho_binary = zf.read(exe_path)
        slices = _extract_macho_slices(macho_binary)

        der_payload: bytes | None = None
        for _cputype, slice_bytes in slices:
            slice_der = _verify_macho_slice(
                slice_bytes,
                bundle_id=bundle_id,
                info_plist_bytes=info_plist_bytes,
                code_resources_bytes=code_resources_bytes,
                variant=variant,
                app_group=app_group,
                trollstore_app_id=trollstore_app_id,
            )
            if der_payload is None:
                der_payload = slice_der
            elif der_payload != slice_der:
                raise VerificationError("Fat Mach-O slices have differing DER entitlements blobs")

    assert der_payload is not None
    if dump_der_path is not None:
        out = Path(dump_der_path)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_bytes(der_payload)
    return der_payload


def _build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Verify Mach-O signature, CoreEntitlements DER, and CodeResources of an .ipa/.tipa."
    )
    parser.add_argument(
        "--variant",
        required=True,
        choices=("standard", "hotdog", "trollstore"),
        help="Package variant whose entitlement invariants must hold.",
    )
    parser.add_argument(
        "--bundle-id",
        required=True,
        help="Expected CFBundleIdentifier and CodeDirectory identifier.",
    )
    parser.add_argument(
        "--app-group",
        default=None,
        help="Expected App Group identifier (required for --variant standard).",
    )
    parser.add_argument(
        "--trollstore-app-id",
        default=None,
        help="Expected application-identifier (required for --variant trollstore).",
    )
    parser.add_argument(
        "--dump-der",
        default=None,
        metavar="OUT_DER",
        help="Write the verified 0xFADE7172 ASN.1 DER payload to this path.",
    )
    parser.add_argument(
        "archive",
        help="Path to the .ipa or .tipa archive to verify.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = _build_arg_parser()
    args = parser.parse_args(argv)
    try:
        der = verify_ipa(
            args.archive,
            variant=args.variant,
            bundle_id=args.bundle_id,
            app_group=args.app_group,
            trollstore_app_id=args.trollstore_app_id,
            dump_der_path=args.dump_der,
        )
    except VerificationError as exc:
        print(f"FAIL [{args.variant}] {args.archive}: {exc}", file=sys.stderr)
        return 1

    print(
        f"OK [{args.variant}] {args.archive} "
        f"(bundle_id={args.bundle_id}, der_bytes={len(der)}, sha256={hashlib.sha256(der).hexdigest()[:16]})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
