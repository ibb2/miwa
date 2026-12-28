# Exact 3 startup and memory

With 1,000 local conversations, the optimized app showed a window **7.05 ms sooner** than the original Exact 3 release. It was faster in eight of nine rounds. The remaining 1.24 ms gap to Exact 2 is smaller than the 4 ms interval between window checks. Memory savings were modest with mail loaded and largest on the welcome screen.

The earlier report found a 2.90 MiB memory penalty for Exact 3 on an empty profile. **That penalty did not reproduce** even before optimization. The same Exact 2 binary measured 59.52 MiB this time, up from 35.85 MiB. The cause of that variation is unknown. All comparisons below use medians from the new session. The change column compares the two Exact 3 builds.

## 1,000 local conversations

| Metric | Exact 2 | Exact 3 before | Exact 3 after | Change |
| --- | ---: | ---: | ---: | ---: |
| First visible window | 208.63 ms | 216.92 ms | 209.87 ms | −3.3% |
| CPU in first 2 s | 386.12 ms | 346.16 ms | 341.97 ms | −1.2% |
| CPU from 2 to 5 s | 1.02 ms | 1.01 ms | 0.94 ms | −6.9% |
| Footprint at 5 s | 53.00 MiB | 52.69 MiB | 52.41 MiB | −0.5% |
| Resident memory at 5 s | 109.55 MiB | 99.12 MiB | 98.66 MiB | −0.5% |

This profile still needs JavaScriptCore to load mail. The reduction in footprint was only 0.28 MiB. In the optimized app I verified the counts of 500 unread conversations, 100 pinned conversations and 12 Gatekeeper senders, then searched for and opened the thousandth conversation.

## Signed out

| Metric | Exact 2 | Exact 3 before | Exact 3 after | Change |
| --- | ---: | ---: | ---: | ---: |
| First visible window | 236.03 ms | 247.57 ms | 241.21 ms | −2.6% |
| CPU in first 2 s | 364.67 ms | 234.26 ms | 219.48 ms | −6.3% |
| CPU from 2 to 5 s | 1.13 ms | 1.42 ms | 1.34 ms | −5.6% |
| Footprint at 5 s | 59.52 MiB | 35.25 MiB | 31.39 MiB | −11.0% |
| Resident memory at 5 s | 115.81 MiB | 80.02 MiB | 74.92 MiB | −6.4% |

Footprint fell in all nine rounds. The welcome window still appeared 5.18 ms later than Exact 2 at the median.

## Where the work went

A launch sample of the original Exact 3 release showed JavaScriptCore evaluating the bundled mail program during startup with no connected account. A separate `vmmap` snapshot showed 2,768 KiB dirty in WebKit Malloc and 272 KiB in its metadata. After optimization, the equivalent snapshot showed neither JS VM Reservations nor WebKit Malloc. Those are allocation categories, so they cannot by themselves explain the entire difference. The former implementation also created a network session and built all 16 Google providers before it knew which accounts existed.

The revised code checks the local account table on the mail queue. When there are no accounts it returns the welcome state without starting JavaScriptCore. Connecting an account still starts the regular worker. Mailbox refreshes after that use the worker as before. The app now waits for a selected conversation before requesting message details, sender portraits or inline images. It creates the HTTP session on the first request and creates Google providers only for active slots.

For populated inboxes, reading 1,000 summaries used to require 26 SQLite queries through the Swift and JavaScript bridge, including the final empty batch. The new batch size of 200 reduces that to six. Each row reuses its date object. Body searches retain smaller batches. The welcome view now starts with its actual content and Gatekeeper uses a standard toolbar item until a badge is needed.

The comparison measures the combined effect of these changes. No individual change was timed in isolation.

## How to read the numbers

On 28 December 2026, I compared the retained Exact 2 release (Miwa `059b20b0`), the unmodified Exact 3 release (`9fee3208`) and the optimized Exact 3 release on the same M3 Pro Mac. The two Exact 3 builds use the same SDK revision and direct release profile. The launcher signs temporary copies with fresh sandbox identifiers and disables network access. It leaves the original apps and personal profiles alone.

Each profile had one warm-up per build and nine measured rounds. Every round included all three builds, rotating which one started first. For the second profile the runner populated each isolated database with the same synthetic mailbox of 1,000 threads, 500 unread and 100 pinned, with sync paused. The original migration report used separate runs hours apart. Its Exact 2 memory figure did not reproduce in this session, so use the new before/after comparison to assess these edits.

[The measurement code](launch.swift) checks for a visible window at least 400 × 300 points in size, samples process CPU at two and five seconds and records process footprint and resident memory at five seconds. Window timing includes process startup. It does not measure when the first inbox row becomes usable. Footprint is the memory macOS charges to Miwa. Resident memory includes shared pages. Network sync and WebKit helper processes are outside the scope of these measurements.

## Reproduce

Use three separate release bundles. The script launches 60 processes sequentially and takes about five minutes. The CSV includes the warm-ups as round zero. The summary ignores them.

```sh
bash benchmarks/compare.sh "/path/to/Exact2/Miwa.app" "/path/to/original/Miwa.app" desktop/.exact/build/macos/Miwa.app > benchmarks/optimization.csv
bun benchmarks/compare.ts
```

[Raw measurements](optimization.csv) · [Runner](compare.sh) · [Synthetic mailbox](sample.sql) · [Original migration report](README.md)
