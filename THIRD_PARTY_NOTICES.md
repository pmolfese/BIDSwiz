# Third-party notices

BIDSwiz's original code carries the NIH government-work notice in [LICENSE](LICENSE). That notice does not replace the licenses of incorporated or adapted third-party material.

## External converter

The user selects an external dcm2niix executable. It is not redistributed in this app bundle and retains its own license: https://github.com/rordenlab/dcm2niix/blob/master/license.txt.

## BIDS filename schema

The bundled MRI filename tables are extracted from the [BIDS 1.10.0 schema](https://bids-specification.readthedocs.io/en/v1.10.0/schema.json) and [BIDS 1.11.2 schema](https://bids-specification.readthedocs.io/en/v1.11.2/schema.json), copyright BIDS Contributors, licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The extraction selects raw MRI NIfTI file rules, entity order and display names, and abbreviates entity keys.

## afni_swift NIfTI reader

BIDSwiz adapts NIfTI-1 dimension, voxel decoding, indexing and scaling logic from P. Molfese’s afni_swift AFNIKit. The adaptation carries the NIH government-work notice in LICENSE.

## Defacer

The Swift implementation adapts geometry, sampling, pattern search and local Pearson matching from P. Molfese’s afni_swift AFNIKit. It specializes them for the nine-parameter [AFNI refacer workflow](https://afni.nimh.nih.gov/pub/dist/doc/htmldoc/tutorials/refacer/refacer_run.html). The algorithm is an independent approximation. AFNI and AFNIKit are not required at runtime.

The reference data come from the AFNI distribution (NIMH, NIH), with credit to Paul A. Taylor and the AFNI team. See [AFNI licensing and attribution](https://github.com/afni/afni/blob/master/LICENSE.txt). The extractor samples frames 1 and 2 of `MNI152_2009_template_SSW.nii.gz` at 2 mm and builds a 1 mm binary mask from the filled shell in `afni_refacer_shell_sym_2.1.nii.gz` using the coverage correction in `adjunct_refacer_make_master_addendum2` v1.1. The resources omit AFNI header extensions.

[ICBM 152 Nonlinear Asymmetrical template version 2009c](https://www.templateflow.org/templates/MNI152NLin2009cAsym/) by Fonov V, Evans AC, Botteron K, Almli CR, McKinstry RC and Collins DL. See [Fonov et al., 2011](https://doi.org/10.1016/j.neuroimage.2010.07.033).

Copyright (C) 1993–2004 Louis Collins, McConnell Brain Imaging Centre, Montreal Neurological Institute, McGill University. The [MNI license](https://www.templateflow.org/templates/MNI152NLin2009cAsym/) allows use, copying, modification and distribution without charge for any purpose with the copyright notice retained. The template comes without warranty.
