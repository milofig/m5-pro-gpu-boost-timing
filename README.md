# Can the M5 Pro keep up with 5K at 120 Hz?

December 4, 2026 · Apple M5 Pro (Mac17,9, 18 CPU cores and 20 GPU cores) · macOS 27.2.1 (26B131)

## Results in brief

**All 96 first Metal dispatches finished within one 8.33 ms refresh interval** with a fixed 5K/120 Hz virtual display active. The isolated dispatch finished in **1.34 ms median**, and the slowest first dispatch took **5.37 ms**. In the primary sustained stream, the counter first reported P13 at **16.95 ms median**.

With WebKit’s 60 fps preference disabled, **Project Gutenberg, NASA’s Webb gallery, and Apple’s Studio Display XDR page** sustained about **120 callbacks per second** during scripted scrolling. The first 12 callback gaps were **7–10 ms** in all nine runs across those three pages.

![All first Metal dispatches completed before the 8.33 ms refresh interval](virtual-5k-deadline.png)

## Charts for the demo

- [Website callback rates versus 120 Hz](virtual-5k-sites.png)
- [Callback spacing at the start of a scroll](virtual-5k-scroll-start.png)

## Metal timing

BetterDisplay 5.3.3 created an unmirrored 5120 × 2880 desktop at fixed 120 Hz. Core Graphics confirmed the pixel dimensions and mode. AppKit reported matching minimum and maximum refresh intervals of 8.33 ms, and the target intervals of its display link had an 8.333 ms median before the Metal trials. The 120 Hz mode was still present afterward.

The virtual screen was an extended desktop and the built-in screen stayed online. The Mac ran on AC power with a stock 95.005 W GPU ceiling. Metal timestamps measure from host submission to first GPU completion. The read-only IOReport `GPUPH` residency counter shows when performance states were first reported. The primary stream targeted one read every 350 µs. Each workload ran 24 trials after an idle gate.

The earlier built-in-only run is a baseline. It used the same workload and also completed 96/96 first dispatches within 8.33 ms. The isolated dispatch took 1.44 ms median, and the slowest first dispatch was 5.18 ms. The two configurations were tested serially.

| Workload | Built-in first completion, median | Virtual 5K first completion, median | Virtual 5K first completion, range | Virtual 5K under 8.33 ms |
| --- | ---: | ---: | ---: | ---: |
| 131,072-thread stream | 1.50 ms | 1.58 ms | 0.86–3.59 ms | 24/24 |
| 524,288-thread stream | 2.95 ms | 3.31 ms | 1.06–5.37 ms | 24/24 |
| 131,072-thread stream, slower sampling | 1.61 ms | 2.47 ms | 1.02–3.40 ms | 24/24 |
| Single 131,072-thread dispatch | 1.44 ms | 1.34 ms | 0.44–4.17 ms | 24/24 |

![M5 Pro GPU ramp with the built-in screen alone and with the virtual screen connected](virtual-5k-ramp.png)

## Website scrolling

A separate WebKit test window filled the virtual screen at 5120 × 2880 CSS pixels with device pixel ratio 1. The harness used a fresh, nonpersistent web view per site, waited 2.5 seconds after navigation, then drove about 1,650 CSS pixels down and back over 4.8 seconds using `requestAnimationFrame`. It repeated the scroll three times per site. Each trace records callback timestamps, actual scroll offsets, viewport, image and video element counts, and a coarse check for active video.

Two WebKit settings were tested. The default condition retains WebKit’s normal frame-rate preference. The display-rate condition explicitly disables and reads back the internal **Prefer Page Rendering Updates near 60fps** feature flag for each in-memory `WKWebView` before loading the site. WebKit was build 22625.2.8.11.9. This is a change to the test harness alone. [WebKit’s preference definition](https://github.com/WebKit/WebKit/blob/main/Source/WTF/Scripts/Preferences/UnifiedWebPreferences.yaml)

| Site | Content | Default callback rate, median | Display-rate callback rate, median | Display-rate callback interval, median p95 | Display-rate gaps over 12.5 ms, median |
| --- | --- | ---: | ---: | ---: | ---: |
| Wikipedia | Long text and inline images | 60.0 Hz | 80.2 Hz | 24 ms | 40.3% |
| NASA Webb Image Galleries | Image gallery | 60.0 Hz | 120.0 Hz | 9 ms | 0.0% |
| Apple Studio Display XDR | Product layout, images and video elements | 60.0 Hz | 120.0 Hz | 9 ms | 0.2% |

The web metric is the cadence of JavaScript callbacks during scripted scrolling. The 12.5 ms threshold is 1.5 nominal refresh intervals. It flags long callback gaps that can include browser and OS delays. Measuring displayed drops requires presentation data. WebKit’s callback timestamps were quantized to milliseconds. The harness also sampled display-wide framebuffer update times, which cannot attribute a given update to a page. Live pages, cache state and video playback varied. The content labels describe the pages qualitatively.

### Text-heavy follow-up and scroll onset

With the display-rate preference enabled, [Project Gutenberg’s *Pride and Prejudice*](https://www.gutenberg.org/cache/epub/1342/pg1342-images.html) reached **120.0 Hz** median across three trials, with a 9 ms median p95 callback interval. [MDN’s JavaScript modules guide](https://developer.mozilla.org/en-US/docs/Web/JavaScript/Guide/Modules) reached **61.6 Hz** median, with a 31 ms median p95 interval. In all nine display-rate trials across Project Gutenberg, NASA and Apple, the first twelve callback gaps of each scroll were 7–10 ms.

The separate Wikipedia diagnostic interleaved three runs per condition. Median callback rates were **120.0 Hz idle**, **85.2 Hz while scrolling with only one midpoint position read** and **85.8 Hz with a position read on every callback**. The slowdown was associated with scrolling on this page and persisted when frequent readback was removed. These measurements do not identify the work responsible for the extra time.

## Interpretation

The synthetic dispatch results show that the M5 Pro can complete the tested work within the 120 Hz interval while a virtual 5K display is active. With the display-rate setting enabled, the text-only book, image gallery and product page reached 120 Hz JavaScript callbacks. Wikipedia and MDN had lower rates under the same display configuration. Locating the bottleneck would require tracing the browser and display pipeline on an affected physical setup. The virtual screen bypasses the physical display connection and scanout. Scripted scroll also differs from trackpad gestures and compositor-driven scrolling.

## Reproduce

1. In BetterDisplay, create an unmirrored 16:9 virtual screen named **GPU Ramp Test 5K**. Enable a custom 5120 × 2880 resolution and enter 120 Hz as the only custom refresh rate. Select the 5120 × 2880 mode with scaling off. The built-in screen stays active. [BetterDisplay virtual screen guide](https://betterdisplay.pro/guide/interface-reference/settings/displays/virtual-screen/)
2. Build and run the four Metal conditions with the virtual screen connected. Run Metal and website tests separately.

```sh
xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc \
  -framework Foundation -framework Metal -lIOReport boost.m -o boost
./boost 24 350 1000 131072 stream | gzip -n > virtual-5k-stream-128k.csv.gz
./boost 24 350 1000 524288 stream | gzip -n > virtual-5k-stream-512k.csv.gz
./boost 24 550 1000 131072 stream | gzip -n > virtual-5k-stream-slower-sampler.csv.gz
./boost 24 350 1000 131072 pulse | gzip -n > virtual-5k-pulse-128k.csv.gz
```

3. Build and run the website probe. It verifies the display dimensions and refresh rate before measuring.

```sh
xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc -c wk-refresh.m -o wk-refresh.o
xcrun swiftc -O -swift-version 5 -import-objc-header wk-refresh.h web-scroll.swift wk-refresh.o -o web-scroll
./web-scroll 'GPU Ramp Test 5K' --cadence-only
./web-scroll 'GPU Ramp Test 5K' | gzip -n > virtual-5k-web-default.jsonl.gz
./web-scroll 'GPU Ramp Test 5K' --display-rate | gzip -n > virtual-5k-web-display-rate.jsonl.gz
./web-scroll 'GPU Ramp Test 5K' --display-rate --plain-text | gzip -n > virtual-5k-web-gutenberg.jsonl.gz
./web-scroll 'GPU Ramp Test 5K' --display-rate --alternate | gzip -n > virtual-5k-web-mdn.jsonl.gz
./web-scroll 'GPU Ramp Test 5K' --display-rate --diagnose | gzip -n > virtual-5k-web-wikipedia-diagnostic.jsonl.gz
python3 virtual-5k-analysis.py > virtual-5k-summary.json
```

To regenerate the plot, add `--plot virtual-5k-ramp.png` with Matplotlib installed. The original and follow-up traces must be in the working directory. The WebKit override uses private selectors that may change across system releases. The program stops if it cannot verify the setting.

Run `python3 virtual-5k-figures.py` with Matplotlib installed to regenerate the three demo charts from `virtual-5k-summary.json`.
