#!/usr/bin/env python3
"""Summarize and plot GPUPH residency traces from boost.m."""
import argparse
import csv
import gzip
import itertools
import json
import statistics
from dataclasses import dataclass

FRAME_MS = 1000 / 120
STATES = ["OFF"] + [f"P{i}" for i in range(1, 16)]
LABELS = {
    "stream-128k": "Stream, 131,072 threads",
    "stream-512k": "Stream, 524,288 threads",
    "stream-slower-sampler": "Stream, 131,072 threads, slower sampling",
    "pulse-128k": "Single dispatch, 131,072 threads",
}


@dataclass
class Trial:
    gpu_start_ms: float
    first_done_ms: float
    last_done_ms: float
    windows: list

    @property
    def idle(self):
        baseline = [counts for start, end, counts in self.windows if -4 <= start < end <= 0]
        total = sum(sum(counts.values()) for counts in baseline)
        return total > 0 and sum(counts["OFF"] for counts in baseline) / total >= .95


def read_trials(path):
    read = gzip.open if str(path).endswith(".gz") else open
    with read(path, "rt", newline="") as file:
        rows = csv.DictReader(file)
        for trial_id, group in itertools.groupby(rows, key=lambda row: int(row["trial"])):
            previous = None
            windows = []
            for _, sub in itertools.groupby(group, key=lambda row: int(row["sample"])):
                sample = list(sub)
                row = sample[0]
                commit = float(row["commit_s"])
                end = (float(row["read_end_s"]) - commit) * 1000
                ticks = {item["state"]: int(item["ticks"]) for item in sample}
                if list(ticks) != STATES:
                    raise ValueError(f"Unexpected GPUPH state labels in trial {trial_id}")
                if previous is not None:
                    start, prior_ticks = previous
                    counts = {state: ticks[state] - prior_ticks[state] for state in STATES}
                    if end <= start or any(delta < 0 for delta in counts.values()):
                        raise ValueError(f"Invalid counter progression in trial {trial_id}")
                    windows.append((start, end, counts))
                previous = end, ticks
            yield Trial(*[(float(row[key]) - commit) * 1000 for key in
                           ("gpu_start_s", "first_gpu_end_s", "last_gpu_end_s")], windows)


def first_state(trial, state):
    for start, end, counts in trial.windows:
        if 0 < end and start < trial.last_done_ms and counts[state] > 0:
            return [max(0, start), end]
    return None


def summary(trials):
    idle = [trial for trial in trials if trial.idle]
    if not idle:
        raise ValueError("No GPU-idle trials met the baseline filter")

    def series(values):
        return [round(number, 3) for number in (statistics.median(values), min(values), max(values))]

    states = {}
    for state in STATES[1:]:
        intervals = [interval for trial in idle if (interval := first_state(trial, state))]
        observations = [end for _, end in intervals]
        states[state] = {
            "observed_trials": len(intervals),
            "reported_by_8_33_ms": sum(end <= FRAME_MS for end in observations),
            "first_read_end_ms_median_min_max": series(observations) if observations else None,
        }

    late = [counts for trial in idle for start, end, counts in trial.windows if 60 <= start < end <= 75]
    sample_gaps = [end-start for trial in idle for start, end, _ in trial.windows if 0 <= start < end <= 25]
    totals = [sum(counts.values()) for counts in late]
    return {
        "trials": len(trials),
        "idle_trials": len(idle),
        "gpu_start_ms_median_min_max": series([trial.gpu_start_ms for trial in idle]),
        "first_completion_ms_median_min_max": series([trial.first_done_ms for trial in idle]),
        "first_completion_by_8_33_ms": sum(trial.first_done_ms <= FRAME_MS for trial in idle),
        "read_spacing_ms_median_min_max": series(sample_gaps),
        "p13_late_tick_fraction": round(sum(counts["P13"] for counts in late) / sum(totals), 4) if sum(totals) else None,
        "states": states,
    }


def figure(datasets, path):
    import matplotlib.pyplot as plt
    import numpy as np

    states = STATES[:14]
    bins = np.linspace(-2, 25, 109)
    fig, axes = plt.subplots(len(datasets), 1, figsize=(11, 3.15 * len(datasets)), sharex=True, layout="constrained")
    for ax, (title, trials) in zip(np.atleast_1d(axes), datasets):
        weights = np.zeros((len(states), len(bins)-1))
        denominators = np.zeros(len(bins)-1)
        idle = [trial for trial in trials if trial.idle]
        for trial in idle:
            for start, end, counts in trial.windows:
                total = sum(counts.values())
                if not total:
                    continue
                overlap = np.maximum(0, np.minimum(end,bins[1:])-np.maximum(start,bins[:-1]))
                weights += np.array([counts[state]/total for state in states])[:,None] * overlap
                denominators += overlap
        occupancy = np.divide(weights, denominators, out=np.zeros_like(weights), where=denominators != 0)
        insufficient = denominators < .80 * len(idle) * np.diff(bins)
        occupancy = np.ma.array(occupancy, mask=np.broadcast_to(insufficient, occupancy.shape))
        ax.set_facecolor("#ededed")
        image = ax.pcolormesh(bins, np.arange(len(states)+1)-.5, occupancy, cmap="Blues", vmin=0, vmax=1)
        ax.set_yticks(range(len(states)), states, fontsize=8)
        ax.set_title(f"{title}  ·  {len(idle)} GPU-idle trials", loc="left", fontsize=11, fontweight="bold")
        ax.axvline(0, color="#3f5062", linewidth=1, linestyle=":")
        ax.axvline(FRAME_MS, color="#a32128", linewidth=1.5, linestyle="--")
        first_done = statistics.median(trial.first_done_ms for trial in idle)
        ax.axvline(first_done, color="#128061", linewidth=1.5)
        ax.text(FRAME_MS+.3, 12.3, "8.33 ms", color="#a32128", fontsize=8)
        ax.text(first_done+.25, 10.7, "Median first completion", color="#128061", fontsize=8)
        ax.spines[["top", "right"]].set_visible(False)
        ax.set_xlim(bins[0], bins[-1])
    fig.colorbar(image, ax=np.atleast_1d(axes), label="Fraction of sampled residency")
    np.atleast_1d(axes)[-1].set_xlabel("Milliseconds from Metal commit  ·  dotted line")
    fig.suptitle("M5 Pro GPU performance-state ramp", fontsize=16, fontweight="bold")
    fig.savefig(path, dpi=170, facecolor="white")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("traces", nargs="+")
    parser.add_argument("--plot", help="Save a PNG (requires matplotlib)")
    args = parser.parse_args()
    datasets = {path: list(read_trials(path)) for path in args.traces}
    print(json.dumps({path: summary(trials) for path, trials in datasets.items()}, indent=2))
    if args.plot:
        named = [(path.rsplit("/",1)[-1].split(".csv")[0], trials) for path, trials in datasets.items()]
        figure([(LABELS.get(name, name), trials) for name, trials in named], args.plot)


if __name__ == "__main__":
    main()
