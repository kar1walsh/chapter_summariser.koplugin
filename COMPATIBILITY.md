# Compatibility

## Confirmed test environment

- Plugin version: 1.1.5
- KOReader: 2026.07.1
- Device: Kindle Paperwhite 4
- Book format tested: EPUB

The maintainer has tested v1.1.5 on this setup and confirmed that the plugin is working, including the updated gesture label and the main plugin features. The maintainer has also tested the v1.1.6 current-chapter indicator on this device and confirmed that it correctly identifies and marks the current chapter.

The v1.1.7 development build adds a Summarise Previous Chapter menu item and assignable gesture, and capitalises the current-chapter label; the maintainer confirmed that functionality working on-device. The v1.1.9 development build reorganises the main menu, moves the Gemini key into Settings, and adds a saved detailed-summary-length preference; the maintainer confirmed the settings and other functionality working on-device, but reported that the length choices produced similar-sized recaps. The v1.1.10 development build revises only the detailed-recap prompts to make the three length choices more distinct. The revised prompts still need on-device testing.

## Version 2.3.0

- Recaps in the book's language. Checked by the automated tests with a stand-in for KOReader and Google, and by one real Gemini request on a short German passage. Not yet tried on a device; the last on-device test is 2.2.0 below.

## Version 2.2.0

- On-device test: the maintainer reported v2.2.0 working on a Kindle Paperwhite 4 with KOReader 2026.07.1. They were asked to check recaps being made while reading on, Recap ready and Read recap, Stop generating, closing the book mid-recap, and the Kindle staying awake.
- Also checked in KOReader on a Mac with a stand-in for Google: the chapter list, Previous and Next, the Google busy screen, page turns during a recap and closing the book before it finished.
- Devices without curl use the cancellable progress screen instead; that path has been checked only by the automated tests since this version.

## Version 2.1.5

- On-device test: the maintainer reported Summarise Page Range working on a Kindle Paperwhite 4 with KOReader 2026.07.1, on a book whose numbered sections are not in the table of contents (dialog defaults, the end-after-current-page block, and summarising one section).
- Adds Summarise Page Range; checked in the simulated KOReader, including a check that the text sent is exactly the chosen pages (nothing after the current page), with a deliberately planted extra page caught by both the boundary guard and the test.

## Version 2.1.4 (includes 2.1.3)

- On-device test: the maintainer reported v2.1.4 working on a Kindle Paperwhite 4 with KOReader 2026.07.1, including Delete Saved Summary (cancel and confirm) and normal summary generation.
- Also checked in the simulated KOReader: delete (cancel keeps the summary, confirm removes only that chapter's recap, Book Memory unchanged) and busy retries (busy then success, busy every time, quota and timeout not retried, Book Memory recap).

## Version 2.1.2 (includes the 2.1.0 and 2.1.1 changes)

- On-device test: the maintainer reported v2.1.2 working on a Kindle Paperwhite 4 with KOReader 2026.07.1, including This Chapter So Far, the Summarise Previous Chapter gesture and the current-chapter marker on the book that showed the 2.1.0 bug.
- Before release, the new code was also checked against v2.0.0 in a simulated KOReader: every menu, message, Gemini prompt and saved record matched across 26 scripted steps, and the request code is byte-for-byte unchanged.

## Not yet independently verified

- Other Kindle models
- Kobo devices
- Android, Linux, macOS, and other KOReader builds
- Non-EPUB formats

The current-position recap relies on KOReader's EPUB reading-position and table-of-contents information. EPUBs with unusual navigation structures may behave differently. Please include the device, KOReader version, and (where possible) a small description of the EPUB's table of contents when reporting issues.
