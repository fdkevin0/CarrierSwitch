#!/usr/bin/env python3
"""Linear unit tests for Scripts/verify_ipa.py using self-contained Mach-O/DER fixtures."""

from __future__ import annotations

import contextlib
import hashlib
import io
import plistlib
import shutil
import struct
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from typing import Any

SCRIPTS_DIR = Path(__file__).resolve().parents[2] / "Scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import verify_ipa  # noqa: E402

BUNDLE_ID = "com.fdkevin.carrierswitch"
APP_GROUP = "group.com.fdkevin.carrierswitch"
TROLLSTORE_TEAM = "CSWITCH000"
TROLLSTORE_APP_ID = f"{TROLLSTORE_TEAM}.{BUNDLE_ID}"


# ---------------------------------------------------------------------------
# Minimal CoreEntitlements ASN.1 DER encoder for synthetic test fixtures
# ---------------------------------------------------------------------------


def _der_len(n: int) -> bytes:
    if n < 0x80:
        return bytes([n])
    raw = n.to_bytes((n.bit_length() + 7) // 8, "big")
    return bytes([0x80 | len(raw)]) + raw


def _der_tlv(tag: int, body: bytes) -> bytes:
    return bytes([tag]) + _der_len(len(body)) + body


def _der_value(value: Any, *, bool_true_byte: int = 0xFF) -> bytes:
    if isinstance(value, bool):
        return _der_tlv(0x01, bytes([bool_true_byte if value else 0x00]))
    if isinstance(value, str):
        return _der_tlv(0x0C, value.encode("utf-8"))
    body = b"".join(_der_value(item, bool_true_byte=bool_true_byte) for item in value)
    return _der_tlv(0x30, body)


def _der_dict(
    mapping: dict[str, Any], *, sort_keys: bool = True, bool_true_byte: int = 0xFF
) -> bytes:
    keys = sorted(mapping.keys(), key=lambda k: k.encode("utf-8")) if sort_keys else list(mapping)
    entries = []
    for key in keys:
        k_der = _der_tlv(0x0C, key.encode("utf-8"))
        v_der = _der_value(mapping[key], bool_true_byte=bool_true_byte)
        entries.append(_der_tlv(0x30, k_der + v_der))
    return _der_tlv(0xB0, b"".join(entries))


def encode_core_entitlements_der(
    mapping: dict[str, Any], *, sort_keys: bool = True, bool_true_byte: int = 0xFF
) -> bytes:
    body = _der_tlv(0x02, b"\x01") + _der_dict(
        mapping, sort_keys=sort_keys, bool_true_byte=bool_true_byte
    )
    return _der_tlv(0x70, body)


# ---------------------------------------------------------------------------
# Minimal Mach-O + LC_CODE_SIGNATURE + IPA fixture builder
# ---------------------------------------------------------------------------


def _build_signed_macho(
    *,
    info_plist_bytes: bytes,
    code_resources_bytes: bytes,
    xml_entitlements: dict[str, Any],
    der_payload: bytes | None = None,
    cputype: int = verify_ipa.CPU_TYPE_ARM64,
    cd_flags: int = verify_ipa.CS_ADHOC,
    exec_seg_flags: int = verify_ipa.CS_EXECSEG_MAIN_BINARY,
    cd_identifier: str = BUNDLE_ID,
    flip_code_byte: bool = False,
) -> bytes:
    page_shift = 12
    page_size = 1 << page_shift
    code_limit = page_size * 2  # 8192 bytes before LC_CODE_SIGNATURE

    xml_bytes = plistlib.dumps(xml_entitlements, fmt=plistlib.FMT_XML)
    xml_blob = struct.pack(">II", 0xFADE7171, 8 + len(xml_bytes)) + xml_bytes
    raw_der = (
        der_payload if der_payload is not None else encode_core_entitlements_der(xml_entitlements)
    )
    der_blob = struct.pack(">II", 0xFADE7172, 8 + len(raw_der)) + raw_der

    n_special = 7
    n_code = code_limit // page_size
    ident_bytes = cd_identifier.encode("utf-8") + b"\x00"
    ident_offset = 88
    hash_offset = ident_offset + len(ident_bytes) + n_special * 32
    cd_len = hash_offset + n_code * 32

    sb_header_size = 12 + 3 * 8
    cd_off = sb_header_size
    xml_off = cd_off + cd_len
    der_off = xml_off + len(xml_blob)
    sb_len = der_off + len(der_blob)

    header = struct.pack(
        "<IIIIIIII",
        verify_ipa.MH_MAGIC_64,
        cputype,
        0,
        2,  # MH_EXECUTE
        1,  # ncmds
        16,  # sizeofcmds
        0,
        0,
    )
    lc_sig = struct.pack("<IIII", verify_ipa.LC_CODE_SIGNATURE, 16, code_limit, sb_len)
    code_region = bytearray(header + lc_sig + b"\x90" * (code_limit - 48))

    code_hashes = b"".join(
        hashlib.sha256(code_region[i * page_size : (i + 1) * page_size]).digest()
        for i in range(n_code)
    )

    if flip_code_byte:
        code_region[64] ^= 0xFF

    zero_slot = b"\x00" * 32
    special_slots = {
        1: hashlib.sha256(info_plist_bytes).digest(),
        2: zero_slot,
        3: hashlib.sha256(code_resources_bytes).digest(),
        4: zero_slot,
        5: hashlib.sha256(xml_blob).digest(),
        6: zero_slot,
        7: hashlib.sha256(der_blob).digest(),
    }
    special_bytes = b"".join(special_slots[k] for k in range(n_special, 0, -1))

    cd_header = struct.pack(
        ">IIIIIIIIIBBBBI",
        verify_ipa.CSMAGIC_CODEDIRECTORY,
        cd_len,
        0x20400,
        cd_flags,
        hash_offset,
        ident_offset,
        n_special,
        n_code,
        code_limit,
        32,  # hashSize
        verify_ipa.CS_HASH_TYPE_SHA256,
        0,
        page_shift,
        0,
    )
    cd_ext = struct.pack(
        ">IIIQQQQ",
        0,
        0,
        0,
        0,
        0,
        page_size,
        exec_seg_flags,
    )
    cd_blob = cd_header + cd_ext + ident_bytes + special_bytes + code_hashes

    sb = (
        struct.pack(">III", verify_ipa.CSMAGIC_EMBEDDED_SIGNATURE, sb_len, 3)
        + struct.pack(">II", verify_ipa.CSSLOT_CODEDIRECTORY, cd_off)
        + struct.pack(">II", verify_ipa.CSSLOT_ENTITLEMENTS, xml_off)
        + struct.pack(">II", verify_ipa.CSSLOT_DER_ENTITLEMENTS, der_off)
        + cd_blob
        + xml_blob
        + der_blob
    )
    return bytes(code_region) + sb


def _wrap_fat_macho(slices: list[tuple[int, bytes]]) -> bytes:
    header_size = 8 + 20 * len(slices)
    align = 14
    stride = 1 << align
    cursor = ((header_size + stride - 1) // stride) * stride
    arch_entries = []
    body = bytearray(b"\x00" * (cursor - header_size))
    for cputype, data in slices:
        arch_entries.append(struct.pack(">IIIII", cputype, 0, cursor, len(data), align))
        body.extend(data)
        next_cursor = ((cursor + len(data) + stride - 1) // stride) * stride
        body.extend(b"\x00" * (next_cursor - (cursor + len(data))))
        cursor = next_cursor
    return struct.pack(">II", verify_ipa.FAT_MAGIC, len(slices)) + b"".join(arch_entries) + bytes(body)


def _write_fixture_ipa(
    dest: Path,
    *,
    entitlements: dict[str, Any],
    der_payload: bytes | None = None,
    fat: bool = False,
    cd_flags: int = verify_ipa.CS_ADHOC,
    exec_seg_flags: int = verify_ipa.CS_EXECSEG_MAIN_BINARY,
    cd_identifier: str = BUNDLE_ID,
    flip_code_byte: bool = False,
    tamper_info_plist_after_sign: bool = False,
    tamper_code_resources_after_sign: bool = False,
    tamper_asset_after_cr: bool = False,
    empty_icon: bool = False,
    extra_unsealed_file: str | None = None,
) -> Path:
    info_plist_bytes = plistlib.dumps(
        {
            "CFBundleIdentifier": BUNDLE_ID,
            "CFBundleExecutable": "CarrierSwitch",
            "CFBundleShortVersionString": "2.0.0",
            "CFBundleVersion": "11",
            "MinimumOSVersion": "17.0",
        },
        fmt=plistlib.FMT_XML,
    )
    assets: dict[str, bytes] = {
        "Assets.car": b"CAR-DATA-0123456789",
        "AppIcon60x60@2x.png": b"" if empty_icon else b"\x89PNG\r\n\x1a\nICON60",
        "AppIcon76x76@2x~ipad.png": b"\x89PNG\r\n\x1a\nICON76",
        "en.lproj/Localizable.strings": b'"ok" = "OK";\n',
    }
    files2 = {
        name: {"hash2": hashlib.sha256(content).digest()} for name, content in assets.items()
    }
    code_resources_bytes = plistlib.dumps(
        {
            "files": {},
            "files2": files2,
            "rules": {},
            "rules2": {
                "^Info\\.plist$": {"omit": True, "weight": 20.0},
                "^PkgInfo$": {"omit": True, "weight": 20.0},
            },
        },
        fmt=plistlib.FMT_XML,
    )

    arm64_slice = _build_signed_macho(
        info_plist_bytes=info_plist_bytes,
        code_resources_bytes=code_resources_bytes,
        xml_entitlements=entitlements,
        der_payload=der_payload,
        cputype=verify_ipa.CPU_TYPE_ARM64,
        cd_flags=cd_flags,
        exec_seg_flags=exec_seg_flags,
        cd_identifier=cd_identifier,
        flip_code_byte=flip_code_byte,
    )
    if fat:
        x86_slice = _build_signed_macho(
            info_plist_bytes=info_plist_bytes,
            code_resources_bytes=code_resources_bytes,
            xml_entitlements=entitlements,
            der_payload=der_payload,
            cputype=0x01000007,  # CPU_TYPE_X86_64
            cd_flags=cd_flags,
            exec_seg_flags=exec_seg_flags,
            cd_identifier=cd_identifier,
            flip_code_byte=flip_code_byte,
        )
        executable_bytes = _wrap_fat_macho(
            [(verify_ipa.CPU_TYPE_ARM64, arm64_slice), (0x01000007, x86_slice)]
        )
    else:
        executable_bytes = arm64_slice

    written_info = info_plist_bytes + b" " if tamper_info_plist_after_sign else info_plist_bytes
    written_cr = (
        code_resources_bytes + b" " if tamper_code_resources_after_sign else code_resources_bytes
    )
    if tamper_asset_after_cr:
        assets["Assets.car"] = b"TAMPERED-CAR-DATA!!"

    with zipfile.ZipFile(dest, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("Payload/CarrierSwitch.app/Info.plist", written_info)
        zf.writestr("Payload/CarrierSwitch.app/PkgInfo", b"APPL????")
        zf.writestr("Payload/CarrierSwitch.app/CarrierSwitch", executable_bytes)
        zf.writestr("Payload/CarrierSwitch.app/_CodeSignature/CodeResources", written_cr)
        for name, content in assets.items():
            zf.writestr(f"Payload/CarrierSwitch.app/{name}", content)
        if extra_unsealed_file is not None:
            zf.writestr(f"Payload/CarrierSwitch.app/{extra_unsealed_file}", b"unsealed")
    return dest


STANDARD_ENTITLEMENTS = {"com.apple.security.application-groups": [APP_GROUP]}
HOTDOG_ENTITLEMENTS: dict[str, Any] = {}
TROLLSTORE_ENTITLEMENTS = {
    "application-identifier": TROLLSTORE_APP_ID,
    "com.apple.developer.team-identifier": TROLLSTORE_TEAM,
    "com.apple.private.security.no-sandbox": True,
    "platform-application": True,
}


class VerifyIpaTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="test-verify-ipa-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def _assert_rejects(
        self,
        filename: str,
        pattern: str,
        *,
        variant: str = "standard",
        entitlements: dict[str, Any] = STANDARD_ENTITLEMENTS,
        app_group: str | None = APP_GROUP,
        trollstore_app_id: str | None = None,
        **fixture_kwargs: Any,
    ) -> None:
        archive = _write_fixture_ipa(
            self.tmp / filename,
            entitlements=entitlements,
            **fixture_kwargs,
        )
        with self.assertRaisesRegex(verify_ipa.VerificationError, pattern):
            verify_ipa.verify_ipa(
                archive,
                variant=variant,
                bundle_id=BUNDLE_ID,
                app_group=app_group,
                trollstore_app_id=trollstore_app_id,
            )

    def test_valid_standard_ipa(self) -> None:
        ipa = _write_fixture_ipa(self.tmp / "standard.ipa", entitlements=STANDARD_ENTITLEMENTS)
        der = verify_ipa.verify_ipa(
            ipa, variant="standard", bundle_id=BUNDLE_ID, app_group=APP_GROUP
        )
        self.assertEqual(der, encode_core_entitlements_der(STANDARD_ENTITLEMENTS))

    def test_valid_hotdog_ipa(self) -> None:
        ipa = _write_fixture_ipa(self.tmp / "hotdog.ipa", entitlements=HOTDOG_ENTITLEMENTS)
        der = verify_ipa.verify_ipa(ipa, variant="hotdog", bundle_id=BUNDLE_ID)
        self.assertEqual(der, bytes.fromhex("7005020101b000"))

    def test_valid_trollstore_tipa(self) -> None:
        tipa = _write_fixture_ipa(
            self.tmp / "trollstore.tipa", entitlements=TROLLSTORE_ENTITLEMENTS
        )
        der = verify_ipa.verify_ipa(
            tipa,
            variant="trollstore",
            bundle_id=BUNDLE_ID,
            trollstore_app_id=TROLLSTORE_APP_ID,
        )
        self.assertEqual(der, encode_core_entitlements_der(TROLLSTORE_ENTITLEMENTS))

    def test_valid_fat_universal_macho(self) -> None:
        ipa = _write_fixture_ipa(
            self.tmp / "fat.ipa", entitlements=STANDARD_ENTITLEMENTS, fat=True
        )
        der = verify_ipa.verify_ipa(
            ipa, variant="standard", bundle_id=BUNDLE_ID, app_group=APP_GROUP
        )
        self.assertEqual(der, encode_core_entitlements_der(STANDARD_ENTITLEMENTS))

    def test_rejects_code_page_byte_flip(self) -> None:
        self._assert_rejects(
            "flipped.ipa", "Code page 0.*SHA-256 mismatch", flip_code_byte=True
        )

    def test_rejects_tampered_info_plist(self) -> None:
        self._assert_rejects(
            "bad-info.ipa", "special slot -1", tamper_info_plist_after_sign=True
        )

    def test_rejects_tampered_code_resources(self) -> None:
        self._assert_rejects(
            "bad-cr.ipa", "special slot -3", tamper_code_resources_after_sign=True
        )

    def test_rejects_mismatched_code_resources_asset_hash(self) -> None:
        self._assert_rejects(
            "bad-asset.ipa",
            "CodeResources files2 SHA-256 mismatch.*Assets.car",
            tamper_asset_after_cr=True,
        )

    def test_rejects_empty_required_icon(self) -> None:
        self._assert_rejects(
            "empty-icon.ipa",
            "Required asset is empty.*AppIcon60x60@2x.png",
            empty_icon=True,
        )

    def test_rejects_unsealed_extra_file(self) -> None:
        self._assert_rejects(
            "unsealed.ipa",
            "Unsealed file in app bundle.*injected.txt",
            extra_unsealed_file="injected.txt",
        )

    def test_rejects_standard_entitlements_as_hotdog_variant(self) -> None:
        self._assert_rejects(
            "std-as-hd.ipa",
            "hotdog variant must have empty",
            variant="hotdog",
            app_group=None,
        )

    def test_rejects_standard_variant_with_no_sandbox(self) -> None:
        bad_std = {
            "com.apple.security.application-groups": [APP_GROUP],
            "com.apple.private.security.no-sandbox": True,
        }
        self._assert_rejects(
            "std-nosandbox.ipa",
            "must NOT contain com.apple.private.security.no-sandbox",
            entitlements=bad_std,
        )

    def test_rejects_trollstore_wrong_app_id(self) -> None:
        self._assert_rejects(
            "ts-wrong-id.tipa",
            "application-identifier",
            variant="trollstore",
            entitlements=TROLLSTORE_ENTITLEMENTS,
            app_group=None,
            trollstore_app_id="WRONGTEAM0.com.fdkevin.carrierswitch",
        )

    def test_rejects_xml_vs_der_entitlements_mismatch(self) -> None:
        self._assert_rejects(
            "der-mismatch.ipa",
            "DER entitlements do not match XML entitlements",
            der_payload=encode_core_entitlements_der(HOTDOG_ENTITLEMENTS),
        )

    def test_rejects_non_canonical_der_key_ordering(self) -> None:
        unsorted = {
            "platform-application": True,
            "application-identifier": TROLLSTORE_APP_ID,
            "com.apple.developer.team-identifier": TROLLSTORE_TEAM,
            "com.apple.private.security.no-sandbox": True,
        }
        self._assert_rejects(
            "unsorted-der.tipa",
            "Non-canonical DER entitlement key order",
            variant="trollstore",
            entitlements=TROLLSTORE_ENTITLEMENTS,
            app_group=None,
            trollstore_app_id=TROLLSTORE_APP_ID,
            der_payload=encode_core_entitlements_der(unsorted, sort_keys=False),
        )

    def test_rejects_non_canonical_der_boolean(self) -> None:
        self._assert_rejects(
            "bad-bool.tipa",
            "Non-canonical DER BOOLEAN",
            variant="trollstore",
            entitlements=TROLLSTORE_ENTITLEMENTS,
            app_group=None,
            trollstore_app_id=TROLLSTORE_APP_ID,
            der_payload=encode_core_entitlements_der(TROLLSTORE_ENTITLEMENTS, bool_true_byte=0x01),
        )

    def test_rejects_missing_adhoc_flag(self) -> None:
        self._assert_rejects("no-adhoc.ipa", "missing CS_ADHOC", cd_flags=0)

    def test_rejects_missing_main_binary_exec_seg_flag(self) -> None:
        self._assert_rejects("no-main-bin.ipa", "CS_EXECSEG_MAIN_BINARY", exec_seg_flags=0)

    def test_rejects_wrong_code_directory_identifier(self) -> None:
        self._assert_rejects(
            "wrong-ident.ipa", "CodeDirectory identifier", cd_identifier="com.example.other"
        )

    def test_cli_exit_codes_for_valid_and_tampered_archives(self) -> None:
        good_ipa = _write_fixture_ipa(self.tmp / "cli-good.ipa", entitlements=STANDARD_ENTITLEMENTS)
        bad_ipa = _write_fixture_ipa(
            self.tmp / "cli-bad.ipa", entitlements=STANDARD_ENTITLEMENTS, flip_code_byte=True
        )
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            good_rc = verify_ipa.main(
                [
                    "--variant",
                    "standard",
                    "--bundle-id",
                    BUNDLE_ID,
                    "--app-group",
                    APP_GROUP,
                    str(good_ipa),
                ]
            )
            bad_rc = verify_ipa.main(
                [
                    "--variant",
                    "standard",
                    "--bundle-id",
                    BUNDLE_ID,
                    "--app-group",
                    APP_GROUP,
                    str(bad_ipa),
                ]
            )
        self.assertEqual(good_rc, 0)
        self.assertEqual(bad_rc, 1)


if __name__ == "__main__":
    unittest.main()
