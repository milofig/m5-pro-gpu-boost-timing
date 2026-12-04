# How quickly does the M5 Pro GPU start work from idle?

An exploratory, single-machine measurement of Metal dispatch latency and GPU performance-state residency, December 4, 2026.

[Follow-up with a fixed 5K/120 Hz virtual display and three website scroll tests](virtual-5k-study.md).

## Abstract

The first dispatch completed within one 120 Hz refresh interval in 96/96 qualifying GPU-idle trials. The isolated dispatch completed in 1.44 ms median. In sustained streams, median first observation of P13 was 16.50–16.99 ms, well after the first dispatch had usually finished.

## Question

At 120 Hz, a refresh interval is 8.33 ms. Can a short GPU job submitted from idle complete in that time, and what performance states does the GPU report along the way? The first completion is the primary endpoint. P13 is the highest state observed in this experiment and serves as a reference for sustained boost. A desktop compositor may be able to finish its work at a much lower state.

## Setup

- Mac17,9 with Apple M5 Pro, 18 CPU cores and 20 GPU cores. macOS 27.2.1 (26B131), Apple clang 21.0.0.
- AC power, `pmset` mode 2, built-in display reported at 120 Hz. GPU power ceiling read back at the stock 95.005 W before and after the runs. The harness makes no power or display changes.
- A precompiled Metal kernel performs arithmetic and writes a result buffer. Each trial waits at least one second after the previous trial, with a deterministic delay that varies by up to 198 ms. The sampler then waits for about four milliseconds of OFF-only counter activity, with a 300 ms limit. The analysis includes trials with at least 95% OFF residency in the complete read intervals in the four milliseconds before commit. Trial totals include rejected traces.
- In stream mode, three command buffers are queued initially and replenished for at least 80 ms. The pulse mode queues a single dispatch and observes the counter for 15 ms afterward. Each condition attempted 24 trials.
- Time zero is the host timestamp immediately before the first Metal commit. Work start and completion come from Metal command-buffer GPU timestamps. An independent thread samples the read-only, undocumented IOReport `GPUPH` residency counter. The analysis reports the end of the first read with a positive residency increment as the first observation of a state. The timestamp describes when the counter reported it, and the read cadence and any counter publication delay limit the precision. [Apple Metal timing documentation](https://developer.apple.com/documentation/metal/mtlcommandbuffer/gpustarttime)

## Results

| Workload | GPU-idle / attempted | GPU start | First completion | Completed by 8.33 ms | P13 first reported | P13 reported by 8.33 ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Stream, 131,072 threads | 24/24 | 1.03 (0.08–2.22) | 1.50 (0.52–2.76) | 24/24 | 16.71 (8.22–42.26) | 1/24 |
| Stream, 524,288 threads | 24/24 | 1.07 (0.10–2.07) | 2.95 (1.81–5.18) | 24/24 | 16.50 (15.86–17.70) | 0/24 |
| Stream, 131,072 threads, slower sampling | 24/24 | 1.16 (0.30–1.71) | 1.61 (0.86–2.71) | 24/24 | 16.99 (15.93–18.06) | 0/24 |
| Single dispatch, 131,072 threads | 24/24 | 1.04 (0.07–1.69) | 1.44 (0.42–2.11) | 24/24 | — | 0/24 |

Times are median and observed range in milliseconds from commit. P13 timing is conditional on the state being observed. Counts use the GPU-idle trials as the denominator. The 60–75 ms portion of each stream is the warmed reference. P13 accounted for 100.0%, 100.0%, 100.0% of the residency ticks in the three warmed stream conditions, in table order. The primary stream’s median interval between reads was 0.351 ms.

![Performance-state residency during sustained and isolated Metal workloads](gpu-ramp.png)

The chart bins each observed read-to-read interval into 0.25 ms columns. Tick fractions are spread uniformly within an interval for visualization and averaged across the qualifying trials. Gray intervals lack sufficient sample coverage. The exact order of states within a read interval is unknown.

**Early states in the 131,072-thread stream with 350 µs target sampling**

| State | Observed during the workload | Reported by 8.33 ms | First reported, median among observations |
| --- | ---: | ---: | ---: |
| P1 | 24/24 | 24/24 | 0.63 ms |
| P2 | 13/24 | 12/24 | 0.98 ms |
| P3 | 15/24 | 13/24 | 1.44 ms |
| P4 | 20/24 | 8/24 | 8.71 ms |
| P5 | 4/24 | 3/24 | 5.90 ms |
| P7 | 22/24 | 2/24 | 13.21 ms |
| P10 | 23/24 | 0/24 | 15.41 ms |
| P13 | 24/24 | 1/24 | 16.71 ms |

These per-state medians describe different subsets of trials. They do not imply a transition order.

## What this says about 120 Hz scrolling

For this workload, the M5 Pro had enough performance immediately after idle to finish a short dispatch inside a single refresh interval. The longest qualifying first completion was 5.18 ms. P13 was observed during the isolated workload in 0/24 trials. Reaching the sustained top state is a separate timing question from producing enough work for a frame.

This test uses a synthetic compute dispatch and the built-in display. It does not measure input handling, WindowServer compositing, the presentation deadline or external-display scanout. The OS, GPU driver, firmware and display pipeline can all affect real frame delivery. The results do not establish which layer caused the reported external-display stutter, or how another M5 variant behaves. A direct follow-up would trace actual presentation on an affected external display, with the same scroll workload under matched idle and GPU-warm conditions. [Original user measurements and keep-awake experiment](https://forums.macrumors.com/threads/studio-display-xdr-m5-pro-mbp-scrolling-stutter-at-120hz.2488232/) · [Apple on display deadlines and hitches](https://developer.apple.com/documentation/xcode/understanding-hitches-in-your-app)

## Reproduce

Compile with Xcode or the Apple command-line tools on a supported Apple-silicon Mac. The harness needs no administrator privileges. IOReport is private and the counter name or state labels may differ across chips and macOS versions.

```sh
xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc \
  -framework Foundation -framework Metal -lIOReport boost.m -o boost
./boost 24 350 1000 131072 stream > stream-128k.csv
./boost 24 350 1000 524288 stream > stream-512k.csv
./boost 24 550 1000 131072 stream > stream-slower-sampler.csv
./boost 24 350 1000 131072 pulse > pulse-128k.csv
python3 analyze.py stream-128k.csv stream-512k.csv stream-slower-sampler.csv pulse-128k.csv
```

Arguments are trials, target sample spacing in microseconds, minimum idle duration in milliseconds, GPU threads per dispatch, and mode. Close GPU-heavy workloads and record AC or battery, power mode, display connection and any existing cap. Preserve the per-trial output even when a trial misses the idle criterion. The analyzer uses Python 3.9+ and can read the four bundled gzip traces directly. With Matplotlib installed, regenerate the published figure using:

```sh
python3 analyze.py stream-128k.csv.gz stream-512k.csv.gz pulse-128k.csv.gz --plot gpu-ramp.png
```

The gzip files contain the original residency counters and host times relative to each trial’s commit. `summary.json` contains the complete per-state output. The test and analysis code are `boost.m` and `analyze.py`.
