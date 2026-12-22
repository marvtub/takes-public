#!/bin/bash
# Run every test: the MCP server (Python), the app and the search helper. Extra arguments go to swift test.
# With only the Command Line Tools (no Xcode), swift test cannot find the Testing framework on its own,
# so point it there.
set -euo pipefail
cd "$(dirname "$0")"
# Only a --filter or --skip picks the tests; other flags (build.sh passes --quiet) keep the full run.
FULL=1
[[ " $* " == *" --filter "* || " $* " == *" --filter="* || " $* " == *" --skip "* || " $* " == *" --skip="* ]] && FULL=""
# A full run waits its turn: one at a time on this Mac (scripts/test-queue.sh).
source scripts/test-queue.sh
if [[ -n "$FULL" ]]; then
  env -u TAKES_QUEUE_HELD bash scripts/test-queue-tests.sh
  queue_wait; took "waiting for the test queue"
fi
# Its own temp folder, removed when the run ends (2026-10-11). The MCP tests make folders with
# mkdtemp and leave them: 88,000 piled up in a week, some with copies of whole libraries.
RUN_TMP="$(mktemp -d "${TMPDIR:-/tmp}/takes-test.XXXXXX")"
takes_on_exit "$RUN_TMP"
export TMPDIR="$RUN_TMP/"
# One time zone for every test (2026-12-10): fixtures name Pacific days and times, and a Mac in Germany
# failed the Site and board tests. The app itself still reads the Mac's zone.
export TZ=America/Los_Angeles
# Never let a test reach the real Antigravity CLI (2026-12-12): it would watch media on the user's account.
export TAKES_AGY=off
# The tree this run tests, to remember when it passes. Only the private repo: the public copy has no git.
TREE=""
if [[ -n "$FULL" ]]; then
  if [[ -x scripts/public/test-release-media.sh ]]; then
    scripts/public/test-release-media.sh
    python3 -m unittest discover -s scripts/public/tests -q
    python3 -m unittest discover -s admin/installer-monitor/tests -q
    python3 -m unittest discover -s admin/tests -q
    python3 -m unittest discover -s scripts/agent-checkin -q
  fi
  ios/check-outbox.sh
  ios/check-voice-polling.sh
  if [[ -f scripts/public/check-public-build.sh ]]; then TREE="$(tree_now)"; fi
  # Without the Claude chat id: a suite started inside a Claude session must not write seen-rules files
  # (2026-10-10). Tests that need an id set it themselves.
  # In parallel processes: one by one they took 280 s (mcp/tests/run_parallel.py).
  "${LOW[@]}" env -u CLAUDE_CODE_SESSION_ID python3 mcp/tests/run_parallel.py || { echo "MCP tests failed"; exit 1; }
  took "MCP tests (Python)"
  # The search helper is its own Swift package, so the app's `swift test` does not see these tests.
  # They need no GPU, so they use SwiftPM's native build, which skips the MLX Metal shaders: the newer
  # build system calls Xcode's metal wrapper, and that wrapper failed with a working toolchain
  # (2026-11-22). The Metal tests run through xcodebuild below.
  XCODE=/Applications/Xcode.app/Contents/Developer
  if [[ -d "$XCODE" ]]; then
    (cd embed && DEVELOPER_DIR="$XCODE" "${LOW[@]}" swift test --build-system native --filter TakesEmbedCLITests)
  else
    (cd embed && "${LOW[@]}" swift test --build-system native --filter TakesEmbedCLITests)
  fi
  took "search helper CLI tests (Swift)"
  if [[ -x scripts/public/tests/media-phone.sh ]]; then scripts/public/tests/media-phone.sh; fi
  # The search helper needs Xcode's Metal toolchain, so its package tests run only on Macs that can
  # build the helper. They stay in the full gate; a filtered app test should remain quick.
  if [[ -d embed && -d "$XCODE" ]] && DEVELOPER_DIR="$XCODE" xcrun metal --version >/dev/null 2>&1; then
    (cd embed && DEVELOPER_DIR="$XCODE" "${LOW[@]}" ../ios/xcodebuild.sh -quiet -scheme TakesEmbed -configuration Debug \
      -destination 'platform=macOS,arch=arm64' -derivedDataPath .build-xcode test > .build-xcode.log 2>&1) \
      || { tail -30 embed/.build-xcode.log; echo "Search helper tests failed (embed/.build-xcode.log)." >&2; exit 1; }
    took "search helper tests"
  else
    echo "No Xcode Metal toolchain: search helper tests skipped."
  fi
fi
DEV=/Library/Developer/CommandLineTools/Library/Developer
# PRIO: LOW for the build and the parallel tests, nothing for the timed tests.
PRIO=("${LOW[@]}")
run() {
  if [[ -d "$DEV/Frameworks/Testing.framework" ]] && ! xcode-select -p | grep -q Xcode.app; then
    "${PRIO[@]}" swift test -Xswiftc -F -Xswiftc "$DEV/Frameworks" \
      -Xlinker -F -Xlinker "$DEV/Frameworks" \
      -Xlinker -rpath -Xlinker "$DEV/Frameworks" -Xlinker -rpath -Xlinker "$DEV/usr/lib" "$@"
  else
    "${PRIO[@]}" swift test "$@"
  fi
}
# Tests that time real playback, web views or streamed output. Beside 250 parallel tests the Mac is
# too busy for their timing, and they failed the public release (2026-10-06) though each passes
# alone. A full run leaves them out, then runs them by themselves, one at a time. The fake Codex and
# pi chats and two chat-queue tests joined them (2026-10-18): they failed three releases in a row.
TIMED='aSteerShowsNoErrorAndGoesOn|theNextArticleUsesALoadedPage|theHiddenDockedChatSkipsStreamedWords|resetWhileRunningKeepsTheNewAsk|watcherSeesAWrite|aCodexConversationStartsAThreadAndResumesIt|aPiConversationKeepsItsIDAndTellsTheTakesServer|compactQueuesAloneAndRunsFirst|boardActionsShowAndReachTheAgentOnce|stopEndsARunAndDropsTheQueue|queuedFreshRunStillStartsNew|stopDropsAFreshAsk|aSteerKeepsTheConversationOfAFreshAsk|aSaveRedrawsTheModFast|aClonedSidebarRedrawsFast|aLayoutSaveReloadsWithoutABuild|checkerRequestsRealDataWithNoSectionMods|typingArrowsAndReturnPickTheHighlightedModel'
# This test deliberately stalls a fake chat start. Keep its process deadline out of the parallel run.
TIMED="$TIMED|aStalledSetupNeverHoldsTheMainThread"
# Connections' fake subprocess streams need the same isolation (2026-11-13): under the full
# suite their completion watcher lost its main-actor turn past the test deadline, after exit 0.
TIMED="$TIMED|aQuotaSwitchNeverRelaunchesTheOutreachPrompt|exhaustedAccountsFailOnceAndKeepRecoveryInstructions|newPiSessionsDoNotReplayLegacyHistory|aLiveLegacyRunCanStillBeAttachedAndStopped|cancellationWinsOverAnEarlierAnswer"
# Native editor tests keep focus across async reloads. Other AppKit windows can interrupt that focus.
TIMED="$TIMED|anOpenNameEditorSurvivesSaveHideAndDisable|realLayoutAndModSavesKeepTheNativeDraft"
# Fake agent subprocesses time out beside the full suite too (2026-11-22).
TIMED="$TIMED|aFakeAgentRunsEndToEnd|aSlowAgentStopsAtItsTime|onlyTheTurnHandedOffFromHomeGetsACrown|occupiedSessionRetriesOnceBeforeInitAndNeverReplaysWork|stopKillsAChildHoldingThePipePromptly"
# Every suite that starts a mod worker waits for its replies on the main actor. Around 1,550
# parallel tests starve it (2026-11-22), so they all run after, one at a time. The camera and
# screen recorder tests wait on their callback queues the same way.
SERIAL='Mods[A-Za-z]*Tests|StageTests|CameraRecordingTests|ScreenRecordingTests|CameraDiscoveryTests|ModsSandboxServe|ModSectionsPost|BoardSpace|GoalsTests|PerfBoardTests|AdaptiveColumnsTests|AdminPolishShots|SiteBoardBench|CaptureFenceTests|anAcceptedStopEscalatesAfterThePanelCloses|buildsOnlyThePostListsInView|modsRunProgramsToolsAndTimers'
if [[ -z "$FULL" ]]; then
  run "$@"
else
  run --skip "$TIMED|$SERIAL" "$@"
  took "app build and tests (Swift)"
  echo "Timed tests, one at a time..."
  PRIO=(env)
  run --filter "$TIMED" --no-parallel "$@"
  took "timed tests"
  echo "Mod worker and capture tests, one at a time..."
  run --filter "$SERIAL" --skip "$TIMED" --no-parallel "$@"
  took "mod worker and capture tests"
  # A full run also builds and tests the public copy (2026-10-08): code that uses a private
  # plugin passes here and fails there. Only the private repo has the script.
  if [[ -f scripts/public/check-public-build.sh && "${TAKES_SKIP_PUBLIC:-}" != 1 ]]; then
    echo "The public copy..."
    scripts/public/check-public-build.sh
    took "the public copy"
    # Every check passed on this tree: build.sh install does not run them again.
    if [[ -n "$TREE" ]]; then passed_mark "$TREE"; fi
  fi
fi
