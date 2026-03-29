#!/usr/bin/env bash
# mobile/setup.sh — First-time setup for RemoteUnlock Android
#
# "flutter create --platforms=android ." generates android/local.properties,
# gradle-wrapper.jar and plugin registry wiring that cannot be hand-written.
# Without them Flutter's Gradle plugin errors with "deleted v1 embedding".
#
# Run ONCE before any flutter build/run command.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

echo "══════════════════════════════════════════════════════"
echo " RemoteUnlock Mobile — First-time setup"
echo "══════════════════════════════════════════════════════"

command -v flutter &>/dev/null || { echo "ERROR: flutter not found"; exit 1; }
echo "Flutter: $(flutter --version | head -1)"

# Save our files before flutter create touches them
TMP=$(mktemp -d)
cp -r lib/                                                 "$TMP/lib"
cp    pubspec.yaml                                         "$TMP/pubspec.yaml"
cp    android/app/src/main/AndroidManifest.xml             "$TMP/AndroidManifest.xml"
cp    android/app/src/main/kotlin/com/example/remoteunlock/MainActivity.kt "$TMP/MainActivity.kt"
cp    android/app/src/main/res/xml/network_security_config.xml "$TMP/network_security_config.xml"
cp    android/app/build.gradle                             "$TMP/app_build.gradle"
echo "Backed up custom files to $TMP"

# Generate boilerplate (overwrites android/ but NOT lib/ if already matches)
echo ""
echo "Running: flutter create --platforms=android ."
flutter create \
  --platforms=android \
  --project-name=remoteunlock_mobile \
  --org=com.example \
  --android-language=kotlin \
  . 2>&1 | grep -v "^  " || true

# Restore our custom files
rm -rf lib/
cp -r "$TMP/lib"            lib/
cp    "$TMP/pubspec.yaml"   pubspec.yaml
cp    "$TMP/AndroidManifest.xml" \
      android/app/src/main/AndroidManifest.xml
mkdir -p android/app/src/main/kotlin/com/example/remoteunlock
cp    "$TMP/MainActivity.kt" \
      android/app/src/main/kotlin/com/example/remoteunlock/
mkdir -p android/app/src/main/res/xml
cp    "$TMP/network_security_config.xml" \
      android/app/src/main/res/xml/
cp    "$TMP/app_build.gradle" android/app/build.gradle
rm -rf "$TMP"
echo "Custom files restored."


# ── Patch Gradle + AGP + Kotlin versions ──────────────────────────
# flutter create uses versions from your local Flutter SDK template,
# which may be older than what the current Flutter tool requires.
# We enforce specific minimum versions here.
echo "Patching Gradle/AGP/Kotlin versions..."

# Gradle wrapper: minimum 8.7.0 required by Flutter; use 8.10.2 (stable)
sed -i 's|gradle-[0-9.]*-bin.zip|gradle-8.10.2-bin.zip|g' \
    android/gradle/wrapper/gradle-wrapper.properties
echo "  Gradle wrapper → 8.10.2"

# AGP: minimum 8.1.1 required; use 8.7.3. Kotlin: 2.1.0 (compatible with AGP 8.7.x)
sed -i 's|"com.android.application" version "[^"]*"|"com.android.application" version "8.7.3"|' \
    android/settings.gradle
sed -i 's|"org.jetbrains.kotlin.android" version "[^"]*"|"org.jetbrains.kotlin.android" version "2.1.0"|' \
    android/settings.gradle
echo "  AGP → 8.7.3, Kotlin → 2.1.0"

# Java compatibility: AGP 8.x + Kotlin 2.x require Java 17
sed -i 's|JavaVersion.VERSION_1_8|JavaVersion.VERSION_17|g' android/app/build.gradle
sed -i 's|jvmTarget = "1.8"|jvmTarget = "17"|' android/app/build.gradle
echo "  Java compatibility → 17"

echo "  Version patching complete."

flutter pub get

echo ""
echo "Setup complete."
echo "Run:     flutter run"
echo "Release: flutter build apk --release"
