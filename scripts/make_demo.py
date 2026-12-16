#  Developed by P. Molfese, National Institutes of Health (NIH).
#
#  This software is a "work of the United States Government" prepared by a federal
#  employee as part of official duties. As such, it is not subject to copyright
#  protection within the United States (17 U.S.C. § 105). International copyrights
#  may apply.

"""Create synthetic DICOM images for exercising the UI, never clinical data."""
import json
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tests"))
from test_engine import dicom_series, engine, rule

root = Path(__file__).resolve().parents[1] / ".build/demo"
root.mkdir(parents=True, exist_ok=True)
study = dicom_series(root / "DICOM/anatomy")
dicom_series(root / "DICOM/localizer", "localizer", 2, study)
config = engine.blank_config()
config["name"] = "Synthetic MRI test"
config["rules"] = [rule("t1_mprage"), rule("localizer", action="exclude")]
(root / "BIDS").mkdir(exist_ok=True)
config["defaultOutputDirectory"] = str(root / "BIDS")
(root / "synthetic.bidswiz.json").write_text(json.dumps(config, indent=2) + "\n")
print(root)
