from pathlib import Path
import json

root = Path(__file__).resolve().parent.parent
project = (root / "ios/project.yml").read_text()
gradle = (root / "android/app/build.gradle.kts").read_text()
assert 'iOS: "17.0"' in project
assert "minSdk = 26" in gradle
assert 'MARKETING_VERSION: "0.2.0"' in project and '"0.2.0"' in gradle
assert "DnevnikWidgets:" not in project
assert "EEKR_APP_GROUP" not in project and "NSSupportsLiveActivities" not in project
assert "io.github.kyant0:backdrop:1.0.0" in gradle
for folder in [root / "ios/Sources", root / "android/app/src/main/java"]:
    for path in folder.rglob("*"):
        if path.suffix not in [".swift", ".kt"]:
            continue
        source = path.read_text()
        assert "users/me/context" not in source, path
        if path.suffix == ".swift":
            assert "import WidgetKit" not in source and "import ActivityKit" not in source, path
for path in (root / "shared/fixtures").glob("*.json"):
    json.loads(path.read_text())
print("Platform contracts and JSON fixtures passed")
