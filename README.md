<p align="center">
  <img src="docs/site/icon-180.png" width="96" height="96" alt="">
</p>

<h1 align="center">Rex Boing</h1>

<p align="center">
  <strong>Your Mac is busy. Rex Boing shows you why.</strong><br>
  A tiny T-rex runs in your menu bar and speeds up as your Mac works harder.<br>
  Click it to see which app is using the CPU, GPU, disk and battery, how many<br>
  watts your Mac is drawing, and what is keeping it awake.
</p>

<p align="center">
  <a href="https://github.com/rexyrex/Rex-Boing/actions/workflows/ci.yml"><img src="https://github.com/rexyrex/Rex-Boing/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/rexyrex/Rex-Boing/releases/latest"><img src="https://img.shields.io/github/v/release/rexyrex/Rex-Boing" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-lightgrey" alt="macOS 14 or later">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT license"></a>
</p>

<p align="center">
  <a href="https://github.com/rexyrex/Rex-Boing/releases/latest/download/Rex.Boing.zip"><strong>Download</strong></a> ·
  <a href="https://rexyrex.github.io/Rex-Boing/">Website</a> ·
  <a href="https://rexyrex.github.io/Rex-Boing/#tour">60-second tour</a>
</p>

<p align="center">
  <a href="https://rexyrex.github.io/Rex-Boing/"><img src="docs/hero.png" width="880" alt="A Mac desktop with the Rex Boing menu bar item, an orange running rex at 78% CPU, and the dashboard open below it: processor, graphics, memory and thermals cards, and top processes."></a>
</p>

## Install

```bash
brew install --cask rexyrex/tap/rex-boing
```

Or download the [latest release](https://github.com/rexyrex/Rex-Boing/releases/latest),
unzip it, drag `Rex Boing.app` into Applications and open it. Builds are
signed with a Developer ID and notarized, so Gatekeeper lets them straight
through. Requires macOS 14 Sonoma or later; Apple silicon gets every reading,
and on Intel the rows whose counters do not exist there are hidden rather than
faked.

Click the rex for the dashboard, right-click it for the Monitor window, the
rex gallery and settings, and turn on **Launch at login** in Settings to keep
it. To build it
yourself instead, see [Building](#building).

When a new version is out, the dashboard, the Monitor window, the rex's
right-click menu and Settings say so, with a link to the release. The app asks
GitHub for its latest release once a day; **Check for new versions** in
Settings › General turns that off. It downloads and installs nothing itself
(`brew upgrade --cask rex-boing` if you installed with Homebrew).

## What you get

<p align="center"><img src="docs/menubar.gif" width="504" alt="The menu bar item: the rex trots in green at 8% CPU, runs faster as load climbs, and turns orange and then red at 100%."></p>

- **A pet that reads the room.** The rex's pace follows CPU load, it is green
  while the Mac has room (or white, if you prefer), turns orange past 70% and
  red at 100%, and there are sixteen of it.
- **Which app is using what.** Top processes by CPU, memory, GPU, energy or
  disk I/O, live or over the last 5 minutes to 24 hours, with helpers folded
  into their app. A live row says what its process runs under: `python3.11`
  reads "oMLX", a script a coding agent started reads "Claude › claude".
- **What was that spike?** Click any graph to see every process at that
  instant, with all five measures and wakeups side by side.
- **A window when you want one.** The Monitor window keeps every reading open
  at once — a strip of headline tiles over all the cards, their detail
  unfolded, with up to ten minutes of history in the graphs.
- **Real watts.** Whole-machine power from the SMC, CPU, GPU and Neural Engine
  power, battery health, and every app holding off sleep.
- **Every sensor.** Per-core load and clocks, all 186 temperature sensors on an
  M1 Pro, fans, memory pressure, swap, network and disk.
- **Ask your AI agent.** Claude Code, Codex, Antigravity, Claude Desktop and other agents can
  read the same numbers over MCP: what is hogging the CPU, what that spike was, how hot it
  got this afternoon. See [AI agents](#ai-agents-mcp).
- **Nothing extra running.** No helper tool, no `sudo`, no permission prompts,
  one network request a day (the update check, which carries nothing about
  your Mac and can be switched off), and about 1.4% of one core at the
  default settings.

<table>
  <tr>
    <td width="50%"><img src="docs/dashboard.png" alt="The dashboard as it opens: processor, graphics, memory and thermals cards with history graphs, and the top processes list."></td>
    <td width="50%"><img src="docs/dashboard-lower.png" alt="The dashboard scrolled down: the end of the top processes list, power with what is keeping the Mac awake, network and storage."></td>
  </tr>
</table>

<p align="center"><img src="docs/monitor.png" width="900" alt="The Monitor window: a strip of headline tiles for processor, graphics, memory, thermals, power, network and storage, above three columns of cards with their detail open."></p>

## How it compares

- **[RunCat](https://github.com/runcat-dev/RunCatNeo)** is where the idea of a
  running menu bar pet comes from, and it is the lighter choice if a pet and a
  few headline numbers are all you want. Rex Boing keeps the pet and puts a
  full monitor behind it.
- **[Stats](https://github.com/exelban/stats)** is the established free, open
  source menu bar monitor, with a module for nearly everything. Rex Boing
  covers less hardware breadth and goes deeper on attribution: per-app GPU and
  disk rankings, a history you can click into, and sleep assertions.
- **iStat Menus** is the polished paid option. Rex Boing is free.

## AI agents (MCP)

Rex Boing is also an [MCP](https://modelcontextprotocol.io) server, so an AI
agent on your Mac can answer questions from its readings: what is using the CPU
right now, what caused the spike ten minutes ago, which app used the most
energy this afternoon, how hot the Mac got, what is keeping it awake.

The server is the app's own executable, run with `mcp`. Register it once with
your agent; Settings › General › AI agents shows the commands with the path of
the copy you are running, ready to copy:

```bash
claude mcp add --scope user rex-boing -- "/Applications/Rex Boing.app/Contents/MacOS/Rex Boing" mcp
codex mcp add rex-boing -- "/Applications/Rex Boing.app/Contents/MacOS/Rex Boing" mcp
```

Google Antigravity has no such command: it reads its MCP servers from
`~/.gemini/config/mcp_config.json` when it starts. *Add to Antigravity*, in
the same place, puts this entry in that file and keeps everything else there
(the app writes it only when you press the button), or copy the entry and add
it yourself:

```json
{
  "mcpServers": {
    "rex-boing": {
      "command": "/Applications/Rex Boing.app/Contents/MacOS/Rex Boing",
      "args": ["mcp"]
    }
  }
}
```

Then restart Antigravity, which reads the file only when it starts; the
server shows under Plugins › Installed › MCP Servers.

Claude Desktop works the same way, from its own file:
`~/Library/Application Support/Claude/claude_desktop_config.json` takes the
same entry inside `mcpServers`, and *Add to Claude Desktop* puts it there.
Restart Claude Desktop afterwards; the server shows under Settings ›
Developer.

Any other MCP client takes the same command. From a shell, `mcp --help` prints
these, `tools` lists the tools, and `call get_snapshot '{"sections":["cpu"]}'`
calls one.

| Tool | What it answers |
| --- | --- |
| `get_snapshot` | Every current reading, by section: CPU, GPU, memory, thermals, power, battery, network, disk, the Mac itself, and which processes are keeping it awake |
| `get_processes` | The top processes right now by CPU, memory, GPU, energy or disk, with every measure side by side |
| `get_history` | How the graph series moved over a window: per sample for the newest 600 samples (ten minutes at the default refresh) and per minute for a day, as a bounded number of points with min, mean and max |
| `get_process_history` | The ranked process table at a past moment, or summarised over a span: what caused that spike |
| `get_app_usage` | Which apps did the most work over the last minute to 24 hours, from the usage ledger |
| `get_status` | Version, sampling interval, which data sources resolved, and how far back each history reaches |

Every tool only reads. Answers are compact JSON whose keys carry their units
(`cpuPercent`, `memoryBytes`, `gpuCelsius`), with times in ISO 8601 at the
Mac's own UTC offset. A reading this Mac has no source for is left out rather
than sent as zero, and every list is bounded and says when it was cut. The
server speaks both the handshake revisions of the protocol (2024-11-05 to
2025-11-25) and the per-request versions of 2026-07-28.

None of it bends the promises above:

- **No network, nothing on disk.** The agent talks to `Rex Boing mcp` over its
  stdin and stdout, and that process asks the running app over a local Mach
  message port, `com.rexyrex.Zoomies.mcp`. Like the stats broadcast's
  distributed notifications, the port's name lives in the login session; nothing
  listens on a socket, and the answers come from the same in-memory history the
  graphs draw.
- **Nothing running while nobody asks.** The port costs nothing between
  messages. An agent's first call switches on the detailed sampling an open
  dashboard gets (every sensor, sleep assertions, a process table every tick),
  kept up even while the display sleeps, and it switches off twenty seconds
  after the last call. The handshake and the
  tool list are answered by the bridge itself, so an agent starting up never
  wakes the app.
- **Launched quietly.** If Rex Boing is not running, the first call opens it in
  the background, in the menu bar only, with no window even when "Open when Rex
  Boing starts" is on. Register it with `mcp --no-launch` to get a `not_running`
  error instead.
- **Survives restarts.** Quitting, updating or reinstalling the app costs an
  agent at most the call in flight; the next call reconnects. `./build.sh
  --install` quits only the app, never an agent's bridge.
- **An off switch.** "Let AI agents read this Mac's readings" in Settings ›
  General is on by default: registering the server with an agent is the opt-in,
  and any process of yours can already read the same counters. Turned off, the
  app does not create the port at all, and calls answer `disabled`.
- **No more than the app shows.** Process rows carry names, pids, bundle
  identifiers and executable paths, as the process card's tooltips do. There are
  no command lines: the app never reads them for this Mac's processes.

## How it works

The rest of this README is about how the app is built: how the rex is drawn,
where every number comes from, and the platform behaviour that had to be
worked around to get them right.

- [Why a tyrannosaur](#why-a-tyrannosaur)
- [What it shows](#what-it-shows), including why
  [the per-process CPU counters are not nanoseconds](#the-per-process-cpu-counters-are-not-nanoseconds)
- [Where the numbers come from](#where-the-numbers-come-from), including why
  [energy channels are a tree, not a list](#energy-channels-are-a-tree-not-a-list)
  and [energy counters are published, not read](#energy-counters-are-published-not-read)
- [Cost](#cost) and [making it smooth](#making-it-smooth)
- [Building](#building), [checks](#checks) and [releasing](#releasing)
- [Contributing](#contributing), including [adding a rex](#adding-a-rex)

## Why a tyrannosaur

This started as the obvious thing — a little cat, running, the way
[RunCat](https://github.com/runcat-dev/RunCatNeo) does it — and it was rebuilt
twice before being abandoned. The problem is not that a small animal is hard to
draw. It is that a figure has to *read as something*. At nineteen points tall a
cat is about forty pixels of silhouette, and every one of them is spent on the
viewer deciding whether it is a cat; the motion is judged against how a cat
actually moves, and it always loses.

The first shipped answer was abstract fields — waves, a twisting helix, a
comet, a pendulum row — which have nothing to be recognised as. They were
legible, smooth, and nobody's favourite. What replaced them, and what stuck,
is a single chibi tyrannosaur that dodges the original objection two ways: a
solid Chrome-dino-style silhouette is simple enough to spend nothing on
recognition, and every animation moves the *whole* silhouette — bounce,
travel, rotation, squash — because at this size limb motion alone is a rumour.

There are sixteen of it. A gallop; a disco point; a jump that turns into
backflips past two-thirds load; a full-width dash; a kaiju stomp that lands a
shockwave with every footfall and roars past two-thirds; a fly chase with a
leap and a snap that never quite connects; a wind-up-and-roll that crosses
the bar as a ball; a jetpack swoop that picks up a mid-air loop under load;
a skipping rope that whips right round the figure every hop and goes twice
round past two-thirds; a bungee drop from above the bar that boops the floor
nose-first on every bounce; a sneeze wound up over half the cycle and let go
all at once, hard enough under load to blow the rex off its feet; and a
skateboard run — push, ollie, catch and pivot — with a full kickflip past
two-thirds. Four more take a prop: wings, for a long glide and one
hard downstroke that turn into a fire run under load; a blade, wound up and
swung in a lunge that leaves a crescent smear, and past two-thirds a hopping
whirlwind slash; a surfboard on a rolling swell, spray off the lip and an air
with a full rotation once the swell is big enough; and a barbell — press,
wobbling lockout, squat, drive — whose plates grow with the load. All sixteen
share a colour ramp and blink on a predictable clock, with an occasional
double blink. Once a rex starts a flip, it finishes even if the load drops.
The gallery uses the menu bar's drawing code and proportions
(`Tools/render-animations.sh` makes the animation, `Tools/render-figures.swift`
the sheet):

<p align="center"><img src="docs/rexes.gif" width="660" alt="All sixteen rexes animating at once in green, speeding up and turning orange and then red as load rises."></p>

![rexes](docs/rexes.png)

Top to bottom: gallop, point, jump, dash, stomp, chase, roll, jetpack, skip,
bungee, sneeze, skateboard, dragon, ninja, surf, lift. Left to right: idle,
working, flat out.

The larger 36-point-wide menu bar slot gives the rex a broader silhouette, a
squared muzzle and clearer eyes. Settings → Menu Bar has a selectable gallery
and a live preview; all existing animation selections remain compatible.

## What it shows

**Menu bar** — a visualiser whose pace, intensity and colour track CPU load,
plus any combination of live readouts: CPU, GPU, memory, swap, CPU/GPU
temperature, system power, network throughput, disk throughput, battery.

The rex reads like a traffic light: up to seventy percent the field stays
green and only its pace changes. Above that it fades into orange by eighty and
deepens continuously to red at full load, rather than stepping the way the
readouts' severity tints do. The green is darker on a light menu bar, so it
reads on either. Settings › Menu Bar › Character colour can start it in the
menu bar's label colour instead (White → Red: white on a dark bar, black on a
light one), as the rex was drawn before it turned green. Monochrome mode opts
out of colour and keeps the label colour throughout.

**Dashboard** (click the item)

| Card | Contents |
| --- | --- |
| Processor | Total / user / system / idle, load average, per-core bars split by E- and P-cluster, per-cluster average clock with a history trace each — throttling made visible as the clock sags while the die temperature peaks — package power, die temperature, process and thread counts |
| Graphics | Share of the time the GPU was working, renderer and tiler utilisation, GPU clock, GPU power, core count, mapped and allocated memory, GPU temperature |
| Memory | App / wired / compressed / cached breakdown, kernel memory-pressure level, free, inactive, purgeable — **and swap**: used, free, page-in and page-out rates, encryption state |
| Thermals | CPU, GPU, peak and battery temperatures, fan speeds against their rated range, OS thermal-pressure state, and every individual sensor (186 on an M1 Pro) grouped by subsystem |
| Top processes | Ranked by **CPU, memory, GPU, energy or disk I/O**, with app icons — **Live** per process, right-click to reveal, copy or quit, or by app over the last **5 minutes to 24 hours**, helpers folded into the app they belong to. Each live row names beside the process **what it runs under**: the app, the booted simulator, or the master process that started it, and the master process between where there is one ("Terminal › make") |
| Power | Whole-machine draw as the headline and history graph — the SMC's system rail, so fans, display and SSD count, on mains as well as on battery — beside per-component CPU / GPU / Neural Engine / SoC package tiles and the live DC-in draw, battery charge, cycle count, health, cell temperature and condition — and **who is keeping the Mac awake**: every process holding a display- or system-sleep assertion, with its own stated reason in the tooltip |
| Network | Up/down rates with history and session totals, primary interface and local address |
| Storage | Read/write rates with history and session totals, volume capacity |

The GPU and disk tabs of the process list are the unusual ones — per-process
GPU attribution is not something menu bar monitors normally expose, and it is
usually the quickest way to find out what is keeping the GPU awake. The disk
ranking counts traffic that actually reached the device, so reads served from
the page cache do not inflate it, and it is the fastest answer to "what is
hammering the SSD".

A process's own name is often no answer: the busiest thing on the GPU is
`python3.11`, and five rows are `node`. So each live row is traced up through
the processes that started it, to the outermost app on that trail, a booted
simulator's device, or failing both the outermost command that is not a shell.
Where the trail ends at launchd, as it does for an XPC service and for a
script that outlived its shell, it carries on at the process macOS holds
responsible. The tooltip lists the whole trail, and the process breakdown has
a **Belongs To** column to sort by.

**Monitor window** (right-click the item, the window button in the
dashboard's header, or open Rex Boing again while it is running)

The dashboard is a popover: it is there for a glance and gone at the next
click. The Monitor window is the same readings for when you want them to
stay — on a second display, or beside the build they are watching. It is an
ordinary window: resizable, full-screen capable, in the Dock and ⌘-Tab while
it is open, and optionally kept on top of everything else.

- **A strip of headline tiles** leads it — processor, graphics, memory,
  thermals, power, network, storage, and battery where there is one — each
  a number readable from across the room over the trace it has just drawn.
  Tiles only exist for what the Mac actually reports, and clicking one opens
  the process breakdown for that resource.
- **Every card with its detail open**, in one, two or three columns as the
  width allows: per-core bars, cluster clocks, the memory breakdown and swap
  are all on screen without a disclosure to click. Graphs are taller and
  ruled at the quarters, and network and storage draw their two directions
  apart, each against its own scale.
- **Up to ten minutes of history.** The graphs show the last minute and a
  half, five minutes or ten (at the default one-second refresh; the spans
  stretch with a slower one). The history is kept whether or not the window
  is open, so it opens already full.
- **A status line** with the sampling cadence, process and thread counts, and
  the operating system's own two verdicts: thermal state and memory pressure.

Everything in it moves: a new reading glides in over the time until the next
one, bars ease to their level and numbers roll. Reduce Motion in System
Settings turns that off. It costs about what the open dashboard costs, and only
while it can be seen: minimised, fully covered or on another Space it stops
redrawing and hands the detailed sampling back. Settings → General can open it at launch.

**Process breakdown** (click any graph)

The graphs provoke a question the cards cannot answer: *that* spike, two
minutes ago — what was that? Clicking a trace opens a window on the instant
under the pointer, listing every process that placed in any of the five
rankings at that moment with all five measures side by side — plus wakeups a
second, the classic energy-bug tell — sortable by any of them. Arrow keys and
the scrubber walk the retained window a sample at a time, and a Live toggle
rides the newest one.

It leads with the system-wide total for the resource on show — CPU load across
all cores, GPU utilisation, memory used against installed, system power in
watts — and a picker switches between them without going back to the dashboard
to click a different trace. The total is recorded per sample rather than summed
from the rows, because the two are on different scales: per-process CPU is a
percentage of one core and routinely exceeds 100, while the system figure is a
fraction of all of them. Hovering the total spells that out, along with the
other two reasons the column will not add up to it — kernel and interrupt time
belongs to no process, and processes too quiet to rank are not listed.

### The per-process CPU counters are not nanoseconds

`proc_taskinfo`'s `pti_total_user` and `pti_total_system` come from
`TASK_ABSOLUTETIME_INFO`, and absolute time means whatever `mach_timebase_info`
says it means. On Intel that ratio is 1:1, so treating the counters as
nanoseconds is correct there and the mistake never shows. On Apple silicon a
tick is 41.67 ns, and the same arithmetic understates every process by a factor
of forty — a thread spinning flat out on one core reports 2.4% instead of 100%.

Worth knowing because it is invisible without something to check against: every
row is wrong by the same factor, so the ranking is right, the shape is right,
and nothing looks broken. It surfaced only when the process column was totalled
and compared against `host_processor_info`, which has no such ambiguity. With
the conversion applied, three processes each pinned to a core read 100.2%, and
the summed column accounts for about three quarters of the system figure — the
rest being kernel and interrupt time, which belongs to no pid.

The GPU counter, checked the same way, really is nanoseconds: driving the GPU
from a single process reads 88% against a device utilisation of 98%.

The wakeups column sits on the same struct and has its own trap: the obvious
field is `ri_pkg_idle_wkups` — the one Activity Monitor's Intel-era "Idle Wake
Ups" column is named after — and on Apple silicon it is simply not accounted.
It reads zero for every process, forever, which looks exactly like a quiet
machine. `ri_interrupt_wkups` is the counter that works, and it works exactly:
a thread sleeping at 100 Hz measures 100 a second, on both architectures.

The header says which instant is actually on screen. While nothing is watching,
the process table is sampled roughly every six seconds rather than every tick, so the
nearest retained sample can genuinely be a few seconds off the point that was
clicked — the window states the gap rather than quietly showing a different
moment than the one you pointed at.

## Where the numbers come from

Everything runs unprivileged. No helper tool, no `sudo`, no `powermetrics`.

| Metric | Source |
| --- | --- |
| CPU, per core | `host_processor_info`, differenced between samples; task/thread totals from `processor_set_statistics` |
| Memory, swap | `host_statistics64`, `vm.swapusage`, `kern.memorystatus_vm_pressure_level` |
| GPU utilisation | Every client's `AppUsage.accumulatedGPUTime`, differenced between samples; `PerformanceStatistics` on Intel |
| GPU memory, renderer, tiler | `IOAccelerator` → `PerformanceStatistics` in the IORegistry |
| Temperatures, fans | AppleSMC user client (`Tp**` CPU, `Tg**` GPU, `Te**` E-cluster, `Tm**` memory) |
| Per-component power, CPU/GPU clocks | `IOReport` energy counters, the power-management processors' power histograms, and DVFS state residency |
| Whole-machine power | AppleSMC system rails — `PSTR` total (the `PD0R` input rail on a desktop that leaves `PSTR` at 0), `PDTR` DC-in |
| Per-process CPU / memory / energy / disk I/O / wakeups | `libproc` — `proc_pidinfo`, `proc_pid_rusage` |
| Per-process GPU | `IOUserClientCreator` + `AppUsage.accumulatedGPUTime` per accelerator client |
| What a process runs under | Parent pids from `libproc` and `KERN_PROC`, `responsibility_get_pid_responsible_for_pid` where they end at launchd, a simulator's name from its `device.plist` |
| Battery | `IOPowerSources` and `AppleSmartBattery` |
| Sleep assertions | `IOPMCopyAssertionsByProcess` — the same source `pmset -g assertions` reads |

Three of these are private API bound at runtime with `dlsym`: `IOReport` (power
and clocks), `IOHIDEventSystemClient` (a fallback sensor path used only when
the SMC is unavailable) and the responsible-process lookup. All are optional —
if one fails to resolve the app hides those rows instead of misreporting, and
without the last a trail simply ends at launchd. Settings → About lists which sources
resolved on your Mac.

### Sensor classification

Apple publishes nothing about SMC key meanings, so the CPU/GPU split was
established empirically: load each unit in isolation and watch which sensors
respond. Worth recording, because the obvious approach is wrong — the HID
sensor names (`PMU tdie4`, `PMU TP1g`) are so thermally coupled on an M1 Pro
that a pure GPU load warms the "CPU" probes just as much as a pure CPU load
does. The SMC key space is unambiguous where the HID names are not, so that is
what the app uses.

Note also that Apple silicon reuses Intel-era uppercase prefixes for unrelated
sensors — `TCMz` on an M1 Pro is not a CPU die sensor, and treating it as one
pulls the CPU average up by several degrees. Classification is therefore
architecture-aware.

### The GPU's utilisation counter is not a share of time

`Device Utilization %` in the accelerator's `PerformanceStatistics` looks like
the GPU's load over the last interval, and under a steady load it agrees with
it. Under an uneven one it behaves like a recent peak. Measured on an M5 Ultra
(macOS 27.3) with one reading every two seconds:

| Load | Counter | GPU time used |
| --- | --- | --- |
| Desktop only | 21–22% | 20% |
| A language model generating without pause | 100% | 100% |
| The same model answering in short bursts | 87–100% | 43% |
| A test load, 300 ms on and 500 ms off | 94–100% | 46% |

It also depends on who else is reading it: with a second reader 5–300 ms ahead,
half the readings were 0 on a GPU that was 20% busy.

IOReport's `GPU Active Time` histogram is no way out, though its name and a
quiet desktop suggest it. It records how long the GPU was *powered*, as the
`GPUPH` residency does, and a GPU drawing frames stays powered between them:
a desktop using 12% read 40–50% there, and one using about 20% read up to 92%.

So the headline is the GPU time the accelerator's clients ran up, the figure
the process list ranks by, summed over all of them. A client is credited when a
piece of work *completes*, which makes a 2.2 s job sampled twice a second read
0, 0, 0, 0, 379%. `GPUBusyMeter` carries what does not fit in one window into
the next ones, never more than the credit of recent windows fell short by: long
jobs then read as the steady load they are, one job late and at most one sample
short near the start, with the right average.
`Tools/gpu-check.swift` drives it with work whose true share is known. The
renderer and tiler figures are still the driver's, so they can read higher than
the headline.

### Energy channels are a tree, not a list

The same trap sits in IOReport's `Energy Model` group, and it is easier to fall
into because the channel names look flat. An M1 Pro publishes, side by side:

```
PACC0_CPU3    one performance core
PACC0_CPU     one performance cluster
CPU Energy    the whole CPU
PCPUDTL0e     one DVFS state of one cluster
```

All four describe the same joules at different granularities. Summing every
channel whose name contains `CPU` therefore counts the same energy three or
four times over — measured at 3.6× the true figure on an M1 Pro, and 2.1× for
the GPU, which is enough to turn a 5 W idle into a plausible-looking 18 W. Only
the whole-unit roll-ups are counted, with the cluster level kept as a fallback
for chips that do not publish one — and only those channels are subscribed to,
which took a power sample on an M1 Pro from 2.0 ms to 1.3 ms.

### Energy counters are published, not read

Up to macOS 26 an energy counter advanced every time it was read, so energy
over the sample window divided by the window was the power. On macOS 27 the
driver folds accrued energy into the counter on its own schedule and stamps
the moment it did. On an M5 Max the millijoule channels are reported to
publish every ~2.1 s, so a once-a-second reader sees 0 W, then twice the
truth, then 0 W. On an
M1 Pro the CPU, Neural Engine and DRAM counters went more than ten minutes
between publications while the GPU's kept publishing several times a second —
and the old arithmetic reported that GPU-only figure as the whole SoC.

Each block is therefore metered from one publication to the next, using the
stamp in the channel's raw record (checked against IOReport's own accessor on
every read, and abandoned for observed timing if it ever disagrees). Between
publications the last figure is held; a block silent for ten seconds, or a
publication averaging over more than thirty, is reported as unavailable rather
than as a number from the past; and the SoC total is only shown when the CPU —
its largest term — is actually reporting. `Tools/power-check.swift` drives the
meter through every-read, batched, frozen, stale, reset and rebaselined
counters.

### Where the counters stay silent

On an M5 Ultra under macOS 27 the CPU's energy counters were not seen to
publish once in seven minutes of watching, so the meter above has nothing to
give. Each die's power-management processor keeps another record in IOReport:
a histogram per CPU cluster (and per cluster SRAM rail) of its power, sampled
4,394.5 times a second (72 MHz / 16,384) and counted into 2 W bins named for
their upper edge. It only samples while the cluster is powered, so the CPU's
power over a span is every sample's bin midpoint, summed, divided by the
samples a fully powered cluster would have taken in that span. Read that way,
the GPU's histogram matched the GPU's own live counter within 1–2% from under
1 W to 65 W, and the CPU's matched the kernel's per-process energy accounting
less the processes it cannot see. That rate is published nowhere, so it is
checked rather than trusted: no figure appears until a cluster has been seen
sampling at it for a whole span, and a chip counting at some other rate shows
no CPU power instead of a wrong one.

The same chip names its clock channels per die (`DIE_0_PCPU_CPU0`) and calls
its two tiers `M` and `P`, and its `M` clusters' frequency table is not under
the key every earlier chip used; the table is chosen by matching the number
of states the cluster reports. Reading those states costs the kernel about
10 ms of CPU each time there, however few channels are asked for, so on such
a chip they are read only while a clock is on screen. The per-die energy
counters cost the same 10 ms, and are not read at all.

## Cost

Measured on an M1 Pro, Release build, against a deliberately saturated machine
(eight busy cores, so the visualiser is at its maximum pace), 1 s refresh, with
the menu bar on a 5120×1440 120 Hz display:

| Configuration | CPU |
| --- | --- |
| Shipping defaults (Smooth animation, 30 fps) | **~1.4% of one core** |
| Fluid animation (60 fps) | ~3.5% |
| Economical animation (15 fps) | ~1.0% |
| Animation off | ~0.6% |
| Dashboard open | ~11% |

Sampling is most of the resting cost. Thirty frames a second of visualiser adds
about eight tenths of a point.

Retaining process history for the breakdown window is close to free, because
the expensive part was already being paid and then thrown away. A full process
sample — a `proc_pidinfo` and a `proc_pid_rusage` for each of roughly a
thousand processes, plus a recursive IORegistry walk for GPU attribution —
measures 11.9 ms; deduplicating the rankings into the union that gets kept
and appending it to the ring adds 0.05 ms, or 0.44% of the sample it rides on.
The union runs 32–36 rows, so the six hundred the ring holds — ten minutes of
them while a dashboard is open, about an hour otherwise — cost about 2.2 MB of
numbers, with name and path strings shared across samples rather than rebuilt
per sample. The graph series beside them are fifteen rings of six hundred
samples, 144 KB in all, and the same fifteen series kept a minute at a time for
a day, about 400 KB, so an agent can ask about this afternoon: a mean, a minimum
and a maximum per minute, a few additions per sample, and a minute nothing was
sampled in stays empty rather than becoming a zero.

The dashboard figure is the outlier and is worth stating plainly: a panel with
eight live cards, seven graphs, a per-core grid and a ranked process list costs
roughly what Activity Monitor's own window does, and almost
all of it is SwiftUI re-evaluating and re-rasterising that tree once per
sample. It applies only while the popover is actually on screen, which for a
transient popover is a few seconds at a time. The things that used to make it
worse — ranking several hundred processes four times over inside the view body,
re-grouping 186 sensors on every render, and three animating conic gradients in
the headline rings — were doing that work on the main thread and are gone; the
rings themselves have since followed, their numbers moved onto the cards that
already graph the same series.

The animation cost is worth explaining, because it is not what you would guess.
It is almost entirely *per frame update*, not per pixel: setting a status
item's `image` runs NSButtonCell's invalidation path and makes AppKit push
fresh scene settings to the window server, then wait on a CoreAnimation fence.
Caching frames, caching text layout and pinning the item's length all barely
moved the number, because none of them avoid that path — only drawing fewer
frames did, at about a quarter of a percent of a core per frame per second.

Drawing one frame, by contrast, is cheap and stays cheap: 58–84 µs across the
twelve characters, at menu bar size on an M1 Pro. Getting there meant dropping
`NSBezierPath` — every one of those allocates and then converts itself to a
`CGPath` to be stroked — and setting colours from components rather than
building an `NSColor` per alpha; when the first visualisers were written,
feeding the context its points directly halved the cost of a frame.

The way out is to stop going through `image` at all. The visualiser lives in a
`CALayer` the app owns on the button, and a frame becomes one `setNeedsDisplay`
on a sublayer: a plain CoreAnimation update with no invalidation, no re-measure
and no fence.

Which layer API you use matters too. Rendering into an app-owned bitmap and
assigning the result to `contents` hands CoreAnimation a brand new `CGImage`
sixty times a second, each of which it has to take ownership of and upload;
acting as the layer's *delegate* instead lets it keep one backing store for the
life of the layer and call back to fill it. Same pixels either way, and one
fewer surface per frame for the compositor to adopt.

One consequence worth knowing: a layer's contents are not template-rendered, so
monochrome mode draws in `labelColor` directly instead of drawing black and
letting AppKit tint it. Same result, one less thing happening per frame.

### Graphs that glide

The open dashboard and the Monitor window move all the time, and cost less than
they did when they stood still. On an M5 Ultra with a two-second refresh, the
open Monitor window went from 9.9% of a core in 1.5.1 to 6.3% in 1.6, and from
484 MB of memory to 105 MB.

The rule that got it there: nothing that changes with every reading is animated
by SwiftUI. A graph is drawn once per reading, into a layer, with room for one
more step at its edge; Core Animation then slides that finished picture left
until the next one is due, and the app does no work for the frames in between.
Bars and headline numbers are layers too, each easing or rolling to its next
value on its own. A SwiftUI `.animation` on any one of them re-evaluates and
lays out the whole window sixty times a second for as long as it runs.

The memory came from the character in the header, which was a SwiftUI `Canvas`
in a `TimelineView`. Its frames were GPU surfaces, kept by the dozen. It is now
drawn as the menu bar's is, below.

### Making it smooth

Cheap frames are not the same as smooth ones, and three things had to change
before the menu bar stopped looking like a flip-book.

**The clock.** A timer at 12 Hz against a display refreshing at 60 or 120 beats
against it: frames land unevenly however precisely they are scheduled, and that
stutter reads as far worse than a low frame rate. Everything is driven by a
`CADisplayLink` off the status button instead, so every frame lands on a
refresh, and `preferredFrameRateRange` lets the system pick a cadence it can
actually deliver rather than the app guessing at one.

**The frame budget.** The rate is derived from the motion rather than pinned:
the link is asked for roughly the number of frames the current pace wants,
floored so a resting field still drifts rather than ticking, and capped by the
quality setting. What that setting buys is *frames per cycle* — raising the
ceiling alone would achieve nothing, because none of the visualisers ask for
more than about two cycles a second and a 60 fps ceiling would simply never be
reached.

**The load itself.** CPU is sampled once a second, and a visualiser whose speed
and amplitude are read straight off that sample visibly jolts every time one
lands. The drawing follows an exponentially smoothed load with a half-second
time constant, so the pace glides between samples instead of stepping at them.

Each live view keeps its own `Visualizer.Motion`. It tracks the ground under
the runner's feet and picks each trick at the start of the move, so a CPU
spike halfway through a jump can't turn it into half a backflip. The gallery
replays the same motion off screen. A single still only needs time and load.

It also means the drawing path can be checked without a menu bar, which
`Tools/visual-check.swift` does: it drives the real `CALayer` delegate for every
visualiser and compares what CoreAnimation produced against the same instant
rendered directly, pixel for pixel.

```bash
swiftc -O -o /tmp/visual-check Tools/visual-check.swift \
  RexBoing/StatusBar/Visualizer.swift RexBoing/StatusBar/VisualCanvas.swift && /tmp/visual-check
```

That is a narrower check than it sounds, and it earns its place: the two worst
bugs in this area were a bitmap whose scale was set one line too late, so
everything drew at half size in the corner of the frame, and a layer that was
never marked dirty. Both are invisible to a compiler and obvious to this.

The colour ramp has a check of its own, `Tools/ink-check.swift`, which pins
down what the eye cannot confirm on a live menu bar: the resting colour (the
green, or Monochrome's label colour) comes back untouched all the way to the
seventy percent line, the fade into orange starts from it rather than popping,
the walk from orange to red never reverses or greys out, and the green clears
3:1 against both a light and a dark bar.

```bash
swiftc -O -o /tmp/ink-check Tools/ink-check.swift \
  RexBoing/UI/Theme.swift RexBoing/Metrics/Snapshot.swift RexBoing/Metrics/Format.swift && /tmp/ink-check
```

## Building

Requires Xcode 26 or newer (the code uses Swift 6.2 features such as isolated
`deinit`, which older toolchains reject) and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`). The Xcode project is generated from `project.yml`
and is not checked in, so the first step after cloning is always:

```bash
./build.sh
```

That regenerates the project, builds Release, and drops `Rex Boing.app` in
`dist/`; `./build.sh --install` additionally copies it to `/Applications` and
relaunches it, replacing any copy already in the menu bar. To work on it in
Xcode:

```bash
xcodegen generate && open RexBoing.xcodeproj
```

The app is ad-hoc signed and **not sandboxed** — the sandbox blocks the Mach
host ports, whole-system `libproc` access and IORegistry reads the whole app is
built on. Its one network request is the daily update check (switch it off in
Settings › General and it makes none), and it writes nothing outside its own
preferences domain, except Antigravity's list of MCP servers when you press
*Add to Antigravity*.

Another app on the same Mac can ask for the headline readings: while it keeps
posting the `com.rexyrex.Zoomies.stats.request` distributed notification, Rex
Boing answers each sample (at most every two seconds, for thirty seconds after
the latest request) with `com.rexyrex.Zoomies.stats`, whose
`userInfo["payload"]` is a small JSON object — CPU, GPU and memory load,
temperatures, fan speed, power, network and disk throughput, and nothing about
processes. Distributed notifications stay inside the login session, so this is
neither network nor disk, and nothing is sent while nobody asks. Mac Studio
Project Manager's Agent Deck uses it to put these on a Stream Deck. AI agents
get the same local-only treatment over MCP; see [AI agents](#ai-agents-mcp).

### Checks

`Tools/` holds fourteen small programs that compile against the app's own
source files and exercise them headlessly. One script runs them all.

```bash
Tools/check.sh          # everything
Tools/check.sh --pure   # only the checks that never read live hardware (what CI runs)
Tools/check.sh visual motion   # run just the drawing and animation checks
```

Eleven run without live hardware. They cover drawing, how the graphs glide
from one reading to the next, changes in load during tricks, ground speed, the colour ramp, readout widths, process ancestry,
the history buffers (per sample and per minute) and
ledger against a synthetic timeline, the energy meter against synthetic
publication schedules, the Rex Boing Remote wire format in both directions,
the MCP server's protocol, tool schemas and payloads held to its conventions,
its entry added to a stand-in for Antigravity's file, with its relay driven
over a real message port by many calls at once, and the
update check's version comparison and reading of GitHub's release JSON.
The other three sample the machine they run on, so their readings differ per
Mac by design; what they assert is availability, finiteness, ranges and
internally consistent counts. Run the whole set before opening a pull request.

### Icon and README figures

The app icon is the resting rex on a blue plate, drawn by the same code that
draws the menu bar. `RexBoing/Assets.xcassets/AppIcon.appiconset` is
generated, not hand-made — regenerate it after changing the rex with:

```bash
swiftc -O -o /tmp/render-icon Tools/render-icon.swift \
  RexBoing/StatusBar/Visualizer.swift && \
  /tmp/render-icon RexBoing/Assets.xcassets/AppIcon.appiconset
```

The pictures in this README are generated the same way, so they cannot drift
from the app. `Tools/render-figures.swift` draws the character sheet and the
menu bar item through the visualiser and readout renderer:

```bash
swiftc -O -o /tmp/render-figures Tools/render-figures.swift \
  RexBoing/StatusBar/Visualizer.swift RexBoing/StatusBar/StatusBarRenderer.swift \
  RexBoing/App/Preferences.swift RexBoing/App/LoginItem.swift RexBoing/Metrics/Format.swift
/tmp/render-figures sheet docs/rexes.png
/tmp/render-figures menubar docs/menubar.png
```

The animations — the menu bar and character GIFs above, and the website's
menu bar item and gallery clips — come from `Tools/render-frames.swift`, which
draws the same visualiser as PNG frames at any scale and load, and
`Tools/render-animations.sh`, which renders and encodes the lot (it needs
`ffmpeg`):

```bash
Tools/render-animations.sh
```

`Tools/render-dashboard.swift` runs the real engine against your Mac for a
minute, hosts the real dashboard view in an off-screen window and reads it
back at 2×, once as it opens and once scrolled to the bottom. It compiles
against every app source except the entry point:

```bash
swiftc -O -o /tmp/render-dashboard Tools/render-dashboard.swift \
  $(find RexBoing -name '*.swift' ! -name RexBoingApp.swift)
/tmp/render-dashboard docs 60
```

`Tools/render-monitor.swift` does the same for the Monitor window's content,
at any size — the width decides whether it lays out in one, two or three
columns:

```bash
swiftc -O -o /tmp/render-monitor Tools/render-monitor.swift \
  $(find RexBoing -name '*.swift' ! -name RexBoingApp.swift)
/tmp/render-monitor docs/monitor.png 95 1280 860
```

### Releasing

`package.sh` builds Release, signs it with a Developer ID certificate and the
hardened runtime, submits it to Apple for notarization, staples the ticket and
leaves `dist/Rex Boing.zip` ready to attach to a GitHub release. It needs an
App Store Connect API key, read from a gitignored `notarize.env`:

```bash
cp notarize.env.example notarize.env   # then fill in your Key ID, Issuer ID and key path
./package.sh
```

## Watching other machines

[Rex Boing Remote](https://github.com/rexyrex/Rex-Boing-Remote) is a separate
app that puts your Linux, macOS and Windows servers in the menu bar the same
way, over SSH. It is separate on purpose: Rex Boing connects to nothing but
GitHub, once a day, to see whether a newer release is out, and keeping the SSH
code out of this app and this repository is what keeps that easy to check.

## Notes

- Right-click the item (or ⌃-click) for a menu: the character gallery with
  a live checkmark, a toggle for the visualiser, a shortcut to the process
  breakdown, Settings, About and Quit.
- If you use a menu bar manager (Bartender, Ice, Hidden Bar) or have a full
  menu bar on a notched display, Rex Boing may land in the collapsed section —
  expand it to see the visualiser.
- Fan rows are hidden on fanless Macs; GPU rows are hidden where no accelerator
  reports statistics. Nothing is faked.
- Reduce Motion is honoured — the visualiser holds a still frame.
- The animation pauses while the display is asleep, and eases off in Low Power
  Mode.

### RexBoingKit

The snapshot model, the samplers, the dashboard cards, the Monitor window's
headline tiles and the menu bar characters are also a Swift package,
`RexBoingKit`, described by `Package.swift` at the root of this repository. Rex Boing itself does not
build through it — the Xcode project compiles the same files straight into the
app — but [Rex Boing Remote](https://github.com/rexyrex/Rex-Boing-Remote)
depends on it by release tag, so the remote dashboards are drawn by this code
too. The package contains no networking code; the app's one request, the
update check in `RexBoing/App/UpdateCheck.swift`, is outside it.

## Layout

```
RexBoing/
  App/            entry point, preferences, login item, About panel, stats
                  broadcast, and the MCP server with its stdio bridge
  Metrics/        Snapshot model, history buffers (per sample and per
                  minute), usage ledger, formatting
    Samplers/     one file per data source
  StatusBar/      visualisers, layer canvas, readout renderer, status item
  UI/             dashboard, Monitor window, cards, components, process
                  inspector, settings
  Assets.xcassets generated app icon
Tools/            headless checks (run them all with Tools/check.sh), the app
                  icon generator and the README figure renderers
docs/             the website (served by GitHub Pages) and this README's
                  images; the figures, animations and dashboard renders
                  are generated by Tools/
project.yml       XcodeGen spec; RexBoing.xcodeproj is generated from it
build.sh          generate + build Release (+ --install to /Applications)
package.sh        sign, notarize and zip a release (maintainers)
```

## Contributing

Issues and pull requests are welcome, from bug reports with readings that look
wrong on your Mac to new rexes. Before opening a PR, run `./build.sh` and
`Tools/check.sh` and make sure both pass; if you change a visualiser,
regenerate the icon and the README figures with the tools above so they stay
true to the code. Keep the tone of the comments: they explain *why* a thing is
done the way it is, especially where the platform behaves differently from
what the documentation implies — that reasoning is most of what makes this
codebase readable.

A reading that looks wrong is worth an issue on its own. Include your Mac
model and macOS version, and what Settings → About says about which data
sources resolved.

### Adding a rex

A new rex is the most self-contained change in the codebase: one enum case
and one drawing function in `RexBoing/StatusBar/Visualizer.swift`, and
everything else picks it up from `Visualizer.allCases` — the Settings
gallery, the right-click menu, the headless drawing check and the README's
figures and animations.

1. Add a case to `Visualizer`, with its `name`, its one-line `detail`, and
   its `idleRate` and `maxRate` (cycles a second at rest and flat out).
2. Write its `draw…(time:energy:pen:)` function and add it to the switch in
   `draw`. Keep it reproducible from time, load and the motion sample.
   If a trick needs a decision at launch, put it in `Visualizer.Motion`.
3. Move the whole silhouette — bounce, travel, rotation, squash. At nineteen
   points tall, limb motion alone does not read. Save the big move for past
   two-thirds load, the way the others do.
4. Run `Tools/check.sh visual motion`, regenerate `docs/rexes.png` and the
   animations, and add it to the gallery list in `docs/index.html` so the
   website shows it too. A GIF of it in the pull request helps.

## License

[MIT](LICENSE).
