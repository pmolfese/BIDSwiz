#!/usr/bin/env python3
# Developed by P. Molfese, National Institutes of Health (NIH).
# This software is a work of the United States Government. See LICENSE.

"""Write BIDSwiz's offline filename tables from an official BIDS schema.json."""

import argparse
import json
import sys

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("schema", type=argparse.FileType(encoding="utf-8"))
schema = json.load(parser.parse_args().schema)

raw = schema["rules"]["files"]["raw"]
tables = {
    datatype: [rule for rule in raw[datatype].values() if ".nii" in rule["extensions"]]
    for datatype in ("anat", "func", "dwi", "fmap")
}
entities = schema["objects"]["entities"]
suffixes = schema["objects"]["suffixes"]
rules = [rule for group in tables.values() for rule in group]
keys = {key for rule in rules for key in rule["entities"]}
suffix_keys = {key for rule in rules for key in rule["suffixes"]}
output = {
    "bidsVersion": schema["bids_version"],
    "entityOrder": [entities[k]["name"] for k in schema["rules"]["entities"] if k in keys],
    "entityNames": {entities[k]["name"]: entities[k]["display_name"] for k in sorted(keys)},
    "rules": {
        datatype: [
            {"suffixes": r["suffixes"], "entities": {entities[k]["name"]: v for k, v in r["entities"].items()}}
            for r in group
        ]
        for datatype, group in tables.items()
    },
    "suffixNames": {k: suffixes[k]["display_name"] for k in sorted(suffix_keys)},
}
json.dump(output, sys.stdout, indent=2, ensure_ascii=False)
print()
