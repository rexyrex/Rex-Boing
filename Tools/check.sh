#!/bin/bash
# Compiles and runs the headless checks in Tools/ against the app sources.
# None of them need the app to be running or a menu bar to be visible.
#
#   Tools/check.sh                run every check
#   Tools/check.sh visual ink     run only the named checks
#   Tools/check.sh --pure         run only the checks that never read live
#                                 hardware (what CI runs)
#
#   visual   the CALayer drawing path draws every rex pixel-identically to a
#            direct render, flipped and unflipped
#   motion  mid-move load changes, restarts, and the runner’s ground speed
#   trace    the dashboard's gliding graphs, read back from the screen's own
#            layers: every reading ends in its place, and none jumps there
#   ink      the load colour ramp holds its resting green (or Monochrome's
#            label colour) to the threshold and walks orange → red without a
#            step or a grey; the green reads on either menu bar
#   readout  every menu bar caption fits the column it was measured for
#   clock    history buffers, the per-minute tier, process history and the
#            usage ledger against a synthetic timeline
#   power    the energy meter against synthetic publication timelines:
#            every-read, batched, frozen, stale, reset and rebaselined counters
#   gpu      the GPU busy meter against synthetic clients whose work is known:
#            light load, bursts, full load, jobs longer than a sample, clients
#            that come, go and are left out, failed walks and gaps
#   ledger   the usage ledger's accounting, then one live pass through the
#            real process sampler, then micro-benchmarks
#   metrics  every sampler against this machine: availability, finiteness,
#            ranges and related counts (readings differ per Mac by design)
#   lineage  what a process row says it belongs to, against synthetic process
#            trees: a script under an app's session, an XPC service, a
#            simulator's processes, a build in a terminal, an SSH session
#   wire     snapshots survive the Rex Boing Remote wire format both ways,
#            and a Linux agent's sample decodes into the cards' model
#   mcp      the MCP server's protocol against scripted messages, every
#            tool's schema and argument forms, payloads from synthetic
#            snapshots held to the conventions (units, missing-not-zero,
#            bounded sizes), adding the server to Antigravity's file (in a
#            temporary folder), and the bridge's relay over a real message
#            port to a stand-in app, under many simultaneous calls and across
#            the app quitting soon after the bridge started it
#   update   the update check's version comparison and its reading of
#            GitHub's release JSON, without asking GitHub anything
#   engine   the full engine against live samplers, without a status item
#            and without touching preferences
set -euo pipefail
cd "$(dirname "$0")/.."

PURE=(visual motion trace ink readout clock power gpu lineage wire mcp update)
LIVE=(ledger metrics engine)

if [ $# -eq 0 ]; then
    CHECKS=("${PURE[@]}" "${LIVE[@]}")
elif [ "$1" = "--pure" ]; then
    CHECKS=("${PURE[@]}")
elif [ "$1" = "-h" ] || [ "$1" = "--help" ]; then
    sed -n '2,44p' "$0"
    exit 0
else
    CHECKS=("$@")
fi

OUT=.build/checks
mkdir -p "$OUT"

# Every check links against the same frameworks; the unused ones cost nothing.
FRAMEWORKS=(-framework AppKit -framework IOKit -framework SystemConfiguration
            -framework ServiceManagement -framework QuartzCore)

sources_for() {
    case "$1" in
        visual)
            echo RexBoing/StatusBar/Visualizer.swift RexBoing/StatusBar/VisualCanvas.swift ;;
        motion)
            echo RexBoing/StatusBar/Visualizer.swift ;;
        trace)
            echo RexBoing/UI/Trace.swift ;;
        ink)
            echo RexBoing/UI/Theme.swift RexBoing/UI/Motion.swift RexBoing/UI/RollingText.swift RexBoing/Metrics/Snapshot.swift RexBoing/Metrics/Wire.swift \
                 RexBoing/Metrics/Format.swift ;;
        readout)
            echo RexBoing/StatusBar/StatusBarRenderer.swift RexBoing/App/Preferences.swift \
                 RexBoing/StatusBar/Visualizer.swift RexBoing/App/LoginItem.swift \
                 RexBoing/Metrics/Format.swift ;;
        clock)
            echo RexBoing/Metrics/Snapshot.swift RexBoing/Metrics/Wire.swift RexBoing/Metrics/Format.swift \
                 RexBoing/Metrics/History.swift RexBoing/Metrics/MinuteHistory.swift \
                 RexBoing/Metrics/ProcessHistory.swift RexBoing/Metrics/UsageLedger.swift ;;
        power)
            echo RexBoing/Metrics/Snapshot.swift RexBoing/Metrics/Wire.swift RexBoing/Metrics/Format.swift \
                 RexBoing/Metrics/Samplers/IOReportSampler.swift ;;
        gpu)
            echo RexBoing/Metrics/Samplers/GPUBusyMeter.swift ;;
        ledger)
            echo RexBoing/Metrics/Snapshot.swift RexBoing/Metrics/Wire.swift RexBoing/Metrics/Format.swift \
                 RexBoing/Metrics/UsageLedger.swift RexBoing/Metrics/ProcessLineage.swift \
                 RexBoing/Metrics/Samplers/GPUBusyMeter.swift \
                 RexBoing/Metrics/Samplers/ProcessSampler.swift ;;
        metrics)
            echo RexBoing/Metrics/Snapshot.swift RexBoing/Metrics/Wire.swift RexBoing/Metrics/Format.swift \
                 RexBoing/Metrics/UsageLedger.swift RexBoing/Metrics/ProcessLineage.swift \
                 RexBoing/Metrics/Samplers/*.swift ;;
        lineage)
            echo RexBoing/Metrics/Snapshot.swift RexBoing/Metrics/Wire.swift \
                 RexBoing/Metrics/Format.swift RexBoing/Metrics/ProcessLineage.swift ;;
        wire)
            echo RexBoing/Metrics/Snapshot.swift RexBoing/Metrics/Wire.swift \
                 RexBoing/Metrics/Format.swift ;;
        mcp)
            echo RexBoing/App/MCPJSON.swift RexBoing/App/MCPProtocol.swift RexBoing/App/MCPTools.swift \
                 RexBoing/App/MCPPayloads.swift RexBoing/App/MCPBridge.swift RexBoing/App/AntigravityConfig.swift \
                 RexBoing/Metrics/Snapshot.swift RexBoing/Metrics/Wire.swift RexBoing/Metrics/Format.swift \
                 RexBoing/Metrics/History.swift RexBoing/Metrics/MinuteHistory.swift \
                 RexBoing/Metrics/ProcessHistory.swift RexBoing/Metrics/UsageLedger.swift ;;
        update)
            echo RexBoing/App/UpdateCheck.swift ;;
        engine)
            find RexBoing -name '*.swift' ! -name RexBoingApp.swift | sort | tr '\n' ' ' ;;
        *)
            echo "Unknown check: $1 (valid: ${PURE[*]} ${LIVE[*]})" >&2
            exit 2 ;;
    esac
}

failed=()
for name in "${CHECKS[@]}"; do
    # shellcheck disable=SC2207
    sources=($(sources_for "$name"))
    echo
    echo "==> $name-check"
    if swiftc -O "${FRAMEWORKS[@]}" -o "$OUT/$name-check" "Tools/$name-check.swift" "${sources[@]}" \
        && "$OUT/$name-check"; then
        echo "==> $name-check: PASS"
    else
        echo "==> $name-check: FAIL"
        failed+=("$name")
    fi
done

echo
if [ ${#failed[@]} -eq 0 ]; then
    echo "All ${#CHECKS[@]} check(s) passed."
else
    echo "FAILED: ${failed[*]}"
    exit 1
fi
