#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/tests .build/module-cache
xcrun swiftc -swift-version 5 -O -module-cache-path .build/module-cache Sources/Detector.swift Tests/DetectorTests.swift -o .build/tests/DetectorTests
xcrun swiftc -swift-version 5 -O -module-cache-path .build/module-cache Sources/Detector.swift Tests/ShortWordsTests.swift -o .build/tests/ShortWordsTests
.build/tests/ShortWordsTests
.build/tests/DetectorTests
xcrun swiftc -swift-version 5 -O -module-cache-path .build/module-cache Sources/InterfaceLanguage.swift Tests/InterfaceTests.swift -o .build/tests/InterfaceTests
.build/tests/InterfaceTests
xcrun swiftc -swift-version 5 -O -module-cache-path .build/module-cache Sources/GlassActionStyle.swift Tests/GlassActionTests.swift -o .build/tests/GlassActionTests
.build/tests/GlassActionTests
xcrun swiftc -swift-version 5 -O -module-cache-path .build/module-cache Sources/InterfaceLanguage.swift Sources/SwitchSound.swift Tests/SoundTests.swift -o .build/tests/SoundTests
.build/tests/SoundTests
xcrun swiftc -swift-version 5 -O -module-cache-path .build/module-cache Sources/FieldCompatibility.swift Tests/FieldCompatibilityTests.swift -o .build/tests/FieldCompatibilityTests
.build/tests/FieldCompatibilityTests
python3 Tests/BrowserFixtureTests.py
