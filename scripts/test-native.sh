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
cp BIDSwiz/Resources/heudiconv.py.template BIDSwiz/Resources/bids-mri-*.json .build/
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache -import-objc-header BIDSwiz/Native/BIDSwiz-Bridging-Header.h \
  BIDSwiz/Models.swift BIDSwiz/ReviewGuidance.swift BIDSwiz/Native*.swift \
  tests/NativeEngineTests.swift \
  -lz -o .build/native-engine-tests
.build/native-engine-tests
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache BIDSwiz/Models.swift BIDSwiz/ReviewGuidance.swift tests/ReviewGuidanceTests.swift -o .build/review-guidance-tests
.build/review-guidance-tests

# Run the window-based regression check in a logged-in macOS session.
if [[ ${1:-} == --ui ]]; then
  app_sources=(BIDSwiz/*.swift)
  xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -module-cache-path .build/module-cache \
    -import-objc-header BIDSwiz/Native/BIDSwiz-Bridging-Header.h \
    ${app_sources:#BIDSwiz/MyApp.swift} tests/ReviewNavigationTests.swift tests/CacheLifecycleTests.swift \
    -lz -o .build/review-navigation-tests
  .build/review-navigation-tests --cache-lifecycle
  .build/review-navigation-tests
fi
