import AppKit
import CoreGraphics
import QuartzCore
import WebKit

@MainActor
final class Probe: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    private let displayName = CommandLine.arguments.dropFirst().first ?? "GPU Ramp Test 5K"
    private let prefer120 = CommandLine.arguments.contains("--display-rate")
    private let diagnose = CommandLine.arguments.contains("--diagnose")
    private let cadenceOnly = CommandLine.arguments.contains("--cadence-only")
    private var window: NSWindow?
    private var web: WKWebView?
    private var link: CADisplayLink?
    private var display: NSScreen?
    private var targetID: CGDirectDisplayID = 0
    private var displayTimes = [Double]()
    private var updateTimes = [Double]()
    private var current = 0
    private var generation = 0
    private let pages = CommandLine.arguments.contains("--plain-text") ? [
        ("Project Gutenberg", "https://www.gutenberg.org/cache/epub/1342/pg1342-images.html")
    ] : CommandLine.arguments.contains("--alternate") ? [
        ("MDN JavaScript modules", "https://developer.mozilla.org/en-US/docs/Web/JavaScript/Guide/Modules")
    ] : [
        ("Wikipedia", "https://en.wikipedia.org/wiki/Apple_Inc."),
        ("NASA Webb Image Galleries", "https://science.nasa.gov/mission/webb/multimedia/images/"),
        ("Apple Studio Display XDR", "https://www.apple.com/studio-display-xdr/")
    ]

    func emit(_ value: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else {
            fputs("JSON encoding failed\n", stderr)
            exit(1)
        }
        print(line)
        fflush(stdout)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let screen = NSScreen.screens.first(where: { $0.localizedName == displayName }),
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32,
              let mode = CGDisplayCopyDisplayMode(id) else {
            fputs("Requested display is unavailable\n",stderr)
            exit(1)
        }
        let refresh = mode.refreshRate
        display = screen
        targetID = id
        emit(["type": "display", "name": displayName, "pixels": [mode.pixelWidth,mode.pixelHeight],
              "logical": [mode.width,mode.height], "refreshHz": refresh,
              "maxFramesPerSecond": screen.maximumFramesPerSecond,
              "minRefreshMs": screen.minimumRefreshInterval*1000, "maxRefreshMs": screen.maximumRefreshInterval*1000,
              "updateGranularityMs": screen.displayUpdateGranularity*1000,
              "mirror": CGDisplayIsInMirrorSet(id) != 0, "internal": CGDisplayIsBuiltin(id) != 0,
              "displayRateRequested": prefer120])
        guard mode.pixelWidth == 5120, mode.pixelHeight == 2880, abs(refresh-120) < 0.01,
              CGDisplayIsInMirrorSet(id) == 0 else {
            fputs("Display must be unmirrored 5120 x 2880 at 120 Hz\n",stderr)
            exit(1)
        }
        let frame = screen.frame
        let win = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.setFrame(frame, display: false)
        win.isReleasedWhenClosed = false
        win.collectionBehavior = [.canJoinAllSpaces]
        win.backgroundColor = .black
        win.orderFrontRegardless()
        window = win
        guard onTarget else {
            fputs("Test window appeared on the wrong screen\n",stderr)
            exit(1)
        }
        let displayLink = screen.displayLink(target: self, selector: #selector(tick(_:)))
        displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
        displayLink.add(to: .main, forMode: .common)
        link = displayLink
        DispatchQueue.main.asyncAfter(deadline: .now()+2.5) {
            self.emit(self.cadence(type: "display-cadence"))
            if self.cadenceOnly {
                self.finish()
            } else {
                self.loadPage()
            }
        }
    }

    private var onTarget: Bool {
        guard let screenID = window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32,
              let mode = CGDisplayCopyDisplayMode(screenID) else { return false }
        return screenID == targetID && mode.pixelWidth == 5120 && mode.pixelHeight == 2880 && abs(mode.refreshRate-120) < 0.01
    }

    @objc func tick(_ displayLink: CADisplayLink) {
        displayTimes.append(displayLink.targetTimestamp)
        if let updated = display?.lastDisplayUpdateTimestamp, updated > (updateTimes.last ?? 0) {
            updateTimes.append(updated)
        }
    }

    private func cadence(type: String) -> [String: Any] {
        let vsync = zip(displayTimes,displayTimes.dropFirst()).map { ($1-$0)*1000 }
        let updates = zip(updateTimes,updateTimes.dropFirst()).map { ($1-$0)*1000 }
        displayTimes.removeAll(keepingCapacity: true)
        updateTimes.removeAll(keepingCapacity: true)
        return ["type": type,"displayLinkIntervalsMs": vsync,"framebufferUpdateIntervalsMs": updates]
    }

    private func loadPage() {
        guard current < (diagnose ? 1 : pages.count) else { finish(); return }
        generation += 1
        let load = generation
        let page = pages[current]
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        if prefer120 && preferDisplayRate(config.preferences) == 0 {
            emit(["type":"error","page":page.0,"error":"WebKit 60 FPS preference is not accessible"])
            finish(1)
            return
        }
        let view = WKWebView(frame: window?.contentLayoutRect ?? .zero, configuration: config)
        view.navigationDelegate = self
        window?.contentView = view
        web = view
        view.load(URLRequest(url:URL(string:page.1)!))
        DispatchQueue.main.asyncAfter(deadline: .now()+(diagnose ? 90 : 45)) {
            if load == self.generation { self.failPage("Navigation or scroll timed out") }
        }
    }

    private func failPage(_ reason: String) {
        guard current < pages.count else { return }
        emit(["type":"error","page":pages[current].0,"error":reason])
        current += 1
        loadPage()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView === web { failPage(error.localizedDescription) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if webView === web { failPage(error.localizedDescription) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === web else { return }
        let load = generation
        DispatchQueue.main.asyncAfter(deadline: .now()+2.5) {
            guard load == self.generation else { return }
            self.scrollTrial(1)
        }
    }

    private func scrollTrial(_ trial: Int) {
        guard let web, current < pages.count, onTarget else {
            fputs("5K/120 display mode changed during the site test\n",stderr)
            exit(1)
        }
        let load = generation
        let page = pages[current]
        let probeModes = ["idle", "scroll-write", "scroll-readback"]
        let probeMode = diagnose ? probeModes[(trial-1) % probeModes.count] : "scroll-readback"
        _ = cadence(type: "reset")
        Task {
            do {
                let value = try await web.callAsyncJavaScript("""
            const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
            const frame = () => new Promise(resolve => requestAnimationFrame(resolve));
            const root = document.scrollingElement;
            if (!root) throw new Error("No document scroller");
            const startY = Math.min(100, Math.max(0, root.scrollHeight - innerHeight));
            window.scrollTo({top:startY,behavior:"instant"});
            await sleep(800);
            const period = mode === "idle" ? 2400 : 4800;
            const times = [], offsets = [];
            const max = Math.min(1750, root.scrollHeight - innerHeight);
            if (max < 350) throw new Error("Page has insufficient scroll extent");
            let anchor = await frame(), dt = 0, playingVideoSamples = 0;
            while (dt < period) {
                const ts = await frame();
                dt = ts - anchor;
                const phase = Math.min(1,dt/period);
                const offset = startY + (max-startY) * (1-Math.abs(2*phase-1));
                if (mode !== "idle") window.scrollTo({top:offset,behavior:"instant"});
                times.push(dt);
                if (mode === "scroll-readback" ||
                    (mode === "scroll-write" && phase >= 0.50 && offsets.length === 0))
                    offsets.push(window.scrollY);
                if (mode === "scroll-readback" && times.length % 20 === 0 &&
                    Array.from(document.querySelectorAll("video")).some(video => !video.paused))
                    playingVideoSamples++;

            }
            return {url:location.origin+location.pathname,title:document.title,timesMs:times,offsets,
                    viewport:[innerWidth,innerHeight],dpr:devicePixelRatio,scrollHeight:root.scrollHeight,
                    images:document.images.length,video:document.querySelectorAll("video").length,
                    playingVideoSamples, canvas:document.querySelectorAll("canvas").length,
                    visibility:document.visibilityState};
            """, arguments: ["mode":probeMode], in: nil, contentWorld: .defaultClient)
                guard load == generation else { return }
                guard var output = value as? [String: Any], self.onTarget else {
                    self.failPage("Scroll data missing or display changed")
                    return
                }
                output["type"] = "scroll"
                output["page"] = page.0
                output["trial"] = trial
                output["probeMode"] = probeMode
                let sync = self.cadence(type: "scroll-cadence")
                output["displayLinkIntervalsMs"] = sync["displayLinkIntervalsMs"]
                output["framebufferUpdateIntervalsMs"] = sync["framebufferUpdateIntervalsMs"]
                self.emit(output)
                if trial < (diagnose ? 9 : 3) {
                    self.scrollTrial(trial + 1)
                } else {
                    self.current += 1
                    self.loadPage()
                }
            } catch {
                if load == generation { failPage(error.localizedDescription) }
            }
        }
    }

    private func finish(_ status: Int32 = 0) {
        link?.invalidate()
        window?.close()
        NSApp.stop(nil)
        exit(status)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let probe = Probe()
    app.delegate = probe
    app.run()
}
