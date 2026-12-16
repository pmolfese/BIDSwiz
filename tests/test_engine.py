#  Developed by P. Molfese, National Institutes of Health (NIH).
#
#  This software is a "work of the United States Government" prepared by a federal
#  employee as part of official duties. As such, it is not subject to copyright
#  protection within the United States (17 U.S.C. § 105). International copyrights
#  may apply.

"""Real encoded DICOM fixtures plus conversion boundary/integration checks."""
import copy
import gzip
import importlib.util
import json
import os
from pathlib import Path
import shutil
import stat
import struct
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / ".build/python"))
from pydicom.dataset import FileDataset, FileMetaDataset
from pydicom.uid import ExplicitVRLittleEndian, MRImageStorage, generate_uid

spec = importlib.util.spec_from_file_location("backend", ROOT / "tests/reference_backend.py")
engine = importlib.util.module_from_spec(spec)
spec.loader.exec_module(engine)


def dicom_series(directory, protocol="t1_mprage", number=1, study=None, count=8):
    directory.mkdir(parents=True, exist_ok=True)
    study, uid = study or generate_uid(), generate_uid()
    for index in range(count):
        sop = generate_uid()
        meta = FileMetaDataset()
        meta.MediaStorageSOPClassUID = MRImageStorage
        meta.MediaStorageSOPInstanceUID = sop
        meta.TransferSyntaxUID = ExplicitVRLittleEndian
        meta.ImplementationClassUID = generate_uid()
        ds = FileDataset(str(directory / f"{index}.dcm"), {}, file_meta=meta, preamble=b"\0" * 128)
        ds.SOPClassUID, ds.SOPInstanceUID = MRImageStorage, sop
        ds.StudyInstanceUID, ds.SeriesInstanceUID = study, uid
        ds.PatientName, ds.PatientID = "SYNTHETIC^TEST", "SYNTHETIC"
        ds.Modality, ds.Manufacturer = "MR", "Siemens"
        ds.StudyDate, ds.StudyTime = "20260101", "120000"
        ds.SeriesDate, ds.SeriesTime = "20260101", f"1200{number:02}"
        ds.AcquisitionTime = ds.SeriesTime
        ds.ProtocolName, ds.SeriesDescription = protocol, protocol
        ds.SeriesNumber, ds.InstanceNumber = number, index + 1
        ds.AcquisitionNumber = 1
        ds.ImageType = ["ORIGINAL", "PRIMARY", "M", "ND"]
        ds.MRAcquisitionType, ds.ScanningSequence, ds.SequenceVariant = "3D", "GR", "SP"
        ds.Rows, ds.Columns = 16, 16
        ds.PixelSpacing, ds.SliceThickness, ds.SpacingBetweenSlices = [1, 1], 1, 1
        ds.ImageOrientationPatient, ds.ImagePositionPatient = [1, 0, 0, 0, 1, 0], [0, 0, index]
        ds.SliceLocation = index
        ds.RepetitionTime, ds.EchoTime, ds.FlipAngle = 2000, 3, 9
        ds.SamplesPerPixel, ds.PhotometricInterpretation = 1, "MONOCHROME2"
        ds.BitsAllocated, ds.BitsStored, ds.HighBit, ds.PixelRepresentation = 16, 16, 15, 0
        ds.PixelData = struct.pack("<256H", *[(n + index * 10) for n in range(256)])
        ds.save_as(directory / f"{index}.dcm", enforce_file_format=True)
    return study


def rule(protocol, suffix="T1w", datatype="anat", **extra):
    return {"id": protocol, "name": protocol,
            "conditions": [{"field": "ProtocolName", "operation": "equals", "value": protocol, "caseSensitive": True}],
            "action": "include", "output": {"datatype": datatype, "suffix": suffix, "entities": {}},
            "sidecarOverrides": {}, "blockedReasons": [], **extra}


class EngineTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.inputs, self.output = self.root / "input", self.root / "output"
        self.output.mkdir()
        study = dicom_series(self.inputs / "nested/anatomy")
        dicom_series(self.inputs / "nested/localizer", "localizer", 2, study)
        self.config = engine.blank_config()
        self.config["rules"] = [rule("t1_mprage"), rule("localizer", action="exclude")]
        self.workspace = engine.index({"paths": [str(self.inputs)], "cacheDirectory": str(self.root / "cache"), "outputDirectory": str(self.output)})["workspace"]
        self.workspace["studies"][0]["confirmed"] = True

    def tearDown(self):
        self.temporary.cleanup()

    def fake_converter(self, mode="normal"):
        executable = self.root / "converter"
        # A spy records exactly which staged DICOM protocols reached the process.
        script = f'''#!{sys.executable}
import sys, json
from pathlib import Path
sys.path.insert(0, {str(ROOT / ".build/python")!r})
import pydicom
args = sys.argv
source = Path(args[-1]); out = Path(args[args.index("-o") + 1])
names = [str(pydicom.dcmread(p, stop_before_pixels=True).ProtocolName) for p in source.iterdir()]
with open({str(self.root / "spy.jsonl")!r}, "a") as log: log.write(json.dumps(names) + "\\n")
number = 2 if {mode!r} == "multi" or ({mode!r} == "secondFails" and names[0] == "localizer") else 1
for index in range(number):
    name = "converted" + str(index)
    (out / (name + ".nii.gz")).write_bytes(b"mock-image")
    (out / (name + ".json")).write_text(json.dumps({{"RepetitionTime": 2.0, "PhaseEncodingDirection": "j", "TotalReadoutTime": 0.05}}))
'''
        executable.write_text(script)
        executable.chmod(0o755)
        return str(executable)

    def convert(self, executable):
        return engine.convert({"workspace": self.workspace, "config": self.config, "dcm2niixPath": executable})

    def test_header_index_grouping_unknown_volumes_and_duplicates(self):
        self.assertEqual(len(self.workspace["series"]), 2)
        self.assertEqual(len(self.workspace["studies"]), 1)
        self.assertEqual(len(self.workspace["series"][0]["files"]), 8)
        self.assertNotIn("volumeCount", self.workspace["series"][0])
        shutil.copyfile(self.inputs / "nested/anatomy/0.dcm", self.inputs / "duplicate.dcm")
        workspace = engine.index({"paths": [str(self.inputs)], "cacheDirectory": str(self.root / "cache")})["workspace"]
        self.assertEqual(sum(len(s["files"]) for s in workspace["series"]), 16)

    def test_rule_edit_keeps_decision_and_override_separate(self):
        series = self.workspace["series"][0]
        series["decision"] = "exclude"
        series["override"] = {"datatype": "anat", "suffix": "T2w", "entities": {"acq": "pilot"}}
        self.config["rules"][0]["minimumVolumes"] = 200
        result = engine.assess(self.workspace, self.config)[0]
        self.assertEqual(result["status"], "Excluded")
        self.assertEqual(result["output"]["suffix"], "T2w")
        self.assertEqual(self.config["rules"][0]["output"]["suffix"], "T1w")
        series["decision"] = "rule"
        self.assertEqual(engine.assess(self.workspace, self.config)[0]["status"], "Needs review")
        series["decision"] = "include"
        self.assertEqual(engine.assess(self.workspace, self.config)[0]["status"], "Included")

    def test_ambiguous_rules_block_even_manual_include(self):
        duplicate = copy.deepcopy(self.config["rules"][0]); duplicate["id"] = "different"
        self.config["rules"].append(duplicate)
        self.workspace["series"][0]["decision"] = "include"
        self.assertEqual(engine.assess(self.workspace, self.config)[0]["status"], "Needs review")

    def test_excluded_files_never_reach_converter_and_no_overwrite(self):
        executable = self.fake_converter()
        result = self.convert(executable)
        names = json.loads((self.root / "spy.jsonl").read_text().strip())
        self.assertEqual(set(names), {"t1_mprage"})
        destination = self.output / result["files"][0]
        before = destination.read_bytes()
        with self.assertRaisesRegex(ValueError, "already exists"):
            self.convert(executable)
        self.assertEqual(destination.read_bytes(), before)
        self.assertEqual(len((self.root / "spy.jsonl").read_text().splitlines()), 1)

    def test_multi_output_blocks_entire_batch_publication(self):
        self.config["rules"][1]["action"] = "include"
        self.config["rules"][1]["output"]["suffix"] = "T2w"
        with self.assertRaisesRegex(ValueError, "2 NIfTI outputs"):
            self.convert(self.fake_converter("secondFails"))
        self.assertEqual(list(self.output.iterdir()), [])

    def test_changed_inputs_block_conversion(self):
        path = self.inputs / "nested/anatomy/0.dcm"
        path.write_bytes(path.read_bytes() + b"changed")
        with self.assertRaisesRegex(ValueError, "changed since import"):
            self.convert(self.fake_converter())
        self.assertEqual(list(self.output.iterdir()), [])

    def test_b0_references_and_excluded_source(self):
        self.config["rules"][1]["action"] = "include"
        self.config["rules"][1]["output"] = {"datatype": "fmap", "suffix": "epi", "entities": {"dir": "AP"}}
        first, second = self.workspace["series"]
        self.workspace["associations"] = [{"id": "group", "name": "B0", "sourceIDs": [second["id"]], "targetIDs": [first["id"]]}]
        self.convert(self.fake_converter())
        source = json.loads(next(self.output.glob("sub-*/ses-*/fmap/*.json")).read_text())
        target = json.loads(next(self.output.glob("sub-*/ses-*/anat/*.json")).read_text())
        self.assertEqual(source["B0FieldIdentifier"], target["B0FieldSource"])
        self.assertTrue(source["IntendedFor"][0].startswith("bids::sub-001/ses-01/anat/"))
        shutil.rmtree(self.output); self.output.mkdir()
        second["decision"] = "exclude"
        with self.assertRaisesRegex(ValueError, "source is excluded"):
            self.convert(self.fake_converter())

    def test_import_dcm2bids_does_not_ignore_unsupported_units(self):
        config, notices = engine.import_config({"descriptions": [{"datatype": "func", "suffix": "bold", "custom_entities": "task-rest", "criteria": {"ProtocolName": "rest*", "EchoTime": 0.03}}]})
        self.assertTrue(config["rules"][0]["blockedReasons"])
        self.assertEqual(config["rules"][0]["output"]["entities"], {"task": "rest"})
        self.assertTrue(any("EchoTime" in text for text in notices))

    def test_archive_import_and_path_traversal(self):
        for extension in ("zip", "tgz"):
            archive = self.root / ("input." + extension)
            if extension == "zip":
                with zipfile.ZipFile(archive, "w") as z:
                    for path in self.inputs.rglob("*.dcm"): z.write(path, path.relative_to(self.inputs))
            else:
                with tarfile.open(archive, "w:gz") as t: t.add(self.inputs, arcname="scans")
            result = engine.index({"paths": [str(archive)], "cacheDirectory": str(self.root / "cache")})
            self.assertEqual(len(result["workspace"]["series"]), 2)
        bad = self.root / "bad.zip"
        with zipfile.ZipFile(bad, "w") as z: z.writestr("../escape.dcm", b"bad")
        with self.assertRaisesRegex(ValueError, "Unsafe archive"):
            engine.index({"paths": [str(bad)], "cacheDirectory": str(self.root / "cache")})
        self.assertFalse((self.root / "escape.dcm").exists())

    def test_suggestions_reserve_existing_and_batch_labels(self):
        (self.output / "sub-001").mkdir()
        second = copy.deepcopy(self.workspace["studies"][0]); second["id"] = "other"
        self.workspace["studies"].append(second)
        for study in self.workspace["studies"]: study["participant"] = ""; study["confirmed"] = False
        engine.suggest(self.workspace)
        self.assertEqual([s["participant"] for s in self.workspace["studies"]], ["002", "003"])
        engine.suggest(self.workspace)
        self.assertEqual([s["participant"] for s in self.workspace["studies"]], ["002", "003"])

    def test_saved_configuration_round_trip_and_duplicate_rule_ids(self):
        saved = json.loads(json.dumps(self.config))
        loaded, notices = engine.import_config(saved)
        self.assertEqual(engine.assess(self.workspace, loaded), engine.assess(self.workspace, self.config))
        self.assertEqual(notices, [])
        saved["rules"].append(copy.deepcopy(saved["rules"][0]))
        with self.assertRaisesRegex(ValueError, "unique nonempty id"):
            engine.import_config(saved)

    def test_mri_assignment_suggestions_require_review(self):
        expected = {
            "MPRAGE": ("anat", "T1w"), "T1": ("anat", "T1w"), "T1w": ("anat", "T1w"),
            "SPGR": ("anat", "T1w"), "T2": ("anat", "T2w"), "T2w": ("anat", "T2w"),
            "BOLD": ("func", "bold"), "fMRI": ("func", "bold"), "T2star": ("func", "bold"),
            "T2*": ("func", "bold"), "rest_BOLD": ("func", "bold"),
            "DWI": ("dwi", "dwi"), "DTI": ("dwi", "dwi"), "DWI_AP": ("dwi", "dwi"),
            "BOLD_PA": ("func", "bold"), "AP_blip": ("fmap", "epi"), "PA_blips": ("fmap", "epi"),
            "TOPUP_PA": ("fmap", "epi"), "ep2d_se_AP": ("fmap", "epi"),
            "GRE_field_mapping": ("fmap", ""), "fmap_phasediff": ("fmap", "phasediff"),
        }
        for name, assignment in expected.items():
            with self.subTest(name=name):
                suggestion = engine.guess_assignment({"name": name, "headers": {"ProtocolName": name}})
                self.assertEqual((suggestion["output"]["datatype"], suggestion["output"]["suffix"]), assignment)
                self.assertNotIn("PhaseEncodingDirection", suggestion["output"]["entities"])
        for name in ("AP", "PA", "unknown"):
            self.assertIsNone(engine.guess_assignment({"name": name, "headers": {"ProtocolName": name}}))
        rest = engine.guess_assignment({"name": "rest_bold", "headers": {}})
        self.assertEqual(rest["output"]["entities"]["task"], "rest")
        derived = engine.guess_assignment({"name": "DWI_ADC", "headers": {"ImageType": "DERIVED"}})
        self.assertNotIn("output", derived)
        self.assertEqual(derived["recommendedAction"], "exclude")
        # Suggestions are not decisions, even if they appear certain.
        self.assertEqual(engine.assess(self.workspace, engine.blank_config())[0]["status"], "Needs review")

    def test_import_progress_counts_files_and_series(self):
        path = self.root / "progress.json"
        engine.index({"paths": [str(self.inputs)], "cacheDirectory": str(self.root / "cache"), "progressPath": str(path)})
        progress = json.loads(path.read_text())
        self.assertEqual(progress["stage"], "Reading DICOM headers")
        self.assertEqual((progress["completed"], progress["total"]), (16, 16))
        self.assertIn("2 MR series", progress["detail"])

    def test_live_converter_progress_parser_and_stream(self):
        received = []
        script = "import time; print('Progress: 0.25', flush=True); time.sleep(0.1); print('<filter-progress>0.75</filter-progress>', flush=True); print('Progress: 1', flush=True)"
        result = engine.run_converter([sys.executable, "-c", script], received.append)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(received, [0.25, 0.75, 1.0])
        self.assertIsNone(engine.converter_progress("Convert 8 DICOM images"))
        self.assertEqual(engine.converter_progress("Progress: 1"), 1)

    def test_conversion_progress_counts_only_included_series(self):
        updates = []
        with patch.object(engine, "ProgressReporter", return_value=lambda *args, **kwargs: updates.append((args, kwargs))):
            self.convert(self.fake_converter())
        series_updates = [args for args, _ in updates if args[0] == "Series converted"]
        self.assertEqual(len(series_updates), 1)
        self.assertEqual(series_updates[0][2:4], (1, 1))
        self.assertIn("Series 1 of 1", series_updates[0][1])

    def test_review_instructions_identify_next_action(self):
        record = engine.assess(self.workspace, engine.blank_config())[0]
        step = record["reviewSteps"][0]
        self.assertEqual(step["target"], "next")
        self.assertIn("Apply rule", step["instruction"])
        self.config["rules"][0]["output"] = {"datatype": "func", "suffix": "bold", "entities": {}}
        self.workspace["series"][0]["decision"] = "include"
        record = engine.assess(self.workspace, self.config)[0]
        self.assertEqual(record["status"], "Needs review")
        self.assertEqual(record["reviewSteps"][0]["target"], "task")
        self.assertIn("rest or nback", record["reviewSteps"][0]["instruction"])
        self.config["rules"][0]["output"]["entities"]["task"] = "rest"
        self.config["rules"][0]["minimumVolumes"] = 200
        record = engine.assess(self.workspace, self.config)[0]
        self.assertEqual(record["status"], "Included")
        self.assertTrue(all(not step["blocking"] for step in record["reviewSteps"]))
        self.workspace["series"][0]["decision"] = "rule"
        self.assertTrue(engine.assess(self.workspace, self.config)[0]["reviewSteps"][0]["blocking"])

    def test_review_routes_conflicts_and_run_collisions(self):
        duplicate = copy.deepcopy(self.config["rules"][0]); duplicate["id"] = "duplicate"
        self.config["rules"].append(duplicate)
        record = engine.assess(self.workspace, self.config)[0]
        self.assertEqual(record["reviewSteps"][0]["target"], "rules")
        self.config["rules"].pop()
        self.config["rules"][1]["action"] = "include"
        for rule in self.config["rules"]: rule["output"]["entities"]["run"] = "1"
        for record in engine.assess(self.workspace, self.config):
            self.assertTrue(any(step["target"] == "override:run" for step in record["reviewSteps"]))

    @unittest.skipUnless(shutil.which("dcm2niix"), "dcm2niix is not installed")
    def test_actual_dcm2niix_nifti_and_json(self):
        result = self.convert(shutil.which("dcm2niix"))
        image = self.output / result["files"][0]
        with gzip.open(image, "rb") as stream: header = stream.read(348)
        self.assertEqual(struct.unpack("<i", header[:4])[0], 348)
        self.assertEqual(struct.unpack("<8h", header[40:56])[1:4], (16, 16, 8))
        sidecar = json.loads(Path(str(image).removesuffix(".nii.gz") + ".json").read_text())
        self.assertEqual(sidecar["Modality"], "MR")
        self.assertEqual(len(result["files"]), 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
