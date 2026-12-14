# Changelog

## Unreleased

- Recaps, brief notes and Book Memory are now written in the book's language, taken from the language recorded in the EPUB. If none is recorded, Gemini is asked to match the book's text. English books are asked exactly as before.
- **Settings → Recap Language** can be set to **Always English** instead.
- Saved recaps and notes keep the language they were written in; use **Generate Again** to redo a chapter.

## 2.2.0

### Keep reading while it works

- Where curl is available (as on Kindle), recaps are made in the background. A short note says so, and you carry on reading.
- When it is ready a box offers **Read now** or **Later**. Until you open it, **Read recap** sits at the top of the plugin menu. This Chapter So Far and Page Range are not saved, so they are lost if KOReader is closed first.
- **Stop generating** in the plugin menu cancels it, keeping any finished chapters. The menu also shows how far a catch-up has got and whether Google is busy.
- The Kindle is kept awake while a request is out. Closing the book does not stop it.
- Devices without curl show the cancellable progress screen as before.

### Screens and menus

- On devices without curl, the progress screen says when Google is busy and which try it is on.
- The chapter list opens at the chapter you are reading.
- Recaps have **Previous chapter** and **Next chapter** buttons. Next only reaches chapters you have finished.
- Book Memory, the list of brief summaries and the saved recap choices stay open, so Back returns to them.
- Settings is a normal KOReader menu with a tick beside the chosen length.
- A recap that needs more than 5 Gemini requests asks before starting.
- Shorter on-screen messages.
- **Summarise Page Range** now sits above **This Chapter So Far** in the menu.
- No Q, W, E… letter boxes beside the lists on devices with a keyboard.

### Recaps

- Story chapters are now recapped with the same detailed instructions as other sections (source fidelity, what to keep and leave out, length and layout). Before, they used a shorter set inside the Book Memory request. Still one request per chapter.
- Requests that only catch up earlier chapters no longer carry recap instructions, so they are less than half the length.
- Recaps are now told to keep revelations that come through backstory, to keep separate discoveries separate, and to say whose conclusion an unconfirmed claim is.
- Saved recaps are kept; use Generate Again to redo one with the new instructions.

### Reliability

- Book Memory is no longer erased when a book file or its table of contents changes (for example a book re-sent from Calibre). Notes are reused for every chapter whose text is the same, even if it has moved. Notes that no longer match are set aside, not deleted.
- Catching up Book Memory now saves after each request. Cancelling or a failure keeps the finished chapters, and the progress screen shows how far it has got.
- The last chapter now ends before back pages listed in the table of contents (About the Author, Acknowledgements, Afterword, excerpts and the like). A saved recap of a last chapter that included them is generated again the next time you open it.
- Brief chapter summaries are no longer garbled ("4 A. M. ,") or cut off after 55 words; when one has to be shortened it keeps the chapter's ending. Notes already saved keep their old wording until that chapter is summarised again.

## 2.1.5 (Summarise Page Range)

- New **Summarise Page Range** option (menu and gesture). Enter a start and end page to get a detailed recap of just those pages, at the chosen summary length. The boxes start filled in with the first page of the current chapter and the page you are on.
- The end page cannot be after the page you are on, so nothing unread is sent to Gemini. Other invalid entries (letters, page 0, start after end) get a plain message.
- Temporary like This Chapter So Far: nothing is saved, and existing Book Memory for earlier chapters is used only as background, never filled in or changed.
- Long ranges are split into sections and combined, as for long chapters, and use the busy-retry from 2.1.4.
- Existing menus, gestures and prompts are unchanged.

## 2.1.4 (try again when Gemini is busy)

- When Google replies that Gemini is busy or briefly unavailable (HTTP 500, 502, 503 or 504, for example "spikes in demand"), the plugin now waits and tries the same request again, up to three more times (after about 10, 30 and 60 seconds). Only if every attempt is refused does it show the message. A busy reply means Google did not process the request, so trying again does not cost extra.
- This matters most when Summarise Previous Chapter or Summarise A Chapter has to catch up several chapters of Book Memory, because each chapter is a separate request.
- Still never retried: requests that time out or lose their connection (Google may already have done the work), quota and rate-limit replies (HTTP 429), and all other errors.
- Each retry is noted in KOReader's `crash.log` ("Gemini busy (HTTP 503); trying again in 10 s").

## 2.1.3 (delete a saved summary)

- Added **Delete Saved Summary** to the menu that appears when you pick a chapter that already has a saved summary (alongside View Saved Summary and Generate Again). It asks for confirmation first and removes only that chapter's saved recap.
- Book Memory and the brief chapter summaries are not affected, so Summarise Previous Chapter keeps working. The next time that chapter is summarised, a fresh recap is generated.

## 2.1.2 (chapter detection across many more books)

- Chapter detection was checked against the table-of-contents layouts of 152 real EPUBs. v2.0.0 got 18 of them wrong; 2.1.2 handles all but two, which have no usable chapter list (an art book with no table of contents, and an encyclopaedia-style companion).
- Recognises numbered chapters under named Parts (for example *Mr. Mercedes* and *The Buffalo Hunter Hunter*), a single "book title" entry wrapping the whole table of contents, and German chapter and part labels ("Kapitel 3", "Erstes Kapitel", "Erster Teil").
- Opening sections without chapters beneath them (such as "Gray Mercedes") still count as chapters. Pages after the last chapter (such as "About Stephen King" or an afterword) do not.
- Books whose table of contents lists only Parts now use the Parts as chapters instead of finding none. As a last resort the deepest entries are used, so a book is never left with no chapters.
- More front and back matter is recognised and left out of the chapter list: introductions, forewords, excerpts, illustration lists and bracketed publisher pages.
- When the plugin cannot place you in a chapter, its message now says how many chapters it found and what the first one is, so a wrongly read book is easy to spot and report.
- Added a test suite (`tests/`, not included in the install zip) that checks every feature, plus chapter detection on all 152 layouts, before each release.

## 2.1.1 (chapter detection fix)

- Fixed: in books whose chapters are numbered only ("1", "2", …) and grouped under Part headings, one extra top-level entry at the end of the table of contents (for example "By Larry McMurtry", a list of the author's other books, in *Lonesome Dove*) made the plugin ignore every real chapter. This Chapter So Far then said "before the first story chapter", Summarise Previous Chapter could not find the current chapter, and the chapter picker could not mark the current chapter. When the entries beneath the Part headings outnumber those at the top level, they are now used as the chapters. Books with other table-of-contents layouts are detected as before.

## 2.1.0 (bug fix and code tidy-up)

- Fixed: after a Gemini request was started while Wi-Fi was off (or the Wi-Fi prompt was declined, or the connection failed), every later request said "A Gemini operation is already in progress" until KOReader was restarted. The busy lock is now taken only once KOReader is online and the request actually starts.
- Reorganised the code. `main.lua` now only sets the plugin up; the work is split into focused files in the `chapter_summariser/` folder (storage, chapter detection, prompts, background tasks, recaps, Book Memory, menus and the Gemini client). The Gemini client moved into that folder so it cannot clash with another plugin's file of the same name.
- One shared routine now handles Wi-Fi, the busy lock and the progress screen for every Gemini feature, replacing four near-identical copies. Three copies of the long-text splitting code were also merged into one.
- Removed unused code: an old Gemini connection check that no menu used, an unused Book Memory text builder, and unused parameters.
- Unchanged: menus, labels, gestures and their action IDs, prompts sent to Gemini, the Gemini request itself, saved-data files and formats, spoiler-safety rules and request counts. Existing API keys, saved recaps and Book Memory are kept.

## 2.0.0 (stable release)

This release brings the previously tested development improvements together as the first 2.0 release.

- Added a current-chapter indicator beneath the chapter-picker title and a `[Current]` marker beside the current chapter.
- Added **Summarise Previous Chapter** to the main menu and as an assignable KOReader gesture. A valid saved recap opens without a Gemini request; otherwise, the previous chapter is generated through the existing spoiler-safe workflow.
- Reorganised the main menu and introduced a Settings submenu containing **API Key (Gemini)** and **Detailed Summary Length**.
- Added Short (125–175 words), Standard (250–300 words), and Extended (400–450 words) detailed-recap preferences. Standard is the default. The preference applies to detailed chapter recaps and does not change Book Memory notes, Brief Chapter Summary, or This Chapter So Far.
- Strengthened source-grounded recap instructions and an in-request factual check for names, places, dates, quantities, chronology, cause-and-effect, and uncertainty.
- Improved long-chapter note consolidation so conflicting details are not resolved by guessing.
- Kept duplicate EPUB chapter labels distinct using local document positions and identifiers; internal story indexes are not presented to Gemini as chapter numbers.
- Preserved chronological, spoiler-safe Book Memory processing, existing saved data formats, gesture actions, and the temporary nature of This Chapter So Far.

The maintainer tested this release on a Kindle Paperwhite 4 running KOReader 2026.07.01, including the main menu, Settings, summary-length choices, chapter selection, previous-chapter shortcut, and recap generation across different books. Other devices and KOReader versions have not been independently verified.

## 1.1.12 (development build — source-grounded recap quality)

- Strengthened detailed recap prompts with a silent source check for names, locations, dates, quantities, list items, chronology, cause-and-effect, and uncertainty.
- Clarified that EPUB chapter labels and internal story indexes can repeat or be non-sequential; recaps must not calculate or state a chapter number.
- Removed internal story chapter indexes and repeated TOC labels from the Gemini Book Memory request payload. Lua retains those values locally for chronological safety, cache keys, and persistence; the model receives ordered notes and opaque unit IDs instead.
- Improved long-chapter section notes and merge instructions so the consolidation step does not resolve conflicting details by guessing.
- Kept the three summary-length targets unchanged: Short 125–175, Standard 250–300, Extended 400–450 words.
- Kept the spoiler-safe sequential processing algorithm, saved-summary format, gesture registrations, menus, and Gemini request count unchanged. Quality checks are instructions within existing requests; no additional review request is made.

## 1.1.11 (development build — tighter summary-length targets)

- Tightened detailed-recap targets to Short (125–175 words; aim 150), Standard (250–300 words; aim 275), and Extended (400–450 words; aim 425).
- Strengthened the distinct content-selection instructions for each length, including an explicit pre-response length check and direction to avoid padding or inventing content.
- Updated the Settings labels and README to show the new ranges.
- Kept the length preference limited to detailed chapter recaps, including long-chapter merges and memory-aware target recaps. Book Memory notes, brief chapter summaries, and This Chapter So Far are unchanged.
- No changes to the Gemini API request shape, menus, gestures, cache behaviour, or spoiler-safe chapter processing.

## 1.1.10 (development build — summary-length prompt refinement)

- Reworked the Short, Standard, and Extended detailed-recap instructions so each has a distinct target range, paragraph guide, and level of detail.
- Removed the previous cross-over guidance that allowed Standard recaps to fall into the Short or Extended ranges.
- Kept the selected length limited to detailed chapter recaps; Book Memory updates, brief chapter notes, and This Chapter So Far are unchanged.
- No changes to menus, gestures, cache behaviour, API request flow, or spoiler-safe chapter processing.

## 1.1.9 (development build — not yet tested on-device)

- Reorganised the main menu to: Summarise A Chapter, Book Memory, Summarise Previous Chapter, This Chapter So Far, Settings.
- Added a Settings submenu containing **API Key (Gemini)** and **Detailed Summary Length**.
- Added Short (100–200 words), Standard (250–350 words), and Extended (350–450 words) detailed recap length preferences. Standard is the default.
- The selected length is saved locally and applies to detailed chapter recaps, including the final recap for long chapters and the Summarise Previous Chapter workflow. It does not change Book Memory notes, Brief Chapter Summary, or This Chapter So Far.
- Existing saved recaps remain available and are not automatically regenerated when the preference changes. The selected length applies to new generations or when a saved recap is explicitly regenerated.


## 1.1.7 (development build)

- Added a **Summarise Previous Chapter** main-menu item and assignable KOReader gesture.
- The shortcut identifies the story chapter immediately before the current reading chapter.
- Opens a valid saved recap immediately without a Gemini request; otherwise generates and saves the previous chapter recap through the existing spoiler-safe memory-aware workflow.
- Shows a clear message when the current chapter cannot be identified or the reader is already in the first chapter.
- Capitalised the chapter-picker subtitle to `Currently Reading`.

## 1.1.6 (development build)

- Added a current-chapter label beneath the chapter picker title.
- Marked the current story chapter at the start of its list row with `[Current]`, keeping the marker visible even for long chapter titles.
- Reuses KOReader reading-position and TOC chapter-boundary information; this display does not generate text or make API requests.

## 1.1.5

- Renamed the Brief Chapter Summary gesture label to `Brief Chapter Summary`.
- Retained the saved-summary menu labels `View Saved Summary` and `Generate Again`.
- Retained the `[Recap]` and `[Memory]` chapter-picker status tags.
- Preserved the menu order and temporary This Chapter So Far behaviour.

## 1.1.4

- Capitalised the saved-summary menu actions as `View Saved Summary` and `Generate Again`.

## 1.1.3

- Changed the chapter-picker recap status label to `[Recap]`.

## 1.1.2

- Removed the `[Memory pending]` label; chapters without a saved recap or Book Memory are unlabelled.

## 1.1.1

- Polished main-menu wording and chapter-picker status labels.
- Added the Brief Chapter Summary gesture label and retained existing action IDs.
