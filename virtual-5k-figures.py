#!/usr/bin/env python3
"""Render plain-language companion charts from virtual-5k-summary.json."""
import json
from pathlib import Path
from statistics import median

import matplotlib.pyplot as plt
from matplotlib.ticker import MultipleLocator

data = json.loads(Path("virtual-5k-summary.json").read_text())
metal = data["metal"]["virtual-5k"]
regular = data["web"]["display-rate"]["sites"]
extra = data["web_followup"]
green, blue, gray, red = "#147860", "#3268a8", "#6c788d", "#ad3835"
plt.rcParams.update({"font.family":"DejaVu Sans","font.size":12,
                     "axes.spines.top":False,"axes.spines.right":False,
                     "axes.spines.left":False,"axes.spines.bottom":False,
                     "text.color":"#18263b","xtick.color":"#526276","ytick.color":"#18263b"})

def frame(title, subtitle, height):
    fig, ax = plt.subplots(figsize=(10.6,height))
    fig.subplots_adjust(left=.31,right=.91,bottom=.15,top=.73)
    fig.text(.045,.925,title,fontsize=21,fontweight="bold")
    fig.text(.045,.835,subtitle,fontsize=11,color="#526276")
    ax.tick_params(axis="both",length=0,pad=8)
    ax.grid(axis="x",color="#e0e6ec")
    ax.set_axisbelow(True)
    return fig, ax

def save(fig,name):
    fig.savefig(name,dpi=160,facecolor="white")
    plt.close(fig)

fig,ax = frame("How much time did the GPU have to spare?",
              "M5 Pro · Stock GPU settings · BetterDisplay virtual 5K at fixed 120 Hz", 4.1)
limit = 1000/120
pulse = metal["pulse-128k"]["first_completion_ms_median_min_max"][0]
worst = max(v["first_completion_ms_median_min_max"][2] for v in metal.values())
p13 = metal["stream-128k"]["states"]["P13"]["first_read_end_ms_median_min_max"][0]
ax.axvspan(0,limit,color="#edf6f3",zorder=0)
ax.axvline(limit,color=red,linestyle="--",linewidth=1.8)
ax.text(limit+.25,2.52,"8.33 ms refresh interval",color=red,fontsize=10)
for i,(v,c) in enumerate(zip([pulse,worst,p13],[green,green,gray])):
    ax.barh(2-i,v,color=c,height=.43)
    ax.text(v+.22,2-i,f"{v:.2f} ms",va="center",fontweight="bold",fontsize=11)
ax.set_yticks([2,1,0],["Short dispatch, median","Slowest first dispatch","P13, median first observed"])
ax.set_xlim(0,20)
ax.set_xlabel("Milliseconds after the workload was submitted")
ax.xaxis.set_major_locator(MultipleLocator(4))
save(fig,"virtual-5k-deadline.png")

gut = extra["gutenberg"]["sites"]["Project Gutenberg"]
mdn = extra["mdn"]["sites"]["MDN JavaScript modules"]
pages = [
    ("Project Gutenberg",gut),
    ("NASA Webb gallery",regular["NASA Webb Image Galleries"]),
    ("Apple Studio Display XDR",regular["Apple Studio Display XDR"]),
    ("Wikipedia",regular["Wikipedia"]),
    ("MDN JavaScript modules",mdn),
]
fig,ax = frame("Three websites sustained 120 Hz",
               "Median JavaScript callback rate during scripted scrolling · WebKit display-rate setting enabled",4.6)
ax.axvline(120,color=red,linestyle="--",linewidth=1.7)
ax.text(120,4.55,"120 Hz target",ha="right",color=red,fontsize=10)
for y,(label,trials) in zip(range(4,-1,-1),pages):
    rate=median(t["rate_hz"] for t in trials)
    ax.barh(y,rate,color=green if rate>=119 else blue,height=.49)
    ax.text(rate+1.4,y,f"{rate:.0f} Hz",va="center",fontsize=11,fontweight="bold")
ax.set_yticks(range(4,-1,-1),[name for name,_ in pages])
ax.set_xlim(0,131)
ax.set_xlabel("Callbacks per second · 3 runs per site")
ax.xaxis.set_major_locator(MultipleLocator(30))
save(fig,"virtual-5k-sites.png")

fig,ax = frame("Scrolling started near 120 Hz",
               "First 12 callback gaps per scroll trial · 3 runs per site",4.0)
ax.axvspan(7,10,color="#eef7f2")
ax.axvline(1000/120,color=red,linestyle="--",linewidth=1.7)
ax.set_ylim(-.45,2.65)
ax.text(8.48,2.36,"8.33 ms target",color=red,fontsize=10)
for y,(_,trials) in zip(range(2,-1,-1),pages[:3]):
    gaps=[v for trial in trials for v in trial["first_12_intervals_ms"]]
    for gap in sorted(set(gaps)):
        ax.scatter(gap,y,s=20+10*gaps.count(gap),color=green,edgecolor="white",linewidth=.8,alpha=.85)
ax.set_yticks(range(2,-1,-1),[name for name,_ in pages[:3]])
ax.set_xlim(5,13)
ax.set_xlabel("Callback gap in milliseconds · larger dots represent more observations")
ax.xaxis.set_major_locator(MultipleLocator(1))
save(fig,"virtual-5k-scroll-start.png")
