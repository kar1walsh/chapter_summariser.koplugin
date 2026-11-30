# How Chapter Summariser reaches readers

Readers get the plugin through four routes. They are **separate**: updating one does not update the others. Work through all of them for every release (the release checklist links here).

| Route | What it is | What makes it show a new version |
|---|---|---|
| GitHub release | The tagged version (`vX.Y.Z`) with the manual-install zip | Publishing the release |
| GitHub topic `koreader-plugin` | Label on the repository (About section). Not a version tag | Nothing: it must simply stay on the repo |
| KOReader Contrib | Official community list (`koreader/contrib`), one Git submodule per plugin, pinned to a commit | A pull request updating the pointer, merged by a KOReader maintainer |
| Storefront plugin | On-device store (`ultimatejimmy/storefront.koplugin`) | Its next automatic catalogue rebuild, then a refresh on the device |

The older AppStore plugin (`omer-faruq/appstore.koplugin`) also finds plugins by the `koreader-plugin` topic and checks for updates against the repository.

## Stage A: the plugin repository

1. Make and test the changes; `python3 tests/run_tests.py` must say ALL PASSED.
2. Bump the version in `_meta.lua` and `main.lua` (they must match), plus `MANIFEST.txt`, `CHANGELOG.md`, `COMPATIBILITY.md` and the README version line.
3. Test on a device and record the device and KOReader version in `COMPATIBILITY.md`.
4. Work on a branch, open a pull request, and merge it into `main`. Never commit straight to `main`.

## Stage B: the GitHub release

1. Releases → **Draft a new release**.
2. Tag: type `vX.Y.Z` and choose **Create new tag on publish**, target `main` (the merged commit).
3. Title `Chapter Summariser vX.Y.Z`, paste the release notes, attach `Chapter_Summariser_vX.Y.Z_Manual_Install.zip`.
4. Keep **Set as the latest release** ticked and publish.
5. Check the release page: right tag, zip present and downloadable.

The zip holds one `chapter_summariser.koplugin/` folder containing `_meta.lua`, `main.lua`, the `chapter_summariser/` subfolder and the docs. The `tests/` folder is not included.

## Stage C: GitHub discoverability

- The repository is public.
- `koreader-plugin` is still listed under About. **Never remove it**: Storefront and AppStore both find the plugin through it.
- `_meta.lua` on `main` shows the new version.

## Stage D: KOReader Contrib

Only the Chapter Summariser pointer may change. The pull request goes from Karl's fork (`kar1walsh/contrib`) to `koreader/contrib` `main`.

1. Start a new branch from the **latest official** `koreader/contrib` `main` (sync the fork first, or branch from `upstream/main`). Use a fresh branch name each time, e.g. `update-chapter-summariser-X.Y.Z`.
2. Point the submodule at the release commit, either by checking out the new tag inside `chapter_summariser.koplugin/`, or without downloading it:
   `git update-index --cacheinfo 160000,<release commit SHA>,chapter_summariser.koplugin`
3. `git status` must show only `chapter_summariser.koplugin` modified. Commit as `Update Chapter Summariser to vX.Y.Z`.
4. Push the branch to the fork and open the pull request to `koreader:main`. The Files changed tab must show exactly 1 file.
5. Wait for a maintainer to merge (v2.1.4 was merged by Frenzie within minutes; v2.0.0 took longer).
6. After the merge, confirm `koreader/contrib` `main` points at the release commit. The fork branch can then be deleted.

History: #205 added the plugin, #206 updated it to v2.0.0, #221 to v2.1.4.

## Stage E: Storefront on the device

How Storefront's catalogue works, as read from its source code (`tools/build_catalog.py`, November 2026):

- The catalogue is **built automatically**, not hand-curated. It searches GitHub for repositories with the `koreader-plugin` topic (or `.koplugin` in the name) and records each one's latest release.
- It is published at `https://ultimatejimmy.github.io/storefront.koplugin/catalog.json` and rebuilt periodically.
- It does **not** read Contrib. A Contrib merge does not change Storefront, and Storefront does not need Contrib.
- No submission to the Storefront maintainer is needed while the topic stays on the repo.

Check on the Kindle:

1. Tools → Storefront → gear icon → **Refresh catalog**.
2. Search **Chapter Summariser** and open it. The **Versions** tab should list the new release.
3. The **Updates** tab should offer it to a device running an older version.
4. Install it, restart KOReader and confirm the new version runs.

If the new version is missing, the catalogue has probably not rebuilt yet. To check that GitHub itself can see it, switch **Catalog source** to **Direct GitHub API** in Storefront's settings, then switch back. Otherwise check that the release is public, its tag points at the right commit, `_meta.lua` has the right version and the topic is still present. Do not change Contrib to fix a Storefront problem.

Storefront's code can change; re-check `tools/build_catalog.py` if this stops matching what you see.

## Rules

- A GitHub release does not update Contrib; a Contrib merge does not update Storefront or anyone's device.
- A topic is not a version tag; keep `koreader-plugin` on the repo.
- Each Contrib update changes only the Chapter Summariser submodule.
- Never claim a release is visible in Storefront, or installed on a device, until it has been checked.
