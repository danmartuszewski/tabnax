#!/bin/zsh
# Build the current source as a Release app, install it in /Applications and open it.
#
# TABNAX_SIGN_IDENTITY  Code-signing certificate. Defaults to "Tabnax Dev" when that is in the
#                       keychain, otherwise ad-hoc. macOS ties Accessibility permission to the
#                       signature, so an ad-hoc copy needs approving again after each install.
# TABNAX_INSTALL_DIR    Where to install (default /Applications).
# TABNAX_NO_OPEN=1      Install without quitting or opening Tabnax; for checking the script.
set -euo pipefail
cd "${0:A:h}/.."

identity=${TABNAX_SIGN_IDENTITY:-}
if [[ -z $identity ]]; then
  if security find-identity -v -p codesigning | grep -q '"Tabnax Dev"'; then identity="Tabnax Dev"; else identity="-"; fi
fi
destination=${TABNAX_INSTALL_DIR:-/Applications}
app=$destination/Tabnax.app
staged=$destination/.Tabnax-next.app
previous=$destination/.Tabnax-previous.app
derived=$PWD/build/InstallDerivedData
helper=$PWD/build/dev/dev-app

version=$(sed -nE 's/^MARKETING_VERSION = ([0-9]+\.[0-9]+\.[0-9]+).*/\1/p' Config/Tabnax.xcconfig)
# The release build number, so the updater does not offer the published copy of this same version.
build=$(python3 -B scripts/release_metadata.py build-number "$version")

print "Building Tabnax $version from source (signed: $identity)"
# Library validation needs a Team ID, which a local certificate does not have.
python3 -B scripts/build_lock.py $derived -- xcodebuild -quiet -project Tabnax.xcodeproj -scheme Tabnax -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath $derived \
  CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=$identity" ENABLE_HARDENED_RUNTIME=NO CURRENT_PROJECT_VERSION=$build build

rm -rf $staged
ditto $derived/Build/Products/Release/Tabnax.app $staged
codesign --verify --deep --strict $staged

if [[ -z ${TABNAX_NO_OPEN:-} ]]; then
  mkdir -p ${helper:h}
  if [[ ! -x $helper || scripts/dev-app.swift -nt $helper ]]; then
    xcrun swiftc scripts/dev-app.swift -module-cache-path build/dev/ModuleCache -o $helper
  fi
  $helper stop $app $PWD/build/dev/Tabnax.app $PWD/build/DerivedData/Build/Products/{Debug,Release}/Tabnax.app >/dev/null
fi

# Keep the previous copy until the new one is in place.
rm -rf $previous
if [[ -e $app ]]; then mv $app $previous; fi
if ! mv $staged $app; then
  if [[ -e $previous ]]; then mv $previous $app; fi
  exit 1
fi
rm -rf $previous
print "Installed: $app"

if [[ -z ${TABNAX_NO_OPEN:-} ]]; then
  open $app
  $helper wait $app
fi
if [[ $identity == "-" ]]; then
  print "Ad-hoc signed: approve Accessibility again after each install, or see docs/DEVELOPMENT.md for a stable certificate."
fi
