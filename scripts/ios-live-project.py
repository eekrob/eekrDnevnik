"""Generate the Live Activities application project from the extension-free base."""
from pathlib import Path

root = Path(__file__).resolve().parent.parent
base = (root / "ios/project.yml").read_text()
def replace_once(old, new):
    global base
    assert base.count(old) == 1, old
    base = base.replace(old, new, 1)

replace_once("        PROVISIONING_PROFILE_SPECIFIER: $(EEKR_APP_PROFILE)",
             "        PROVISIONING_PROFILE_SPECIFIER: $(EEKR_APP_PROFILE)\n        SWIFT_ACTIVE_COMPILATION_CONDITIONS: $(inherited) EEKR_LIVE_ACTIVITIES")
replace_once("      - path: Sources/Intents",
             "      - path: Sources/Intents\n      - path: Sources/Live")
replace_once("      - sdk: libsqlite3.tbd",
             "      - target: DnevnikLive\n      - sdk: libsqlite3.tbd")
replace_once("        UILaunchScreen: {}",
             "        UILaunchScreen: {}\n        NSSupportsLiveActivities: YES")
base += """  DnevnikLive:
    type: app-extension
    platform: iOS
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: $(EEKR_IOS_BUNDLE_ID).live
        APPLICATION_EXTENSION_API_ONLY: YES
        SKIP_INSTALL: YES
    sources:
      - path: Sources/LiveWidget
      - path: Sources/Live/StudyActivity.swift
      - path: ../assets/fonts
        buildPhase: resources
    info:
      path: GeneratedLive-Info.plist
      properties:
        CFBundleDisplayName: eekrDnevnik Live
        CFBundleDevelopmentRegion: ru
        CFBundleShortVersionString: $(MARKETING_VERSION)
        CFBundleVersion: $(CURRENT_PROJECT_VERSION)
        UIAppFonts: [Unbounded.ttf, Inter.ttf, JetBrainsMono.ttf]
        NSExtension:
          NSExtensionPointIdentifier: com.apple.widgetkit-extension
"""
(root / "ios/project-live.yml").write_text(base)
