#!/bin/zsh
#  Developed by P. Molfese, National Institutes of Health (NIH).
#
#  This software is a "work of the United States Government" prepared by a federal
#  employee as part of official duties. As such, it is not subject to copyright
#  protection within the United States (17 U.S.C. § 105). International copyrights
#  may apply.

set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build/module-cache
cp BIDSwiz/Modalities/MRI/Resources/heudiconv.py.template BIDSwiz/Modalities/MRI/Resources/bids-mri-*.json BIDSwiz/Modalities/MRI/Resources/defacer-*.nii.gz .build/
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache -import-objc-header BIDSwiz/Shared/BIDSwiz-Bridging-Header.h \
  BIDSwiz/Shared/**/*.swift BIDSwiz/Modalities/**/*.swift \
  BIDSwizTests/Fixtures/*.swift tests/NativeEngineTests.swift tests/BOLDTimingTests.swift tests/DiffusionGradientTests.swift tests/FieldmapLinkTests.swift tests/GREFieldmapTests.swift \
  -lz -o .build/native-engine-tests
.build/native-engine-tests

# Run the window-based regression check in a logged-in macOS session.
if [[ ${1:-} == --ui ]]; then
  app_sources=(BIDSwiz/**/*.swift)
  xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -module-cache-path .build/module-cache \
    -import-objc-header BIDSwiz/Shared/BIDSwiz-Bridging-Header.h \
    ${app_sources:#BIDSwiz/App/MyApp.swift} BIDSwizTests/Fixtures/{ReviewFixture,ImageFixture}.swift tests/ReviewNavigationTests.swift tests/CacheLifecycleTests.swift \
    -lz -o .build/review-navigation-tests
  .build/review-navigation-tests --cache-lifecycle
  .build/review-navigation-tests
fi
