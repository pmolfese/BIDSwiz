#!/bin/zsh
#  Developed by P. Molfese, National Institutes of Health (NIH).
#
#  This software is a "work of the United States Government" prepared by a federal
#  employee as part of official duties. As such, it is not subject to copyright
#  protection within the United States (17 U.S.C. § 105). International copyrights
#  may apply.

set -euo pipefail
cd "${0:A:h:h}"
./scripts/prepare-native.sh
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache -import-objc-header BIDSwiz/Native/BIDSwiz-Bridging-Header.h \
  BIDSwiz/Models.swift BIDSwiz/ReviewGuidance.swift BIDSwiz/DICOMHeaderReader.swift BIDSwiz/Native*.swift \
  tests/NativeEngineTests.swift .build/ArchiveBridge.o .build/dependencies/archive-build/libarchive/libarchive.a \
  -lc++ -lz -liconv -o .build/native-engine-tests
.build/native-engine-tests
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache BIDSwiz/Models.swift BIDSwiz/ReviewGuidance.swift tests/ReviewGuidanceTests.swift -o .build/review-guidance-tests
.build/review-guidance-tests
