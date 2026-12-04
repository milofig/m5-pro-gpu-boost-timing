#!/usr/bin/env python3
"""Compare the built-in GPU ramp with the virtual 5K ramp and summarize site traces."""
import argparse
import gzip
import json
import math
from collections import defaultdict
from pathlib import Path
from statistics import median

from analyze import figure, read_trials, summary

CONDITIONS = ("stream-128k", "stream-512k", "stream-slower-sampler", "pulse-128k")
WEB_FILES = {
    "default": "virtual-5k-web-default.jsonl.gz",
    "display-rate": "virtual-5k-web-display-rate.jsonl.gz",
}


def timings(values, threshold):
    if not values or min(values) <= 0:
        raise ValueError("Expected positive frame intervals")
    values = sorted(values)
    return {
        "intervals": len(values),
        "rate_hz": round(1000 * len(values) / sum(values), 2),
        "median_ms": round(median(values), 3),
        "p95_ms": round(values[math.ceil(.95*len(values))-1], 3),
        "over_threshold_percent": round(100*sum(x > threshold for x in values)/len(values), 2),
    }


def web_summary(path, expected_sites=3, diagnostic=False):
    pages = defaultdict(list)
    display = None
    with gzip.open(path, "rt") as stream:
        for line in stream:
            row = json.loads(line)
            if row["type"] == "display":
                display = row
            if row["type"] == "error":
                raise ValueError(row)
            if row["type"] != "scroll":
                continue
            if row["visibility"] != "visible":
                raise ValueError(f"{row['page']} was not visible")
            if not diagnostic and max(row["offsets"])-min(row["offsets"]) < 1000:
                raise ValueError(f"{row['page']} did not produce enough scroll movement")
            intervals = [end-start for start, end in zip(row["timesMs"],row["timesMs"][1:])]
            result = timings(intervals,12.5)
            result["trial"] = row["trial"]
            result["first_12_intervals_ms"] = intervals[:12]
            result["viewport"] = row["viewport"]
            result["device_pixel_ratio"] = row["dpr"]
            result["images"] = row["images"]
            result["videos"] = row["video"]
            result["playing_video_samples"] = row["playingVideoSamples"]
            result["display_link"] = timings(row["displayLinkIntervalsMs"],12.5)
            label = row["probeMode"] if diagnostic else row["page"]
            pages[label].append(result)
    if not display or display["pixels"] != [5120,2880] or display["refreshHz"] != 120:
        raise ValueError("Missing fixed 5K/120 display record")
    if len(pages) != expected_sites or any(len(trials) != 3 for trials in pages.values()):
        raise ValueError("Expected three trials on each of three sites")
    return {"display": display, "sites": pages}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--plot", help="Write the comparison chart as a PNG")
    args = parser.parse_args()
    datasets = {
        "built-in": {condition: list(read_trials(Path(condition + ".csv.gz"))) for condition in CONDITIONS},
        "virtual-5k": {
            condition: list(read_trials(Path("virtual-5k-" + condition + ".csv.gz")))
            for condition in CONDITIONS
        },
    }
    if any(len(trials) != 24 for target in datasets.values() for trials in target.values()):
        raise ValueError("Expected 24 attempts per Metal workload and display configuration")
    result = {
        "metal": {target: {condition: summary(trials) for condition, trials in target_data.items()}
                  for target, target_data in datasets.items()},
        "web": {mode: web_summary(path) for mode, path in WEB_FILES.items()},
        "web_followup": {
            "mdn": web_summary("virtual-5k-web-mdn.jsonl.gz", expected_sites=1),
            "gutenberg": web_summary("virtual-5k-web-gutenberg.jsonl.gz", expected_sites=1),
            "wikipedia_diagnostic": web_summary("virtual-5k-web-wikipedia-diagnostic.jsonl.gz", diagnostic=True),
        },
    }
    print(json.dumps(result,indent=2))
    if args.plot:
        figure([
            ("Built-in only, 131,072-thread stream", datasets["built-in"]["stream-128k"]),
            ("Virtual 5K/120 connected, 131,072-thread stream", datasets["virtual-5k"]["stream-128k"]),
        ], args.plot)


if __name__ == "__main__":
    main()
