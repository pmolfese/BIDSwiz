#  Developed by P. Molfese, National Institutes of Health (NIH).
#
#  This software is a "work of the United States Government" prepared by a federal
#  employee as part of official duties. As such, it is not subject to copyright
#  protection within the United States (17 U.S.C. § 105). International copyrights
#  may apply.

"""Local BIDSwiz engine. JSON request on stdin; one JSON response on stdout.

Header inspection never invokes dcm2niix or reads pixel arrays. Conversion uses
private staging and publishes only after every included series succeeds.
"""
from __future__ import annotations

import copy
import fnmatch
import json
import os
from pathlib import Path, PurePosixPath
import re
import selectors
import signal
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import uuid
import warnings
import zipfile
from collections import Counter, defaultdict

sys.path.insert(0, str(Path(__file__).parent / "python"))
import pydicom

VERSION = 1
LABEL = re.compile(r"^[A-Za-z0-9]+$")
ENTITY_ORDER = ["task", "acq", "ce", "rec", "dir", "run", "echo", "part"]
SUFFIXES = {"anat": {"T1w", "T2w", "T2starw", "FLAIR", "PDw"},
            "func": {"bold", "sbref"}, "dwi": {"dwi", "sbref"},
            "fmap": {"epi", "phasediff", "phase1", "phase2", "magnitude1", "magnitude2", "magnitude", "fieldmap"}}
FIELDS = ["ProtocolName", "SeriesDescription", "ImageType", "Modality", "Manufacturer",
          "SequenceName", "ScanningSequence", "SequenceVariant", "MRAcquisitionType",
          "EchoTime", "RepetitionTime", "FlipAngle", "EchoNumbers", "SeriesNumber",
          "Rows", "Columns", "InPlanePhaseEncodingDirection"]


class ProgressReporter:
    """Atomic latest-state snapshots, throttled so large imports do not flood UI."""
    def __init__(self, request):
        self.path = request.get("progressPath")
        self.last_time, self.last_stage = 0, None

    def __call__(self, stage, detail, completed=None, total=None, force=False, **extra):
        if not self.path:
            return
        now = time.monotonic()
        if not force and stage == self.last_stage and now - self.last_time < 0.12:
            return
        self.last_time, self.last_stage = now, stage
        data = {"stage": stage, "detail": detail, **extra}
        if completed is not None: data["completed"] = completed
        if total is not None: data["total"] = total
        path = Path(self.path)
        temporary = path.with_suffix(".pending")
        temporary.write_text(json.dumps(data))
        os.replace(temporary, path)


def guess_assignment(series):
    """Suggest a role, never approve a scan or infer physical PE metadata."""
    protocol = series["headers"].get("ProtocolName", "")
    description = series["headers"].get("SeriesDescription", series["name"])
    raw = protocol + " " + description
    text = re.sub(r"[^a-z0-9*]+", " ", raw.casefold())
    entities, notes = {}, []
    directions = re.findall(r"\b(ap|pa|lr|rl|si|is)\b", text)
    if len(set(directions)) == 1:
        entities["dir"] = directions[0].upper()
        notes.append("dir is a filename label only; PhaseEncodingDirection must come from verified metadata.")
    datatype, suffix, evidence = None, None, None
    explicit_fieldmap = re.search(r"\b(fmap|fieldmap|field map|field mapping|blip|blips|topup|pepolar)\b", text)
    reverse_epi = directions and re.search(r"\b(se epi|spin echo|ep2d se)\b", text)
    if explicit_fieldmap or reverse_epi:
        datatype = "fmap"
        if re.search(r"\b(phasediff|phase diff|phase difference)\b", text): suffix = "phasediff"
        elif re.search(r"\bphase[12]\b", text): suffix = re.search(r"\bphase[12]\b", text).group()
        elif re.search(r"\bmagnitude[12]?\b", text): suffix = re.search(r"\bmagnitude[12]?\b", text).group()
        elif reverse_epi or re.search(r"\b(blips?|topup|pepolar|epi)\b", text): suffix = "epi"
        else:
            suffix = ""
            notes.append("Choose the fieldmap subtype; a generic fieldmap/GRE label does not distinguish phase, magnitude, or a direct field map.")
        evidence = "Fieldmap, blip, TOPUP, or spin-echo EPI naming"
        notes.append("Review source/target associations and required fieldmap metadata.")
    elif re.search(r"\b(dwi|dti|diff|diffusion)\b|(?:^|\s)(?:dwi|dti)[0-9]", text):
        datatype, suffix, evidence = "dwi", "sbref" if "sbref" in text else "dwi", "DWI / DTI / diffusion naming"
        if re.search(r"\b(adc|fa|trace|tracew|tensor)\b", text) or "DERIVED" in series["headers"].get("ImageType", ""):
            return {"summary": "Derived diffusion image — review for exclusion", "reason": "Diffusion naming with derived-image evidence; this is not assumed to be raw DWI.", "notes": ["Inspect the image type and exclude vendor-derived maps from the raw BIDS dataset as appropriate."], "recommendedAction": "exclude"}
    elif re.search(r"\b(bold|fmri|rest|resting|t2star|t2starw|t2\*)\b|\bt2\*(?:\s|$)|\bt2 star\b", text):
        datatype, suffix, evidence = "func", "sbref" if "sbref" in text else "bold", "BOLD / fMRI / resting-state or T2* naming"
        task = re.search(r"\btask[ _-]+([A-Za-z0-9]+)", raw, re.I)
        if task: entities["task"] = task.group(1)
        elif re.search(r"\b(rest|resting)\b", text): entities["task"] = "rest"
        else: notes.append("Set a task label before including this functional scan.")
        if re.search(r"t2star|t2\*|t2 star", text): notes.append("T2* contrast alone does not establish fMRI. Confirm BOLD, or choose anatomical T2starw manually.")
    elif re.search(r"\bflair\b", text):
        datatype, suffix, evidence = "anat", "FLAIR", "FLAIR naming"
    elif re.search(r"\bt2w?\b|\bt2 weighted\b", text):
        datatype, suffix, evidence = "anat", "T2w", "T2 / T2w naming"
    elif re.search(r"mprage|spgr|\bt1w?\b|\bt1 weighted\b", text):
        datatype, suffix, evidence = "anat", "T1w", "MPRAGE / SPGR / T1 / T1w naming"
    if not datatype:
        return None
    return {"summary": datatype + "/" + (suffix or "choose subtype"),
            "reason": evidence + f" in ProtocolName or SeriesDescription: {raw.strip()}",
            "notes": notes, "output": {"datatype": datatype, "suffix": suffix, "entities": entities}}


def blank_config():
    return {"schemaVersion": VERSION, "name": "Untitled protocol", "defaultOutputDirectory": "", "rules": [], "associationRules": []}


def scalar(value):
    if isinstance(value, (list, tuple, pydicom.multival.MultiValue)):
        return "\\".join(str(v) for v in value)
    return str(value)


def unpack(archive, destination, budget):
    """Extract regular files only, reject links, traversal and oversized archives."""
    destination.mkdir(parents=True)

    def safe_path(name, size):
        path = PurePosixPath(name.replace("\\", "/"))
        if path.is_absolute() or ".." in path.parts or ":" in name:
            raise ValueError("Unsafe archive member path")
        budget[0] += size
        budget[1] += 1
        if budget[0] > 100 * 1024**3 or budget[1] > 300000:
            raise ValueError("Archive exceeds the 100 GiB / 300,000 entry import limit")
        return destination.joinpath(*path.parts)

    if zipfile.is_zipfile(archive):
        with zipfile.ZipFile(archive) as z:
            for member in z.infolist():
                out = safe_path(member.filename, member.file_size)
                if stat.S_ISLNK(member.external_attr >> 16):
                    raise ValueError("Archive contains a symbolic link")
                if member.is_dir():
                    continue
                out.parent.mkdir(parents=True, exist_ok=True)
                with z.open(member) as src, out.open("xb") as dst:
                    shutil.copyfileobj(src, dst)
    else:
        with tarfile.open(archive, "r:*") as t:
            for member in t:
                out = safe_path(member.name, member.size)
                if member.isdir():
                    continue
                if not member.isfile():
                    raise ValueError("Archive contains a link or special file")
                out.parent.mkdir(parents=True, exist_ok=True)
                with t.extractfile(member) as src, out.open("xb") as dst:
                    shutil.copyfileobj(src, dst)


def index(request):
    progress = ProgressReporter(request)
    progress("Discovering files", "Finding files in the selected inputs…")
    cache = Path(request["cacheDirectory"])
    cache.mkdir(parents=True, exist_ok=True)
    roots, notices, budget = [], [], [0, 0]
    for item in request["paths"]:
        path = Path(item).expanduser().resolve()
        if not path.exists():
            raise ValueError(f"Input no longer exists: {path.name}")
        if path.is_file() and path.name.lower().endswith((".zip", ".tgz", ".tar.gz", ".tar")):
            progress("Extracting archive", path.name)
            dest = cache / str(uuid.uuid4())
            try:
                unpack(path, dest, budget)
            except Exception:
                shutil.rmtree(dest, ignore_errors=True)
                raise
            roots.append(dest)
        else:
            roots.append(path)
    groups, studies, seen, skipped, duplicates = {}, {}, set(), 0, 0
    files = []
    for root in roots:
        candidates = root.rglob("*") if root.is_dir() else [root]
        for path in candidates:
            if path.is_symlink() or not path.is_file() or path.name.startswith(".") or "__MACOSX" in path.parts:
                continue
            files.append(path)
            progress("Discovering files", f"Found {len(files):,} files so far…")
    progress("Reading DICOM headers", f"0 of {len(files):,} files · 0 MR series", 0, len(files), force=True)
    for file_index, path in enumerate(files):
        try:
            try:
                with warnings.catch_warnings(record=True) as captured:
                    warnings.simplefilter("always")
                    try:
                        ds = pydicom.dcmread(path, stop_before_pixels=True)
                    except pydicom.errors.InvalidDicomError:
                        ds = pydicom.dcmread(path, stop_before_pixels=True, force=True)
                    uid, study, sop = (str(getattr(ds, tag, "")) for tag in ("SeriesInstanceUID", "StudyInstanceUID", "SOPInstanceUID"))
                    if not uid or not study or not sop or str(getattr(ds, "Modality", "")) != "MR":
                        skipped += 1
                        continue
                    if sop in seen:
                        duplicates += 1
                        continue
                    seen.add(sop)
                    key = study + "/" + uid
                    if key not in groups:
                        groups[key] = {"id": key, "studyID": study, "number": str(getattr(ds, "SeriesNumber", "?")),
                                       "name": str(getattr(ds, "SeriesDescription", getattr(ds, "ProtocolName", "Unnamed series"))),
                                       "headers": {f: scalar(getattr(ds, f)) for f in FIELDS if hasattr(ds, f)},
                                       "files": [], "warnings": [], "decision": "rule", "reason": "",
                                       "_temporal": [], "_mosaic": [], "_frames": 0, "_enhanced": False}
                    series = groups[key]
                    info = path.stat()
                    series["files"].append({"path": str(path), "size": info.st_size, "modifiedNS": info.st_mtime_ns, "sopUID": sop})
                    temporal = getattr(ds, "TemporalPositionIdentifier", None)
                    series["_temporal"].append(str(temporal) if temporal is not None else None)
                    series["_mosaic"].append("MOSAIC" in scalar(getattr(ds, "ImageType", "")))
                    series["_frames"] += int(getattr(ds, "NumberOfFrames", 1))
                    series["_enhanced"] |= int(getattr(ds, "NumberOfFrames", 1)) > 1
                    if captured:
                        series["warnings"] = ["DICOM reader reported header warnings; inspect this acquisition before including it."]
                    for field in FIELDS:
                        if field in {"EchoNumbers", "SeriesNumber"}:
                            continue
                        value = scalar(getattr(ds, field, ""))
                        if value != series["headers"].get(field, ""):
                            warning = f"{field} varies within this series; header matching requires review."
                            if warning not in series["warnings"]:
                                series["warnings"].append(warning)
                    studies.setdefault(study, {"id": study, "date": str(getattr(ds, "StudyDate", "")),
                                              "description": str(getattr(ds, "StudyDescription", "Study")),
                                              "patientID": str(getattr(ds, "PatientID", "")),
                                              "participant": "", "session": "01", "confirmed": False})
            except Exception as exc:
                skipped += 1
                if len(notices) < 10:
                    notices.append(f"Could not read {path.name}: {type(exc).__name__}")
        finally:
            progress("Reading DICOM headers", f"{file_index + 1:,} of {len(files):,} files · {len(groups):,} MR series", file_index + 1, len(files), force=file_index + 1 == len(files))
    for series in groups.values():
        temporal = series.pop("_temporal")
        mosaic = series.pop("_mosaic")
        enhanced = series.pop("_enhanced")
        series["frameCount"] = series.pop("_frames")
        series["volumeEvidence"] = "Unknown: file and frame counts do not establish the number of volumes."
        if all(mosaic) and not enhanced:
            series["volumeCount"] = len(series["files"])
            series["volumeEvidence"] = "Estimate: one Siemens MOSAIC DICOM instance per volume."
        elif all(temporal) and not enhanced:
            series["volumeCount"] = len(set(temporal))
            series["volumeEvidence"] = "Estimate: distinct DICOM TemporalPositionIdentifier values; slice completeness is not established."
        suggestion = guess_assignment(series)
        if suggestion:
            series["suggestion"] = suggestion
    ordered = sorted(groups.values(), key=lambda s: (s["studyID"], int(s["number"]) if s["number"].isdigit() else 0, s["id"]))
    notices.append(f"Indexed {len(ordered)} MR series. Skipped {skipped} non-MR/unreadable files; ignored {duplicates} duplicate SOP instances.")
    if not ordered:
        notices.append("No MR DICOM series found. This version accepts MR DICOM, not NIfTI or DICOMDIR-only exports.")
    workspace = {"series": ordered, "studies": list(studies.values()), "associations": [], "notices": notices, "outputDirectory": request.get("outputDirectory", "")}
    suggest(workspace)
    return {"workspace": workspace}


def suggest(workspace):
    output = Path(workspace.get("outputDirectory") or "/nonexistent-bidswiz-output").expanduser()
    used = {p.name[4:] for p in output.glob("sub-*") if p.is_dir()}
    used.update(s["participant"] for s in workspace["studies"] if s.get("participant") and s.get("confirmed"))
    next_id = 1
    for study in workspace["studies"]:
        if study.get("confirmed"):
            continue
        while f"{next_id:03}" in used:
            next_id += 1
        study["participant"] = f"{next_id:03}"
        study["session"] = "01"
        used.add(study["participant"])
        next_id += 1


def condition_matches(condition, series):
    actual = series["headers"].get(condition["field"])
    if actual is None:
        return False
    expected = condition["value"]
    if not condition.get("caseSensitive", False):
        actual, expected = actual.casefold(), expected.casefold()
    operation = condition["operation"]
    if operation == "equals":
        return actual == expected
    if operation == "glob":
        return fnmatch.fnmatchcase(actual, expected)
    if operation == "contains":
        return expected in actual
    raise ValueError(f"Unsupported match operation: {operation}")


def review_step(code, title, instruction, target, action, blocking=True):
    return {"id": code, "title": title, "instruction": instruction, "target": target, "action": action, "blocking": blocking}


def mapping_problems(output):
    problems = []
    datatype, suffix = output.get("datatype", ""), output.get("suffix", "")
    entities = output.get("entities", {})
    if suffix not in SUFFIXES.get(datatype, set()):
        field = "datatype" if datatype not in SUFFIXES else "suffix"
        problems.append(review_step("mapping-type", "Choose a supported datatype and suffix.", "Choose the scan type and suffix in the assignment, then apply the rule. For a generic fieldmap, select its actual subtype.", field, "Choose " + ("scan type" if field == "datatype" else "suffix")))
    for key, value in entities.items():
        if key not in ENTITY_ORDER or not LABEL.fullmatch(value):
            instruction = f"Remove the unsupported {key} entity, then apply the assignment." if key not in ENTITY_ORDER else f"Edit {key} to use only letters and numbers, without spaces, underscores, or hyphens. Then apply the assignment."
            problems.append(review_step("entity-" + key, f"Invalid entity {key}: labels must be alphanumeric.", instruction, key, "Edit " + key))
        elif key in {"run", "echo"} and (not value.isdigit() or int(value) < 1):
            problems.append(review_step("entity-" + key, f"{key} must be a positive integer.", f"Enter 1, 2, or another positive integer for {key}, then apply the assignment.", key, "Edit " + key))
        elif key == "part" and value not in {"mag", "phase", "real", "imag"}:
            problems.append(review_step("entity-part", "part must be mag, phase, real, or imag.", "Use mag, phase, real, or imag for part, then apply the assignment.", "part", "Edit part"))
    if datatype == "func" and not entities.get("task"):
        problems.append(review_step("missing-task", "Functional scans require a task label.", "Enter a task label such as rest or nback in the task field, then click Apply rule. Include records your decision but cannot supply this label.", "task", "Enter task label"))
    return problems


def mapping_errors(output):
    return [p["title"] for p in mapping_problems(output)]


def review_steps(record, series, config):
    if record["status"] == "Excluded":
        return []
    steps = []
    if len(record["matchedRuleIDs"]) > 1:
        names = [r["name"] for r in config["rules"] if r["id"] in record["matchedRuleIDs"]]
        steps.append(review_step("conflicting-rules", "More than one rule matches this series.", "Edit the header criteria so exactly one rule matches. Matching rules: " + ", ".join(names) + ". Include does not resolve a rule conflict.", "rules", "Review matching rules"))
    elif not record.get("output"):
        blocked = [r for r in config["rules"] if r.get("blockedReasons") and r.get("conditions") and all(condition_matches(c, series) for c in r["conditions"])]
        if blocked:
            steps.append(review_step("blocked-rule", "An imported rule needs repair.", "Open Configuration Settings, edit the disabled rule, repair its unsupported settings, and acknowledge the migration notes. A disabled rule cannot assign this series.", "rules", "Repair imported rules"))
        else:
            steps.append(review_step("missing-rule", "This series does not have a BIDS assignment yet.", "Complete the proposed rule below and click Apply rule. Include marks this acquisition for conversion; applying a rule supplies its BIDS name.", "next", "Complete assignment"))
    if record.get("output"):
        steps.extend(mapping_problems(record["output"]))
    if any("collid" in issue or "collision" in issue for issue in record["issues"]):
        steps.append(review_step("run-collision", "Two included series have the same output name.", "Give this series a unique run number using its assignment override. Changing a shared rule's run label can leave matching scans with the same name.", "override:run", "Set this series’ run"))
    rule = next((r for r in config["rules"] if r["id"] == record.get("ruleID")), None)
    if rule and rule.get("minimumVolumes") is not None and (series.get("volumeCount") is None or series["volumeCount"] < rule["minimumVolumes"]):
        title = next((i for i in record["issues"] if i.startswith(("Volume count", "Below configured"))), "Check this series against the protocol's volume minimum.")
        acknowledged = series["decision"] == "include"
        steps.append(review_step("volume-evidence", title, "You have acknowledged this evidence with Include. It does not establish completeness." if acknowledged else "Inspect the header evidence. If this acquisition is suitable, click Include; otherwise click Exclude. If the protocol minimum is wrong, edit Minimum volumes and apply the rule.", "evidence", "Inspect header evidence", not acknowledged))
    if series.get("warnings"):
        acknowledged = series["decision"] == "include"
        steps.append(review_step("header-warning", "The DICOM headers need inspection.", "\n".join(series["warnings"]) + ("\nAcknowledged with Include." if acknowledged else "\nInspect the header evidence, then Include if suitable or Exclude this acquisition."), "evidence", "Inspect header evidence", not acknowledged))
    return steps


def relative_stem(study, output):
    base = "sub-" + study["participant"]
    folder = Path(base)
    if study.get("session"):
        session = "ses-" + study["session"]
        folder /= session
        base += "_" + session
    for entity in ENTITY_ORDER:
        value = output.get("entities", {}).get(entity)
        if value:
            base += f"_{entity}-{value}"
    return str(folder / output["datatype"] / (base + "_" + output["suffix"]))


def assess(workspace, config):
    studies = {s["id"]: s for s in workspace["studies"]}
    records = []
    for series in workspace["series"]:
        rules = [r for r in config["rules"] if not r.get("blockedReasons") and r.get("conditions") and all(condition_matches(c, series) for c in r["conditions"])]
        record = {"id": series["id"], "status": "Needs review", "issues": [], "matchedRuleIDs": [r["id"] for r in rules], "preview": ""}
        if len(rules) == 1:
            rule = rules[0]
            record["ruleID"] = rule["id"]
            record["ruleName"] = rule["name"]
            record["output"] = series.get("override") or rule["output"]
            if rule["action"] == "exclude":
                record["status"] = "Excluded"
            else:
                record["status"] = "Included"
                minimum = rule.get("minimumVolumes")
                if minimum is not None:
                    count = series.get("volumeCount")
                    if count is None or count < minimum:
                        record["issues"].append(f"Volume count unknown; rule expects ≥ {minimum}." if count is None else f"Below configured minimum: {count} estimated volumes; rule expects ≥ {minimum}.")
                        record["status"] = "Needs review"
                if series.get("warnings"):
                    record["issues"].extend(series["warnings"])
                    record["status"] = "Needs review"
        else:
            record["issues"].append("Multiple rules match. Narrow their header criteria." if rules else "No usable rule matches. Create or repair a mapping rule.")
        if series.get("override"):
            record["output"] = series["override"]
        if series["decision"] == "exclude":
            record["status"] = "Excluded"
        elif series["decision"] == "include":
            record["status"] = "Included" if record.get("output") and len(rules) <= 1 else "Needs review"
        if record["status"] != "Excluded" and record.get("output"):
            errors = mapping_errors(record["output"])
            record["issues"].extend(errors)
            if errors:
                record["status"] = "Needs review"
        study = studies[series["studyID"]]
        if record.get("output") and not mapping_errors(record["output"]) and LABEL.fullmatch(study["participant"] or "") and (not study["session"] or LABEL.fullmatch(study["session"])):
            record["preview"] = relative_stem(study, record["output"]) + ".nii.gz"
        records.append(record)
    # Allocate runs only among included acquisitions sharing the same assignment.
    duplicates = defaultdict(list)
    for record in records:
        if record["status"] == "Included":
            duplicates[record["preview"]].append(record)
    for matches in duplicates.values():
        if len(matches) < 2:
            continue
        for ordinal, record in enumerate(matches, 1):
            if record["output"]["entities"].get("run"):
                record["status"] = "Needs review"
                record["issues"].append("Explicit run labels collide; assign unique run labels.")
            else:
                record["output"] = copy.deepcopy(record["output"])
                record["output"]["entities"]["run"] = str(ordinal)
                series = next(s for s in workspace["series"] if s["id"] == record["id"])
                record["preview"] = relative_stem(studies[series["studyID"]], record["output"]) + ".nii.gz"
    counts = Counter(r["preview"] for r in records if r["status"] == "Included")
    for record in records:
        if record["status"] == "Included" and counts[record["preview"]] > 1:
            record["status"] = "Needs review"
            record["issues"].append("Output path collision after run allocation.")
        series = next(s for s in workspace["series"] if s["id"] == record["id"])
        record["reviewSteps"] = review_steps(record, series, config)
    return records


def import_config(data):
    if data.get("schemaVersion") == VERSION and isinstance(data.get("rules"), list):
        config = copy.deepcopy(data)
        allowed = {"schemaVersion", "name", "defaultOutputDirectory", "rules", "associationRules"}
        if set(config) - allowed:
            raise ValueError("Unrecognized configuration properties: " + ", ".join(sorted(set(config) - allowed)))
        config.setdefault("name", "Imported protocol")
        config.setdefault("defaultOutputDirectory", "")
        config.setdefault("associationRules", [])
        ids = set()
        for rule in config["rules"]:
            if not rule.get("id") or rule["id"] in ids:
                raise ValueError("Every mapping rule must have a unique nonempty id.")
            ids.add(rule["id"])
            rule.setdefault("sidecarOverrides", {})
            rule.setdefault("blockedReasons", [])
            if rule.get("action") not in {"include", "exclude"} or not rule.get("conditions"):
                raise ValueError("Every rule needs an include/exclude action and header conditions.")
            for condition in rule["conditions"]:
                if condition.get("field") not in FIELDS or condition.get("operation") not in {"equals", "contains", "glob"} or not isinstance(condition.get("value"), str):
                    raise ValueError("Unsupported rule criterion; see README for supported header fields and operators.")
                condition.setdefault("caseSensitive", False)
            if not isinstance(rule.get("sidecarOverrides"), dict):
                raise ValueError("sidecarOverrides must be a JSON object.")
            rule.setdefault("name", rule["id"])
            rule.setdefault("output", {"datatype": "anat", "suffix": "T1w", "entities": {}})
            rule["output"].setdefault("entities", {})
        return config, []
    if "descriptions" not in data:
        raise ValueError("Expected a BIDSwiz v1 configuration or a dcm2bids JSON with descriptions. Earlier design examples are not executable configurations.")
    config, messages = blank_config(), []
    config["name"] = "Imported dcm2bids protocol"
    recognized = {"SeriesDescription", "ProtocolName", "Modality", "Manufacturer", "SequenceName", "MRAcquisitionType"}
    top_unsupported = set(data) - {"descriptions", "case_sensitive", "search_method"}
    for index, description in enumerate(data["descriptions"]):
        blocked = [f"Top-level option requires manual migration: {key}" for key in sorted(top_unsupported)]
        rule = {"id": str(uuid.uuid4()), "name": str(description.get("id", f"Imported rule {index + 1}")), "conditions": [], "action": "include",
                "output": {"datatype": description.get("datatype", ""), "suffix": description.get("suffix", ""), "entities": {}}, "sidecarOverrides": {}, "blockedReasons": blocked}
        if data.get("search_method", "fnmatch") != "fnmatch":
            blocked.append("Only fnmatch criteria can be migrated; rewrite regular expressions.")
        for field, value in description.get("criteria", {}).items():
            if field in recognized and isinstance(value, str):
                rule["conditions"].append({"field": field, "operation": "glob", "value": value, "caseSensitive": data.get("case_sensitive", True)})
            else:
                blocked.append(f"Rewrite criterion {field} against DICOM headers; sidecar values/units may differ.")
        custom = description.get("custom_entities", "")
        if isinstance(custom, list):
            custom = "_".join(custom)
        if isinstance(custom, str):
            for token in filter(None, custom.split("_")):
                key, sep, value = token.partition("-")
                if sep:
                    rule["output"]["entities"][key] = value
                else:
                    blocked.append(f"Entity requires manual migration: {token}")
        else:
            blocked.append("Unsupported custom_entities format")
        for key, value in description.get("sidecar_changes", {}).items():
            if key in {"IntendedFor", "B0FieldIdentifier", "B0FieldSource"}:
                blocked.append(f"Recreate {key} in Associations before enabling this rule.")
            else:
                rule["sidecarOverrides"][key] = value
        for key in set(description) - {"id", "datatype", "suffix", "criteria", "custom_entities", "sidecar_changes"}:
            blocked.append(f"Unsupported description option: {key}")
        if not rule["conditions"]:
            blocked.append("Add at least one supported DICOM header criterion.")
        config["rules"].append(rule)
        messages.extend(f"{rule['name']}: {item}" for item in blocked)
    messages.insert(0, "Imported dcm2bids mappings. Matching now uses DICOM headers, not dcm2niix sidecars; review every rule.")
    return config, messages


def resolved_associations(workspace, config, records):
    groups = list(workspace["associations"])
    # Saved recipes match rules again within each study; excluded targets are omitted.
    for recipe in config.get("associationRules", []):
        for study in workspace["studies"]:
            ids = {s["id"] for s in workspace["series"] if s["studyID"] == study["id"]}
            sources = [r["id"] for r in records if r["id"] in ids and r.get("ruleID") in recipe["sourceRuleIDs"] and r["status"] == "Included"]
            targets = [r["id"] for r in records if r["id"] in ids and r.get("ruleID") in recipe["targetRuleIDs"] and r["status"] == "Included"]
            if not targets:
                continue
            for rule_id in recipe["sourceRuleIDs"]:
                count = sum(1 for r in records if r["id"] in sources and r.get("ruleID") == rule_id)
                if count != 1:
                    raise ValueError("Saved association needs exactly one included source per source rule in each study. Resolve missing/repeated sources in Associations.")
            groups.append({"id": recipe["id"] + study["id"], "name": recipe["name"], "sourceIDs": sources, "targetIDs": targets})
    return groups


def preflight(workspace, config, records):
    included = {r["id"] for r in records if r["status"] == "Included"}
    if any(r["status"] == "Needs review" for r in records):
        raise ValueError("Resolve or exclude every series marked Needs review before conversion.")
    if not included:
        raise ValueError("No included series to convert.")
    active_studies = {s["studyID"] for s in workspace["series"] if s["id"] in included}
    labels = []
    for study in workspace["studies"]:
        if study["id"] not in active_studies:
            continue
        if not study["confirmed"] or not LABEL.fullmatch(study["participant"]) or (study["session"] and not LABEL.fullmatch(study["session"])):
            raise ValueError("Confirm valid participant/session labels for each included study in Output.")
        labels.append((study["participant"], study["session"]))
    if len(labels) != len(set(labels)):
        raise ValueError("Two imported studies have the same participant/session assignment.")
    output = Path(workspace["outputDirectory"]).expanduser()
    if not workspace["outputDirectory"] or not output.is_dir():
        raise ValueError("Choose an existing output directory.")
    for series in workspace["series"]:
        for item in series["files"]:
            source = Path(item["path"]).resolve()
            if output.resolve() == source.parent or output.resolve() in source.parents:
                raise ValueError("Choose an output directory separate from the DICOM input tree.")
    for record in records:
        if record["id"] in included:
            stem = record["preview"].removesuffix(".nii.gz")
            if any((output / (stem + ext)).exists() for ext in (".nii", ".nii.gz", ".json", ".bval", ".bvec")):
                raise ValueError(f"Output already exists: {stem}. Choose a new participant/session/run; nothing will be overwritten.")
    groups = resolved_associations(workspace, config, records)
    by_id = {s["id"]: s for s in workspace["series"]}
    for group in groups:
        if not group["sourceIDs"] or not group["targetIDs"]:
            raise ValueError("An association needs source and target scans.")
        if any(s not in included for s in group["sourceIDs"]):
            raise ValueError("An association source is excluded or missing. Repair or remove the association.")
        group["targetIDs"] = [s for s in group["targetIDs"] if s in included]
        ids = group["sourceIDs"] + group["targetIDs"]
        if len({by_id[s]["studyID"] for s in ids}) > 1:
            raise ValueError("Association sources and targets must belong to the same study in this version.")
    return output, groups


def converter_progress(line):
    # dcm2niix --progress y reports normalized fractions; support Slicer XML too.
    match = re.search(r"(?:Progress:\s*|<filter-progress>\s*)([0-9]+(?:\.[0-9]+)?)", line)
    return max(0.0, min(1.0, float(match.group(1)))) if match else None


def run_converter(arguments, on_progress, timeout=3600):
    """Drain output incrementally; a quiet/compressing process remains indeterminate."""
    process = subprocess.Popen(arguments, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
    chunks, pending = [], b""
    started = time.monotonic()
    try:
        with selectors.DefaultSelector() as selector:
            selector.register(process.stdout, selectors.EVENT_READ)
            while selector.get_map():
                if time.monotonic() - started > timeout:
                    raise TimeoutError("dcm2niix exceeded the one-hour per-series time limit.")
                for key, _ in selector.select(timeout=0.2):
                    chunk = os.read(key.fileobj.fileno(), 65536)
                    if not chunk:
                        selector.unregister(key.fileobj)
                        continue
                    chunks.append(chunk)
                    pending += chunk.replace(b"\r", b"\n")
                    while b"\n" in pending:
                        line, pending = pending.split(b"\n", 1)
                        fraction = converter_progress(line.decode("utf-8", errors="replace"))
                        if fraction is not None: on_progress(fraction)
            if pending:
                fraction = converter_progress(pending.decode("utf-8", errors="replace"))
                if fraction is not None: on_progress(fraction)
        process.wait(timeout=max(1, timeout - (time.monotonic() - started)))
    except BaseException:
        try: os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError: pass
        process.wait()
        raise
    finally:
        process.stdout.close()
    return subprocess.CompletedProcess(arguments, process.returncode, b"".join(chunks).decode("utf-8", errors="replace"), "")


def convert(request):
    progress = ProgressReporter(request)
    progress("Checking conversion plan", "Checking decisions, associations, and output conflicts…")
    workspace, config = request["workspace"], request["config"]
    records = assess(workspace, config)
    output, groups = preflight(workspace, config, records)
    executable = Path(request["dcm2niixPath"]).expanduser()
    if not executable.is_file() or not os.access(executable, os.X_OK):
        raise ValueError("Locate an executable dcm2niix in Settings.")
    series_by_id = {s["id"]: s for s in workspace["series"]}
    rules = {r["id"]: r for r in config["rules"]}
    artifacts, metadata, logs = {}, {}, []
    included_records = [r for r in records if r["status"] == "Included"]
    total_series = len(included_records)
    # Staging lives on the destination filesystem, allowing atomic exclusive links.
    with tempfile.TemporaryDirectory(prefix=".bidswiz-staging-", dir=output) as tmp:
        stage = Path(tmp)
        publish = stage / "publish"
        publish.mkdir()
        for ordinal, record in enumerate(included_records):
            series = series_by_id[record["id"]]
            context = f"Series {ordinal + 1} of {total_series} · {series['number']} {series['name']}"
            progress("Preparing series", context, ordinal, total_series, force=True)
            source_dir, result_dir = stage / f"input-{ordinal}", stage / f"result-{ordinal}"
            source_dir.mkdir()
            result_dir.mkdir()
            for n, item in enumerate(series["files"]):
                path = Path(item["path"])
                info = path.stat()
                if info.st_size != item["size"] or info.st_mtime_ns != item["modifiedNS"]:
                    raise ValueError(f"Input changed since import: {path.name}. Reimport before converting.")
                shutil.copyfile(path, source_dir / f"{n:08}.dcm")
                progress("Preparing series", context + f" · copying {n + 1}/{len(series['files'])} DICOM files", ordinal, total_series)
            progress("Converting with dcm2niix", context, ordinal, total_series, force=True)
            def update_converter(fraction):
                progress("Converting with dcm2niix", context, ordinal, total_series, converterFraction=fraction, force=fraction in (0, 1))
            result = run_converter([str(executable), "--progress", "y", "-b", "y", "-ba", "y", "-z", "y", "-f", "converted", "-o", str(result_dir), str(source_dir)], update_converter)
            progress("Checking converted files", context, ordinal, total_series, force=True)
            logs.append(f"Series {series['number']}:\n{result.stdout}\n{result.stderr}")
            nifti = list(result_dir.glob("*.nii.gz")) + list(result_dir.glob("*.nii"))
            if result.returncode or len(nifti) != 1:
                raise ValueError(f"Series {series['number']} produced {len(nifti)} NIfTI outputs (exit {result.returncode}). This first version requires one output per series; split multi-echo/complex acquisitions before importing. No converted files were published.\n" + result.stdout[-5000:] + result.stderr[-2000:])
            image = nifti[0]
            extension = ".nii.gz" if image.name.endswith(".nii.gz") else ".nii"
            converted_stem = image.name.removesuffix(extension)
            json_path = result_dir / (converted_stem + ".json")
            if not json_path.exists():
                raise ValueError("dcm2niix did not produce a JSON sidecar; no files were published.")
            meta = json.loads(json_path.read_text())
            meta.update(rules.get(record.get("ruleID"), {}).get("sidecarOverrides", {}))
            # References are generated from reviewed associations, never copied blindly.
            for key in ("B0FieldIdentifier", "B0FieldSource", "IntendedFor"):
                meta.pop(key, None)
            assignment = record["output"]
            if assignment["datatype"] == "func":
                meta["TaskName"] = assignment["entities"]["task"]
                if assignment["suffix"] == "bold" and not (meta.get("RepetitionTime") or meta.get("VolumeTiming")):
                    raise ValueError("BOLD sidecar lacks RepetitionTime or VolumeTiming.")
            if assignment["datatype"] == "fmap":
                required = {"epi": ["PhaseEncodingDirection", "TotalReadoutTime"], "phasediff": ["EchoTime1", "EchoTime2"], "phase1": ["EchoTime"], "phase2": ["EchoTime"], "fieldmap": ["Units"]}.get(assignment["suffix"], [])
                missing = [key for key in required if key not in meta]
                if missing:
                    raise ValueError("Fieldmap sidecar is missing " + ", ".join(missing) + ". Supply verified metadata in the saved rule's sidecarOverrides, then retry.")
            relative = record["preview"].removesuffix(".nii.gz")
            destination = publish / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(image, str(destination) + extension)
            for ext in (".bval", ".bvec"):
                gradient = result_dir / (converted_stem + ext)
                if assignment["datatype"] == "dwi" and assignment["suffix"] == "dwi":
                    if not gradient.exists():
                        raise ValueError(f"DWI series {series['number']} is missing {ext} gradients.")
                    shutil.copyfile(gradient, str(destination) + ext)
            artifacts[record["id"]] = relative + extension
            metadata[record["id"]] = (Path(str(destination) + ".json"), meta)
            progress("Series converted", context, ordinal + 1, total_series, force=True)
        progress("Writing associations", "Finalizing sidecars and conversion report…", total_series, total_series)
        for group in groups:
            if not group["targetIDs"]:
                continue
            identifier = "b0" + uuid.uuid5(uuid.NAMESPACE_URL, group["id"]).hex[:16]
            for sid in group["sourceIDs"]:
                meta = metadata[sid][1]
                meta.setdefault("B0FieldIdentifier", []).append(identifier)
                meta.setdefault("IntendedFor", []).extend("bids::" + artifacts[t] for t in group["targetIDs"])
            for tid in group["targetIDs"]:
                metadata[tid][1].setdefault("B0FieldSource", []).append(identifier)
        for path, meta in metadata.values():
            path.write_text(json.dumps(meta, indent=2) + "\n")
        if not (output / "dataset_description.json").exists():
            (publish / "dataset_description.json").write_text(json.dumps({"Name": config["name"], "BIDSVersion": "1.11.2", "DatasetType": "raw"}, indent=2) + "\n")
        run_id = uuid.uuid4().hex
        report = publish / "code" / "bidswiz" / f"conversion-{run_id}.json"
        report.parent.mkdir(parents=True)
        report.write_text(json.dumps({"application": "BIDSwiz 0.1", "configuration": config, "outputs": list(artifacts.values()), "excludedSeriesCount": sum(r["status"] == "Excluded" for r in records), "validator": "Not run", "dcm2niixLog": logs}, indent=2) + "\n")
        created = []
        try:
            progress("Saving BIDS files", "Publishing checked files without overwriting existing output…", total_series, total_series)
            for path in publish.rglob("*"):
                if not path.is_file():
                    continue
                destination = output / path.relative_to(publish)
                destination.parent.mkdir(parents=True, exist_ok=True)
                os.link(path, destination)  # fails if a destination appeared meanwhile
                created.append(destination)
        except Exception:
            for path in created:
                path.unlink(missing_ok=True)
            raise
    return {"message": f"Converted {len(artifacts)} series. Excluded series were not passed to dcm2niix. BIDS validator has not been run.", "files": list(artifacts.values()), "report": str(output / report.relative_to(publish))}


def main(request):
    command = request["command"]
    if command == "index":
        return index(request)
    if command == "assess":
        return {"assessments": assess(request["workspace"], request["config"])}
    if command == "suggest":
        suggest(request["workspace"])
        return {"workspace": request["workspace"]}
    if command == "importConfig":
        config, notices = import_config(request["data"])
        return {"config": config, "notices": notices}
    if command == "convert":
        return convert(request)
    raise ValueError("Unknown command")


if __name__ == "__main__":
    try:
        print(json.dumps(main(json.load(sys.stdin))))
    except Exception as error:
        print(json.dumps({"error": str(error)}))
        sys.exit(1)
