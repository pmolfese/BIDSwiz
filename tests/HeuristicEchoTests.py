"""Exercise a generated rest-BOLD + reverse-blip heuristic with portable sidecars."""
# Developed by P. Molfese, National Institutes of Health (NIH).
# A work of the US Government (17 U.S.C. § 105). International copyrights may apply.

import json
from pathlib import Path
import runpy
import sys
import tempfile
from types import ModuleType

# The integration with dcmread is exercised by running HeuDiConv on DICOMs.
# This fixture starts at the converted sidecars and needs only Python's stdlib.
pydicom = ModuleType("pydicom")
pydicom.dcmread = None
sys.modules["pydicom"] = pydicom
h = runpy.run_path(sys.argv[1])
plan = h["PLAN"]
assert len(plan["rules"]) == 2
assert all(set(rule["criteria"]) == {"SeriesDescription"} and
           [v["when"] for v in rule["variants"]] == [{}] for rule in plan["rules"])

with tempfile.TemporaryDirectory() as temp:
    stage = Path(temp)
    for folder, source, echoes in [("1", True, (1, 2, 3)), ("2", False, (1, 2, 3)), ("3", False, (1, 3))]:
        directory = stage / folder
        directory.mkdir()
        (directory / "complete.json").write_text(json.dumps(["study", folder]))
        for number in echoes:
            # Echo 3 was absent from the two-echo reference protocol.
            stem = directory / f"scan_echo-{number}_image"
            meta = dict(Modality="MR", SeriesDescription="rest BOLD" + (" rev blip" if source else ""),
                        ProtocolName="another visit", EchoTime=number / 100, RepetitionTime=2,
                        TotalReadoutTime=0.03, PhaseEncodingDirection="j-" if source else "j")
            if folder != "3":
                meta["EchoNumber"] = number
            stem.with_suffix(".nii.gz").touch()
            stem.with_suffix(".json").write_text(json.dumps(meta))

    def linked():
        rows = h["select_images"](stage)
        h["assign_names"](rows, "sub-001_ses-02")
        h["associate"](rows, "02")
        return rows

    rows = linked()
    sources = [r for r in rows if r["datatype"] == "fmap"]
    targets = {f'bids::{r["path"]}.nii.gz': r for r in rows if r["datatype"] == "func"}
    assert len(rows) == 8 and len(sources) == 3 and len(targets) == 5
    for source in sources:
        meta = source["meta"]
        intended = meta["IntendedFor"]
        assert len(intended) == (1 if source["echo"] == "2" else 2)
        for uri in intended:
            target = targets[uri]
            assert source["echo"] == target["echo"] and "run-0" in uri
            assert meta["B0FieldIdentifier"] == target["meta"]["B0FieldSource"]
            assert meta["B0FieldIdentifier"][0].endswith("_ses-02")

    plan["matchBlipEchoes"] = False
    assert all(set(r["meta"]["IntendedFor"]) == set(targets) for r in linked() if r["datatype"] == "fmap")
    plan["autoBlips"] = False
    assert all("B0FieldIdentifier" not in r["meta"] and "B0FieldSource" not in r["meta"] for r in linked())
    # Changing the actual match field excludes just that scan.
    path = stage / "3/scan_echo-3_image.json"
    meta = json.loads(path.read_text())
    meta["SeriesDescription"] = "unrelated"
    path.write_text(json.dumps(meta))
    assert len(linked()) == 7


    # A lone surviving echo has no number in either the filename or the sidecar.
    # Its reference TE still identifies echo 2. An unknown TE cannot be guessed.
    directory = stage / "4"
    directory.mkdir()
    (directory / "complete.json").write_text(json.dumps(["study", "4"]))
    (directory / "image.nii.gz").touch()
    path = directory / "image.json"
    meta.update(SeriesDescription="rest BOLD", EchoTime=0.02)
    path.write_text(json.dumps(meta))
    lone = next(r for r in linked() if r["family"] == "study/4")
    assert lone["echo"] == "2"
    meta["EchoTime"] = 0.035
    path.write_text(json.dumps(meta))
    try:
        linked()
    except ValueError as error:
        assert "unambiguously" in str(error)
    else:
        raise AssertionError("Ambiguous partial echo set was renamed")
