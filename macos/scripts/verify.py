#!/usr/bin/env python3
"""Run native verification and keep complete, uniquely identified evidence."""

from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import uuid

from dev import snapshot

ROOT = Path(__file__).resolve().parents[1]


def read(command, cwd):
    try:
        return subprocess.check_output(command, cwd=cwd, stderr=subprocess.DEVNULL,
                                       text=True, timeout=10).strip()
    except (OSError, subprocess.SubprocessError):
        return "unavailable"


def fingerprint(root):
    inputs = {name: digest.hex() for name, digest in snapshot(root).items()}
    for path in (root / "scripts").glob("*"):
        if path.is_file() and path.suffix in {".py", ".sh", ".swift"}:
            inputs[str(path.relative_to(root))] = hashlib.sha256(path.read_bytes()).hexdigest()
    return hashlib.sha256(json.dumps(inputs, sort_keys=True).encode()).hexdigest()


class VerificationRun:
    def __init__(self, root=ROOT, environment=None):
        self.root = Path(root).resolve()
        stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        self.output = self.root / "build/verification" / f"{stamp}-{uuid.uuid4().hex[:8]}"
        self.output.mkdir(parents=True)
        self.metadata = {
            "startedAt": datetime.now(timezone.utc).isoformat(), "status": "running", "stages": [],
            "sourceRevision": read(["git", "rev-parse", "HEAD"], self.root),
            "workingTreeDirty": bool(read(["git", "status", "--porcelain"], self.root)),
            "sourceFingerprint": fingerprint(self.root),
            "environment": environment if environment is not None else {
                "os": platform.platform(), "architecture": platform.machine(),
                "xcode": read(["xcodebuild", "-version"], self.root),
                "swift": read(["swift", "--version"], self.root),
            },
        }
        self.save()

    def save(self):
        temporary = self.output / "metadata.tmp"
        temporary.write_text(json.dumps(self.metadata, indent=2) + "\n")
        temporary.replace(self.output / "metadata.json")

    def stage(self, name, command, result=None, products=None):
        log = self.output / f"{name}.log"
        stage = {"name": name, "command": list(map(str, command)), "status": "running", "log": log.name}
        self.metadata["stages"].append(stage); self.save()
        print(f"Running {name}; full log: {log}", flush=True)
        try:
            with log.open("w") as console:
                console.write("$ " + " ".join(stage["command"]) + "\n"); console.flush()
                status = subprocess.run(stage["command"], cwd=self.root, stdout=console,
                                        stderr=subprocess.STDOUT).returncode
        except BaseException:
            stage["status"] = "interrupted"; self.save(); raise
        stage["exitCode"] = status
        stage["status"] = "passed" if status == 0 else "failed"
        if result is not None:
            stage["resultBundle"] = str(result.relative_to(self.output))
            summary = self.output / f"{name}-summary.json"
            with summary.open("w") as report, (self.output / f"{name}-summary.log").open("w") as errors:
                summary_status = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                 "--path", str(result)], cwd=self.root,
                                                stdout=report, stderr=errors).returncode
            if summary_status == 0:
                stage["summary"] = json.loads(summary.read_text())
                counts = stage["summary"]
                print(f"{name}: {counts.get('passedTests', 0)} passed, {counts.get('failedTests', 0)} failed, "
                      f"{counts.get('skippedTests', 0)} skipped", flush=True)
                if counts.get("failedTests", 0) or counts.get("result") != "Passed":
                    status = status or 1; stage["status"] = "failed"
            else:
                stage["summaryError"] = "Summary unavailable; see retained summary log"
                status = status or 1; stage["status"] = "failed"
        if products is not None:
            executable = products / "Tabnax.app/Contents/MacOS/Tabnax"
            if executable.exists():
                stage["executableSHA256"] = hashlib.sha256(executable.read_bytes()).hexdigest()
                stage["executableUUID"] = read(["dwarfdump", "--uuid", str(executable)], self.root)
            if status:
                retained = self.output / "failed-build" / name
                for app in [products / "Tabnax.app", products / "TabnaxFixture.app"]:
                    if app.exists():
                        shutil.copytree(app, retained / app.name, symlinks=True)
        self.save()
        if status:
            print("\n".join(log.read_text(errors="replace").splitlines()[-40:]), flush=True)
            raise subprocess.CalledProcessError(status, stage["command"])

    def finish(self, status):
        self.metadata["finishedAt"] = datetime.now(timezone.utc).isoformat()
        self.metadata["sourceChangedDuringRun"] = fingerprint(self.root) != self.metadata["sourceFingerprint"]
        if status == "passed" and self.metadata["sourceChangedDuringRun"]:
            status = "source-changed"
        self.metadata["status"] = status; self.save()
        print(f"Verification {status}; evidence: {self.output}", flush=True)
        return status == "passed"


# Native tests that show real panels, take the keyboard, or launch another app. `--quiet`
# leaves them out so the rest can run while someone is using this Mac.
NEEDS_DESKTOP = (
    "MultiDisplayContractTests",
    "SearchShortcutContractTests/testEarlyTextIsQueuedToNativeEditorThenEnterSelectsExactResult",
    "SearchShortcutContractTests/testRepeatedSearchPreservesNativeMarkedTextAndSelection",
    "SearchShortcutContractTests/testTwoRealCarbonHandlersDispatchOnlyTheirOwnIDsAndReleaseBothForExceptions",
    "RendererPerformanceTests/testOpeningDrawsPendingContentBeforeReturningIncludingAfterDismissal",
    "DesktopSpotlightTests/testSwitcherOnlyDimsEveryDisplayWithoutAWindowTargetOrCutout",
    "DesktopSpotlightTests/testWindowRevealAnimationCancelsOnRapidChangesAndDismissal",
    "DesktopSpotlightTests/testPanelReuseCoordinatesAndDisplayRemovalWithoutTakingInput",
    "DesktopSpotlightTests/testPresenterFollowsKeyboardSelectionAndDismissalAcrossLayouts",
    "DesktopSpotlightTests/testSelectionMovesBetweenThreeDisplaysWithoutDismissingSpotlight",
    "DesktopSpotlightTests/testPreviewsAndDemoNeverCreateDesktopOverlays",
    "DesktopSpotlightTests/testSpotlightWaitsForRaiseBeforeHighlightingOldScreenContents",
    "StartupContractTests/testRepeatedAppStartupAndCheckpointCopiesWithValidAndDamagedPreferences",
    "ExactWindowIntegrationTests/testDuplicateTitleFixtureAgainstIndependentKeyWindowReport",
    "AppShortcutContractTests/testLauncherCancellationAndRealFixtureLaunchThenActivation",
    "ExclusionContractTests/testRealCarbonReservationIsReleasedAndRestoredForExceptionForeground",
)


def main(arguments=None):
    arguments = sys.argv[1:] if arguments is None else arguments
    quiet = "--quiet" in arguments
    if any(argument not in {"--ui", "--quiet", "--sanitizers"} for argument in arguments) or (quiet and "--ui" in arguments):
        print("Usage: test.sh [--ui | --quiet] [--sanitizers]", file=sys.stderr); return 2
    run = VerificationRun()
    try:
        run.stage("core", ["/usr/bin/arch", "-arm64", "swift", "test", "--package-path", "Packages/TabnaxCore", "--scratch-path",
                           "build/verification-core", "--cache-path", "build/verification-spm-cache"])
        derived = ROOT / "build/NativeTestDerivedData"
        products = derived / "Build/Products/Debug"
        base = ["xcodebuild", "-project", "Tabnax.xcodeproj", "-configuration", "Debug",
                "-destination", "platform=macOS,arch=arm64", "-derivedDataPath", str(derived)]
        if not quiet:
            run.stage("fixture-build", base + ["-scheme", "TabnaxFixture", "build"])
        skipped = [f"-skip-testing:TabnaxTests/{test}" for test in NEEDS_DESKTOP] if quiet else []
        sanitizer = ["-enableAddressSanitizer", "YES"] if "--sanitizers" in arguments else []
        result = run.output / "native.xcresult"
        run.stage("native", base + ["-scheme", "Tabnax", "TABNAX_APP_BUNDLE_IDENTIFIER=pl.tabnax.Tabnax.NativeTesting",
                                   "-resultBundlePath", str(result), "-only-testing:TabnaxTests"] + skipped + sanitizer + ["test"],
                  result=result, products=products)
        if "--ui" in arguments:
            ui_derived = ROOT / "build/UIDerivedData"
            result = run.output / "ui.xcresult"
            run.stage("ui", ["xcodebuild", "-project", "Tabnax.xcodeproj", "-scheme", "Tabnax", "-configuration", "Debug",
                             "-destination", "platform=macOS,arch=arm64", "-derivedDataPath", str(ui_derived),
                             "TABNAX_APP_BUNDLE_IDENTIFIER=pl.tabnax.Tabnax.UITesting", "-resultBundlePath", str(result),
                             "-parallel-testing-enabled", "NO", "-only-testing:TabnaxUITests", "test"],
                      result=result, products=ui_derived / "Build/Products/Debug")
    except subprocess.CalledProcessError as error:
        run.finish("failed"); return error.returncode or 1
    except KeyboardInterrupt:
        run.finish("interrupted"); return 130
    except Exception:
        run.finish("failed"); raise
    return 0 if run.finish("passed") else 1


if __name__ == "__main__":
    sys.exit(main())
