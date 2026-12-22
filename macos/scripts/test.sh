#!/bin/zsh
set -euo pipefail
verification_script="${0:A}"
cd "${verification_script:h}/.."
if [[ "${1:-}" != "--locked" ]]; then
  exec python3 scripts/build_lock.py build/NativeTestDerivedData -- /bin/zsh "$verification_script" --locked "$@"
fi
shift
export CLANG_MODULE_CACHE_PATH="$PWD/build/VerificationModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/build/VerificationModuleCache"
exec python3 scripts/verify.py "$@"
