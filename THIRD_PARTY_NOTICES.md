# Third-party notices

BIDSwiz's original code carries the NIH government-work notice in [LICENSE](LICENSE). That notice does not replace the licenses of incorporated or adapted third-party material.

## dicom-rs 0.10.0 — selected parsing logic adapted to Swift

Affected file: `BIDSwiz/DICOMHeaderReader.swift`. Copyright (c) 2016 Eduardo Pinho. The upstream offers MIT OR Apache-2.0; this adaptation uses the MIT option. The complete notice is retained in `BIDSwiz/Resources/Licenses/dicom-rs-MIT.txt` and distributed with the app. Original BIDSwiz contributions retain their NIH notice; adapted portions retain upstream attribution and MIT terms.

Source: https://github.com/Enet4/dicom-rs/tree/2941c54cae434dd63a54d0a5546b3b0df42e9f6c
Archive SHA-256: `fea4ac2b36905ed81dfc843d9a5e260843b70b92943b39c768985791803deb68`.

Adapted routines and concepts:

- `encoding/src/decode/{explicit_le,explicit_be,implicit_le}.rs`: tag, VR and element/item length decoding.
- `parser/src/dataset/lazy_read.rs`: defined/undefined sequence and item boundaries, lazy skipping of unneeded values.
- `transfer-syntax-registry/src/deflate.rs`: streaming raw DEFLATE adapter; the Swift implementation calls macOS system zlib instead of Rust's flate2.

This is a selected-header adaptation, not a complete port of dicom-rs. It retains only public top-level MRI headers and does not decode image pixels, implement DICOM networking, or write DICOM files. Unknown explicit VRs are rejected instead of recovered as UN. Selected string encodings use Foundation/CoreFoundation; unsupported character sets require review. Defined-length unselected items can be skipped without materializing an object tree. Limits are 64 nested sequences, two million parsed elements, 64 KiB per selected value, and 512 MiB of traversed/inflated header data.

No Rust compiler or Rust library is needed to build or run BIDSwiz. AFNI/CTN, libdicom, uthash, and GDCM were evaluated but are not incorporated in the final reader.

## libarchive 3.8.4

Statically linked for ZIP and tar/gzip extraction through `BIDSwiz/Native/BIDSwizNative.cpp`. No libarchive source is copied into the application's original source files. The dependency is fetched and built by `scripts/prepare-native.sh`.

Source: https://github.com/libarchive/libarchive/releases/tag/v3.8.4
Archive SHA-256: `c7b847b57feacf5e182f4d14dd6cae545ac6843d55cb725f58e107cdf1c9ad73`.

Its BSD and per-file notices are retained in `BIDSwiz/Resources/Licenses/libarchive-COPYING.txt` and `libarchive-source-notices.txt`, and accompany the app. The build uses macOS system zlib and iconv. The bridge enables only ZIP, tar, and gzip readers.

## External converter and optional reference tests

The user selects an external dcm2niix executable. It is not redistributed in this app bundle and retains its own license: https://github.com/rordenlab/dcm2niix/blob/master/license.txt.

The historical Python backend under `tests/reference_backend.py` and optional fixture scripts use separately installed pydicom (MIT). Neither Python nor pydicom is included in or invoked by the native application. GDCM was evaluated but is not used or distributed in this build.
