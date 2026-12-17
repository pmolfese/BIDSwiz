# Third-party notices

BIDSwiz's original code carries the NIH government-work notice in [LICENSE](LICENSE). That notice does not replace the licenses of incorporated or adapted third-party material.

## External converter

The user selects an external dcm2niix executable. It is not redistributed in this app bundle and retains its own license: https://github.com/rordenlab/dcm2niix/blob/master/license.txt.

## BIDS filename schema

The bundled MRI filename tables are extracted from the [BIDS 1.10.0 schema](https://bids-specification.readthedocs.io/en/v1.10.0/schema.json) and [BIDS 1.11.2 schema](https://bids-specification.readthedocs.io/en/v1.11.2/schema.json), copyright BIDS Contributors, licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The extraction selects raw MRI NIfTI file rules, entity order and display names, and abbreviates entity keys.

## afni_swift NIfTI reader

BIDSwiz adapts NIfTI-1 dimension, voxel decoding, indexing and scaling logic from P. Molfese’s afni_swift AFNIKit. The adaptation carries the NIH government-work notice in LICENSE.
