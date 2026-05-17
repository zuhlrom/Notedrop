# App Store Copy — Notedrop

Filled-in copy for Notedrop. If you ever change the name, swap "Notedrop"
back to a placeholder and re-fill.

---

## Subtitle (30 characters max)

> On-device meeting transcripts

(Alternates: "Private meeting transcripts" · "Offline transcript notebook" · "Local meeting notes & briefs")

---

## Promotional text (170 characters, editable later without re-review)

> Tap record. Get a clean, searchable transcript on your iPhone in minutes — fully offline. Audio, transcripts and briefs never leave your device.

---

## Description (paste as-is, ~3 100 characters)

> Capture meetings, interviews, lectures and voice notes. Notedrop transcribes everything on your iPhone — fully offline, fully private.
>
> Hit record. Speak. Stop. A few minutes later, you have a clean transcript, a quick brief with the highlights and action items, and a tidy archive that lives in your iCloud Drive (or just on the device if you prefer).
>
> No accounts. No subscriptions. No servers. The microphone audio is processed by an on-device speech-recognition model and never leaves your iPhone.
>
> WHAT'S INSIDE
> • One-tap recording with a live level meter and timer
> • Background recording — locking your phone won't stop a long meeting
> • On-device speech-to-text, accurate in many languages including English, German, French, Italian, Spanish and Dutch
> • Automatic language detection
> • Quick auto-brief: highlights, action items and next steps from every recording
> • Past meetings library with swipe-to-delete and full-text search
> • Files-app integration — open, share, or back up audio, transcripts and briefs from anywhere on iOS
> • Optional iCloud Drive sync (your private container, not ours)
>
> BUILT FOR PROFESSIONALS WHO TAKE NOTES
> • Consultants and account managers who want every client conversation searchable
> • Journalists and researchers who run a lot of interviews
> • Students who attend long lectures and need to revisit them
> • Founders and PMs who want their 1:1s captured without sending audio to a SaaS vendor
> • Anyone who simply wants their voice memos turned into readable text
>
> PRIVATE BY DESIGN
> • No analytics, no advertising, no third-party SDKs
> • No telemetry, no account, no email required
> • The only network request the app makes is a one-time download of the speech-recognition model on first launch
> • Audio, transcripts and briefs are stored on your iPhone and (if you allow it) in your own iCloud Drive container — never on a server we control
>
> ABOUT THE TRANSCRIPTION
> Notedrop uses Whisper, OpenAI's open-source speech-recognition model, running locally via WhisperKit. The first time you stop a recording the model downloads (about 150 MB on Wi-Fi). After that, transcription works completely offline — even in airplane mode.
>
> A NOTE ON ONLINE MEETINGS
> Like every iOS app, Notedrop can only record what comes through the microphone. iOS does not let any app capture audio from other apps such as Teams, Zoom or Google Meet. For online meetings, hold the phone near your speaker, plug a cable into the audio output, or pair a Bluetooth audio loopback device.
>
> SUPPORT
> Have a question or a feature request? Email **YOUR EMAIL** — we read everything.

---

## Keywords (100 characters total, comma-separated, no spaces around commas)

> meeting,transcribe,recorder,interview,voice,notes,whisper,offline,private,journal,dictation,lecture

That's 99 characters. Some alternates if any of these aren't pulling in early data:

> transcript,memo,record,minutes,brief,actions,summary,podcast,notepad,speech,asr,audio

Tip: don't repeat your app **name** in the keywords field — Apple already weights the name itself.

---

## Category

- **Primary:** Productivity
- **Secondary:** Business

---

## Age rating answers

- All "objectionable content" questions: **None**
- "Unrestricted Web Access": **No**
- Final age rating will be **4+**

---

## App Privacy answers (Apple's "nutrition label" questionnaire)

When App Store Connect asks "Does this app collect any data?", answer **No**. Justifications you can quote into the questionnaire:

- Audio recordings are stored only on the user's device and (optionally) in their own iCloud container.
- Microphone access is requested via standard iOS permission and is not "data collection".
- The app contains no analytics, advertising, or tracking SDKs.
- The only outbound network request is a one-time download of an open-source ML model from Hugging Face Hub. This contains no user data.

---

## Export Compliance

In Xcode → target → Info, set:

- `ITSAppUsesNonExemptEncryption` = **NO**

You're using only standard iOS HTTPS (URLSession via WhisperKit's HuggingFace download), which is exempt from US export-compliance review.

---

## Support URL

You need a public URL — anything works. Easiest options:

- A GitHub repository's Issues page: `https://github.com/yourname/meeting-recorder-ios/issues`
- A simple "support@yourdomain.com mailto:" landing page hosted free on Carrd, Notion or Cloudflare Pages

---

## Privacy Policy URL

Host `PrivacyPolicy.md` on:

- GitHub Pages (free): commit it to a `docs/` folder of any public repo, enable Pages
- Notion (free): paste the markdown into a public Notion page
- Carrd (free): drop it onto a one-page site

Then put that URL in App Store Connect → App Privacy → Privacy Policy URL.

---

## Marketing URL (optional)

If you spin up a small one-page site to promote the app, link it here. Otherwise leave blank.
