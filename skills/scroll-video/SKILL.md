---
name: scroll-video
description: Render a smooth, frame-perfect scroll video of a deployed web page (a landing page, an annual recap, a scrollytelling story) by stepping the page frame by frame in headless Chrome with a virtual clock, instead of screen-recording it. Whole page by default; a section range, pace and framing as parameters. Use when asked for a scroll video, a scroll-through, a scrolling capture or a page walkthrough MP4, when a screen recording of a page looks laggy or drops frames, or when a scroll recording must start or end on a specific section. Also covers reframing (viewport and output size), continuity checks, and compressing the result to a VMAF target. Not for clicking through UI or recording interactions beyond scrolling.
argument-hint: "<url>, and the sections it starts and ends on if not the whole page"
---

# Scroll video

A screen recording of a scrolling page stutters because render cost and capture cost compete for the same frames. This skill removes the clock: the page only advances when the script ticks it, one scroll step and one 1/60 s tick per output frame, so a slow render costs time, never a frame. The output is a 60 fps H.264 that is smooth by construction, and the same arguments produce the same video every run.

`scripts/scroll-capture.mjs` (Node 22+, no dependencies; Google Chrome and ffmpeg installed) drives Chrome over the DevTools protocol. Chrome binds a local debugging port, which the Bash sandbox denies: run `hero`, `probe` and `capture` with the sandbox off.

## 1. Pick the run shape

```
Whole page at one pace (the default)        → --url <page>, nothing else
Part of the page                             → add --from / --to: a CSS selector, a pixel offset, top or bottom
A different pace or holds                    → --speed (px/s on a 1080 px viewport), --hold-start, --hold-end
A different framing                          → --width / --height (CSS px) and --scale (output = CSS × scale)
Pace that must change per section            → a plan file (§3); flags still override its fields
```

A plan file is needed only when one pace cannot serve the whole range: a pinned track that scrubs a story, a counter that needs 2.4 s on screen, a hero whose entrance the start hold must cover. §2 is how you find out. Everything else runs from flags.

`--to <selector>` ends with that section centred when it fits in 1.5 viewports, and with its top at the top of the frame when it is taller. `--from <selector>` starts at the section's top; entrances the jump triggers play during the start hold, and states above the start are whatever the page shows after a jump there. With a plan, `--from`/`--to` keep the plan's pace inside the new range and put the default eases at its edges; a `--to` past the plan's end keeps the plan's final ease in the middle, so extend the plan instead.

## 2. Read the page's motion before running

Grep the page's source (or its scripts in DevTools) for the four things that decide whether flags are enough. None can be seen in a screenshot:

| Look for | Why it matters |
| --- | --- |
| `IntersectionObserver`, `useInView`, "once", counters started by `performance.now()` | **One-shot states never replay.** The capture reaches them in document order on the run itself. Never pre-warm by scrolling the page first: the counter fires, the reveal class sticks, and the video shows the end state. |
| Timed effects (a counter that runs 2.4 s, a canvas frame sequence, a typewriter) | The section that triggers them must stay on screen at least that long. At the default pace a screen passes in ~2 s: slow that section in a plan, or the effect ends off-screen. |
| `scroll-behavior: smooth` on `html` | `scrollTo` animates instead of jumping; the script passes `behavior: 'instant'` and the probe reports `smoothScroll: true`. |
| Sticky or pinned tracks (`position: sticky` sections taller than the viewport) | A pinned section scrubs with scroll, so its pace is the pace of its story: 25–30 % below transitional sections, which needs a plan. |

The script forces every image eager and waits for network idle before the first frame, blocks analytics and pixels, and uses a real UA with the `AutomationControlled` flag off so bot walls let it through. A document status of 403 is a WAF: the script stops rather than capturing an error page.

## 3. The plan file (only when §2 says so)

Copy `examples/scrollytelling.plan.mjs` next to the output (never only in a scratch directory, which gets cleared) and fill in `url`, `viewport`, `anchors` and `plan(g, env)`:

- **`anchors`**: the sections the pace depends on. A string is a CSS selector; `{ expr: "…" }` is page-side JavaScript returning an element, for sections without an id. The probe prints each anchor's `top` and `height` and fails on a missing one.
- **`plan(g, env)`** returns `{ holdStart, holdEnd, yStart?, yEnd, points }`. `points` is `[[y, pxPerSecond], …]`, the speed as a piecewise-linear function of scroll offset, which the script integrates into a position per frame; `y` must increase from point to point (the script refuses a plan where it does not, since a geometry-derived point can land before its predecessor at another viewport). Tune speeds for a 1080 px viewport and multiply by `env.K` (= H / 1080), so the pace is per screen and survives a reframe.

Reference pace on a 1080 px viewport: transitional sections 560–620 px/s (the default is 560), pinned or sticky sections 430–520 px/s, the last 500 px ease from 560 to 150 to 60. Speeds below 60 px/s are raised to 60 by the script: below 1 px per frame the integer scroll offset repeats and the duplicate frame reads as a stutter, so an ease never ends at 0. `holdStart` 1.6 s (the hero's own entrance plays during it) and `holdEnd` 3.0 s (the last screen has to be read). Full pages run long: 13 000 px at the default pace is ~35 s, so most deliverables are a `--to` range or a faster `--speed`.

## 4. Hero, probe, capture

```bash
node scripts/scroll-capture.mjs --url <page> [--from …] [--to …] --mode hero --work <workdir>
node scripts/scroll-capture.mjs --url <page> [--from …] [--to …] --mode probe --work <workdir>
node scripts/scroll-capture.mjs --url <page> [--from …] [--to …] --mode capture --out <name>.mp4 --work <workdir>
```

Always `hero` first: it writes the first frame as a PNG in seconds, and that frame is where framing is judged (default `1280×720 @ 1.5` → 1920×1080; on a hero laid out for laptops it keeps the illustration beside the title, where 1920 CSS px spreads them apart). Change `--width/--height/--scale` until it is right, then keep those flags on every later run.

`probe` runs the plan without encoding and saves every 30th frame to `<workdir>/frames/`; `capture` encodes (x264 CRF 17, the master) and saves every 120th. Both print the resolved range (`yStart`, `yEnd` of the page's maximum), travel and total seconds and the frame count, and write a sidecar (`<out>.mp4.plan.json`, or `<workdir>/probe.plan.json`) with the holds, points and geometry the checks read. `--frames N` caps a run for a smoke test.

Read the probe's frames before capturing (`scripts/contact-sheet.sh <workdir>/frames sheet.png`): every one-shot state fired at the right time (a counter landed before its section leaves, a reveal visible), and the last frame is the screen asked for. A capture of an unchecked range costs its 4–5 minutes and a review round.

## 5. Verify the video, not the log

A capture that ran without errors can still stall. Run both and look at both:

```bash
scripts/verify-continuity.sh <name>.mp4
scripts/contact-sheet.sh <name>.mp4 sheet.png 24 6
```

- `verify-continuity.sh` computes the luma difference between consecutive frames (`tblend` + `signalstats`) and lists the frames inside the scroll window that repeat: a difference under 0.05, or under 20 % of the median of the 30 frames around it (a re-encoded duplicate keeps ~0.1 of codec noise). A range in a transitional section is a stall or a duplicate: fix the pace (a speed under 60, a pre-warmed state). A range in a pinned section where nothing is meant to move (a canvas that repaints only on a frame-index change) is a genuine still: say so when you hand over, with the timestamps.
- The contact sheet is checked by eye against the page: start frame, each section, end frame. A frame that is blank, half-loaded or in a wrong state is a range or pace problem, however clean the numbers.

Never judge smoothness by watching the video: a 60 fps player on a loaded machine drops frames of its own, which is the problem this skill exists to avoid.

## 6. Deliver

Keep the master (CRF 17) beside the flags or plan that made it. When a smaller file is wanted, `scripts/compress.sh <master>.mp4 <name>-compressed.mp4 90` binary-searches the CRF for the largest value whose VMAF mean against the master stays at or above 90 (the bar the user set: "not less than 90 % of the original"), x264 veryslow, and prints the ladder. Report both sizes and the VMAF with the files. H.264 is the default for compatibility; name HEVC or AV1 as an option only if the user asks for smaller still.

Copy to the user's download folder only when asked (that write also needs the sandbox off).

## Failures and recovery

- **`chrome exited` / `SingletonLock`**: a crashed run left Chrome holding the profile in `<workdir>/chrome-profile`. The script deletes the lock files on start; if Chrome still refuses, kill the processes whose command line contains that `user-data-dir` and rerun.
- **`document returned 403`**: the WAF rejected the request. Check the UA and `AutomationControlled` flag are intact in the script; test the URL in the built-in browser pane.
- **`anchors not found`**: the selector or expression matched nothing at this viewport (a section may be hidden on narrow widths). Fix it against the probe's geometry.
- **`nothing to scroll`**: `--from` is at or past `--to`, or the page is shorter than the viewport. The message prints the page's maximum offset.
- **`network idle false`**: something kept streaming for 60 s (a video, a polling request). Add its host to `blockUrls` in a plan, or accept that it will not be in the capture.
- **The plan file was written in a scratch directory and is gone**: regenerate it from the example and the sidecar JSON, which records the geometry and points used.
