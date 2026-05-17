# Screenshots Guide

Apple requires App Store screenshots in the **two largest iPhone display sizes** that exist for the iPhones currently being sold. As of this writing, those are:

| Display class | Resolution to upload | Example device |
|---|---|---|
| **6.9-inch** | 1320 × 2868 (portrait) | iPhone 16 Pro Max / 17 Pro Max |
| **6.5-inch** | 1284 × 2778 (portrait) | iPhone 14 Plus / older |

You need **at least 3 screenshots** per size, **up to 10**. They will be cropped to a 9:19.5 aspect ratio in the Store view. Apple now lets a single set of 6.9-inch screenshots automatically scale to all smaller iPhones, so realistically you only have to take **one set of 6.9-inch screenshots** for v1.

## What to capture (recommended order)

The first 3 screenshots are the ones almost everyone sees in search results. Make them count.

1. **The record screen, mid-recording.** Big REC badge, level meter active, timer reading something believable like `12:43`.
2. **A finished meeting's brief view.** Real-looking title, date, language, a populated Highlights / Action Items / Next Steps brief. (Pre-record a fake meeting beforehand so the content is realistic.)
3. **The meetings list.** 4–6 plausible past meetings — vary the titles, durations, languages.
4. (Optional) The Welcome screen.
5. (Optional) A screenshot of the share sheet showing transcript / summary export.

## How to take them

The fastest, cleanest way is to take them on a real iPhone:

1. Pre-populate the app with 4–6 fake meetings (record the same audio a few times in different lengths; rename them in the Files app if needed).
2. On the iPhone, open the app and navigate to each screen.
3. Press **Volume Up + Side button** to take a system screenshot.
4. AirDrop the resulting PNGs to your Mac.

Alternatively, run the app in Xcode's iPhone 16 Pro Max simulator and use **File → Save Screen** (⌘S) — but real-device screenshots tend to look more honest.

## Optional: framing in marketing chrome

If you want them to look polished (handset frame around the screenshot, marketing copy underneath), free tools that do this:

- [shotbot.io](https://app.shotbot.io) — free, works with Apple's exact device frames
- [previewed.app](https://previewed.app) — free for App Store sizes
- [screenshots.pro](https://screenshots.pro) — free tier

A simple, clean approach: 1 line of marketing copy at the top of each screenshot. Examples:

1. "Tap to record. Done."
2. "A clean transcript and brief, every time."
3. "All on your iPhone. Nothing leaves the device."

Avoid heavy gradients and trendy graphics — Apple's editorial team disqualifies overly busy screenshots from "App of the Day"-style features.

## Checklist before upload

- [ ] All screenshots are in **portrait orientation**
- [ ] **No status-bar weirdness** (use a real device or use the simulator's `simctl status_bar` to clean it up)
- [ ] No personal information visible (real names, real meeting titles)
- [ ] No competitor app names or logos
- [ ] No "Lorem ipsum" placeholder text — use realistic content
- [ ] PNG, sRGB, no alpha channel
- [ ] Filename ordering reflects display order (`01.png`, `02.png`, …)
