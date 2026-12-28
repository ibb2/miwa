# Miwa on macOS · Exact 3 performance report

See the [follow-up benchmarks](optimization.md) for the optimized build and a comparison with 1,000 local conversations. The original memory gap did not reproduce in that session.

**Exact 3 used the least CPU at startup. Expo Desktop showed a window first. Exact 2 had the smallest memory footprint.** The Exact 3 release used about 6 MiB on disk, down from 27 MiB for Exact 2 and 60 MiB for Expo Desktop.

## Launch results

Each figure is the median of ten launches after one warm-up. Lower values are better. The final two columns compare Exact 3 with each earlier build.

| Metric | Exact 2 | Expo Desktop | Exact 3 | vs Exact 2 | vs Desktop |
| --- | ---: | ---: | ---: | ---: | ---: |
| First visible window | 288.7 ms | 261.8 ms | 314.2 ms | +8.8% | +20.0% |
| CPU used in first 2 s | 310.4 ms | 413.5 ms | 275.5 ms | −11.2% | −33.4% |
| CPU used from 2 to 5 s | 0.93 ms | 1.02 ms | 1.01 ms | +8.6% | −1.5% |
| Memory footprint at 5 s | 35.85 MiB | 53.79 MiB | 38.75 MiB | +8.1% | −28.0% |
| Resident memory at 5 s | 90.45 MiB | 126.39 MiB | 80.67 MiB | −10.8% | −36.2% |

**First window.** Exact 3 took 25.5 ms longer than Exact 2 and 52.4 ms longer than Expo Desktop. Its range was also wider, 269–375 ms compared with 258–307 ms and 253–273 ms respectively. Startup CPU measures processor work, while window latency measures elapsed time. Saving CPU did not translate into a faster first window here.

**Memory.** The footprint is the memory macOS charges to the process. Resident memory also includes resident shared and file-backed pages. For the cost of keeping Miwa open, use the footprint column. Exact 3 used 2.9 MiB more than Exact 2 and 15.0 MiB less than Expo Desktop.

**Variability.** In four Exact 3 runs, CPU time between seconds two and five ranged from 16.8 to 41.8 ms. The other six runs used about 1 ms each. Both earlier builds stayed below 2.4 ms throughout that interval. The short samples do not establish sustained idle CPU use. A longer trace of those spikes and timings from launch to the first usable inbox row would be the most useful follow-up.

## What was measured

On 27–28 December 2026, I ran the apps on the same Apple M3 Pro Mac with 36 GiB of memory and macOS 27.3 (26C62). I measured Exact 2 first and the installed Expo Desktop app second. I then ported Miwa and measured Exact 3. The final Exact 3 sample includes the app icon. Each series uses a separate, empty macOS container without network access.

| Build | Source | Allocated app size |
| --- | --- | ---: |
| [Exact 2](v2.csv) | Miwa `059b20b0`, [Exact a68d4e9e](https://github.com/expo/exact/commit/a68d4e9ecdcb4d1135ed427208e23977ed8b669d), production macOS build | 26.96 MiB |
| [Expo Desktop](desktop.csv) | Installed Miwa 0.0.1 (1) with a bundled React Native JavaScript file | 60.21 MiB |
| [Exact 3](v3.csv) | This port, [Exact 9f6263b9](https://github.com/expo/exact/commit/9f6263b95b0eb3d73650ed45d9113dd5aac12b98), direct release | 5.97 MiB |

The Expo Desktop binary’s source revision and compiler flags are unknown. Its `main.jsbundle` SHA-256 is `3a41c4fda62e304c0b08236885840cc85ccaee679f6a0f2b4ef23427c03e3db1`. App size is allocated disk space from `du -sk` on the original bundles, excluding profiles, build tools and debug symbols.

[The harness](launch.swift) starts each executable directly. It checks the process’s visible windows about every 4 ms until a layer-zero window at least 400 × 300 points appears. It checks again at five seconds. CPU time combines user and system time from `proc_pid_rusage`, converted with the Mach timebase. The two memory readings cover the main process at five seconds. They exclude helper processes such as WebKit.

Run zero warms caches and is recorded separately in each CSV. Runs 1–10 are fresh launches with warm caches. The series ran sequentially, hours apart, with other desktop apps running. The sandbox logged a file extension warning for the temporary bundles in all three series. All three created their own databases and kept a window open through sampling.

These measurements cover the signed-out launch experience. A visible window can precede usable content. This comparison cannot establish scroll speed, message opening time, Gmail throughput or battery life.

## Checking the port

I used a separate profile with 1,000 synthetic conversations. The inbox showed 500 unread and 100 pinned. Switching to Pinned and searching for `subject:"Project update 11"` returned two pinned conversations. I opened a thread, checked HTML rendering and collapse, and inspected Gatekeeper sender cards and account labels. WebKit showed a blank body in the benchmark sandbox. The standard release configuration displayed the message. I did not connect a live Google account, verify Keychain access with an existing login, or send or delete mail.

The port uses an Exact 3 Contract screen and an app-owned Swift module. The module runs the bundled TypeScript mail logic in JavaScriptCore and accesses SQLite on a serial queue. It uses the existing Exact 2 database layout and includes the original standalone OAuth client to read the same session format. The [setup notes](../README.md) cover signing and preferences.

## Reproduce

Keep a copy of each app bundle. For Exact 2, use Miwa revision `059b20b0` with its documented SDK and run `cd desktop && bun exact.mjs mac --release --json`. For Exact 3, follow the setup notes and run `cd desktop && bun run build`. From the project root, substitute the three app paths below. The script copies and signs each app under a separate benchmark identifier. Running these commands replaces the local CSV results.

```sh
bash benchmarks/launch.sh "/path/to/Exact2/Miwa.app" v2 > benchmarks/v2.csv
bash benchmarks/launch.sh "/path/to/ExpoDesktop/Miwa.app" desktop > benchmarks/desktop.csv
bash benchmarks/launch.sh desktop/.exact/build/macos/Miwa.app v3 > benchmarks/v3.csv
bun benchmarks/stats.ts
```
