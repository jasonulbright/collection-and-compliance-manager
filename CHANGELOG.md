# Changelog

## [Unreleased]

### Changed

- Give each run of the guide image capture 45 minutes by default. The limit was 15 minutes.
- Keep the names of lab objects that start with `CMCO-CANARY` out of the guide images. The capture leaves them out in the lab copy of the tool, and it saves no image that shows one.

### Fixed

- Never remove or change the capture lock of another owner.
- Keep the files of a running capture when the lock wait ends.
- Stop the processes of a capture that loses the lock.
- Wait 120 minutes for the capture lock by default.
- Keep app run output out of the guard tests.
- Remove ConfigMgr test stubs after each test file.

## [2026.12.24.0041] - 2026-12-24

## 15 security and hardening fixes in catalog scripts, deploys and exports

### Changed

- Run a catalog script only from the tool folder.
- Require a pinned hash or a valid signature before a catalog script runs.
- Give catalog scripts a time limit, no input prompt, and a cap on output.
- Ask before a creator script runs, and show its path and check.
- Start every catalog deploy in Detect mode.
- Show the member count of the target collection in the deploy question.
- Ask a second time before remediating All Systems, a built-in collection, or a large collection.
- Add the LargeCollectionMembers setting for the size of a large collection.
- Put a quote before a CSV cell that starts like a formula.
- Replace the CSV file in one step, so an interrupted export keeps the old file.

### Fixed

- Restart the tool correctly when its folder name has a space.
- Stop a deploy when the configuration items or baselines already exist.
- Refuse a catalog entry whose builder path leaves the tool folder.
- Keep a lone minus or plus sign in a CSV cell without a quote.
- Show only the write error when a CSV export path has an illegal character.

## [2026.12.19.0040] - 2026-12-19

## Sidebar buttons show hover and pressed states in the light theme

### Changed

- Write filter entries, pane labels, headers and file types in Title Case.
- Update the guide images.
- Update the shared library.

### Fixed

- Show the same Collections subtitle at start and after a view change.
- Show different fills for hovered and pressed sidebar buttons in the light theme.

## [2026.12.14.0039] - 2026-12-14

## The guide images show the current application

### Changed

- Retake the guide images with the current application.

## [2026.12.12.0038] - 2026-12-12

## 1 change: an updated shared library

### Changed

- Update the shared library copy. It can give the text of an error code.

## [2026.12.12.0037] - 2026-12-12

## 9 tooltips reworded in Collection and Compliance Manager

### Changed

- Reword 9 tooltips so every tool says the same thing in the same words.
- Say "dialog" in dialog button tips, and name ConfigMgr in ID column tips.
- Add tooltips to controls that had none.

## [2026.12.07.0036] - 2026-12-07

## 0 internal references left in the lexicon copy

### Changed

- Remove internal references from the lexicon copy.
- Load the shared library under a portable PowerShell 7.

## [2026.12.07.0035] - 2026-12-07

## Drops 6 more secret names when site data is copied

### Changed

- Drop six more secret names from the shared site file copy.

## [2026.12.05.0034] - 2026-12-05

## 19 fixes: connections and catalog builders work with a site saved twice

### Fixed

- Connect when the ConfigMgr console saved one site twice.
- Run the catalog builders when the console saved one site twice.
- Write catalog entries only to the SMS Provider that you name.
- Name the site and SMS Provider in the catalog deploy question.
- Keep a drive for the other form of the server name only when confirmed.
- Name the site server in the connection log line.
- Reconnect when SUITE_CM_PROVIDER names another server and no provider is given.
- Deploy a catalog entry only to the site and SMS Provider of Options.
- Put back a site drive that a catalog builder replaced, with its credential, and name both servers.
- Refuse a connection to another site than the one asked for.
- Reconnect when the site drive names another server than the provider.
- Write the shared site file from one process at a time.
- Report a save that could not update the shared site file.
- Retry old site data after a conflict, and keep files already copied.
- Take only a three-character site code in the catalog builders.
- Remove a site drive that a catalog builder made when it ends.
- Run a catalog builder only when it is connected to your site.
- Return to your location only when your site drive is back.
- Write a warning to the log when settings are not saved completely.

## [2026.12.01.0033] - 2026-12-01

## 20 changes: collection changes off the window thread, tooltips and fixes

### Changed

- Run query rule changes, new, copy, delete and evaluate in the background with Cancel.
- Wait for a running member change when Edit Membership closes.
- Log the members that were not removed.
- Keep the window open, and Options closed, while a compliance change runs.
- Make no site connection on the window thread after a load.

### Added

- Add tooltips to the dialog buttons and the controls built in code.
- Add tooltips to the catalog filter controls.

### Fixed

- Say in the log when a delete did not delete the collection.
- Show the cancel text, not the failure text, for a cancelled site action.
- Add no member when Edit Membership closes while connecting.
- Stop saying that nothing changed when a closing window drops a write.
- Reject a handoff that is too deep to check.
- Reject a handoff that is an array.
- Read and write one file for a relative handoff path.
- Report an error that a site action writes without stopping, with the finished steps.
- Enter the site drive again when an earlier action left another drive current.
- Drop a read-only site action at once when Cancel is selected while connecting.
- Dispose an abandoned background pipeline after it stops.
- Stop the queued items of a read-only action at Cancel.
- End the background session thread so the process no longer crashes on exit.

## [2026.11.22.0032] - 2026-11-22

## 3 changes: reports and site settings kept per site

### Changed

- Keep reports and site settings per site under the data folder.
- Store no default catalog path: empty means the shipped Catalog folder.

### Added

- Show the launcher site read-only and a footer note when it changes.

## [2026.11.22.0031] - 2026-11-22

## 7 guide images retaken without a stray tooltip

### Changed

- Retake 7 guide images without a stray tooltip, with a neutral lab folder name.

## [2026.11.21.0030] - 2026-11-21

## 1 fix: the rules of a collection show again

### Fixed

- Show the rules of a collection in Query Rules and in the WQL Editor.

### Changed

- Retake the guide images for the rules list and the Preview Results grid.

## [2026.11.20.0029] - 2026-11-20

## 11 changes: one-query collection list, row preview, ConfigMgr wording

### Changed

- Open a grid of the returned rows from Preview Results.
- Show at most 200 rows and a Showing N of M rows line.
- Add Cancel for a long preview query.
- Write operational and parameterized templates in full on the status line.
- Use ConfigMgr terms in window text, log messages, catalog help and guide.
- Use the word select for actions in window text and guide.
- Add tooltips to buttons and fields.

### Fixed

- Load the collection list with one query, and load rules in the background.
- Stop a collection list load after 180 seconds with a message.
- Show a short message, not zero rows, when a preview query fails.
- Use ConfigMgr wording in four catalog item descriptions.
- Stop only the processes the guide capture tool started.

## [2026.11.18.0028] - 2026-11-18

## 14 changes: ranged member loads, Cancel, 1080p layout

### Changed

- Compact density for a 1080p work area: 36 px sidebar, 26 px controls, 24 px rows.
- Open maximized on first start; capture the maximized window, the work area of a 1080p screen.
- Share free height between grids and lower panes; move catalog filters to a top bar.
- Add a window test: no pane leaves over 120 px of height vacant.
- Guide capture reports a verdict and lists guide images that no capture run produced.
- Retake all 77 guide images at the maximized 1080p work area, both themes.

### Fixed

- Draw grid column headers in the case of their text (Title Case), not in capitals. A window test reads the drawn header text of every view in both themes.
- Vendor the SuiteCommon dialogs that take ThemedButtonStyle.
- Vendor SuiteCommon with the atomic settings save: the settings file is written to a temp file and replaced in one step, so a failed write cannot leave it truncated.
- Capture tool lock follows D-16: the lock text is owner|pid|start, a lock is stale only after 30 minutes with no running owner process, a live owner lock is never removed, a removed lock is reported, and the holder refreshes it.
- Load the members of a collection and the Edit Membership list in the background, in ResourceID ranges with a retry of transient faults, so a large collection no longer freezes the window; a range that fails gives a note and the rest still shows. The collection and folder reads retry too.
- Add and remove of direct members in the Edit Membership dialog run in the background (own runspace, one write at a time, buttons off while it runs), so the window no longer waits for the site.

### Added

- Add the Title Case guard (D-12), the button style guard and the capture lock test; drop Ascii.Guard.Tests.ps1, which Encoding.Guard.Tests.ps1 covers in full.
- Add a Cancel button to the progress overlay of the load: it stops the running read without blocking the window, drops the background runspace and leaves the data of the last load as it was.

## [2026.11.15.0027] - 2026-11-15

## 13 disabled controls now dim

### Changed

- Treat disabled controls as exempt from 4.5:1 text contrast and require them to look dimmed.
- Dim disabled text boxes and combo boxes by opacity 0.5, like the buttons.

## [2026.11.15.0026] - 2026-11-15

## 77 guide images retaken with dark inactive caption text

### Fixed

- Set the caption text and button templates of the message box and confirm dialog.
- Retake all 77 guide images and the README images with the dark inactive caption text.

## [2026.11.15.0025] - 2026-11-15

## 77 guide images retaken, 2 README images mapped

### Fixed

- Keep accent and neutral buttons blue or neutral when hovered or pressed, no black pressed state.
- Check dialog bodies, input colors and title bar text against the theme in both themes.

### Changed

- Retake all 77 guide images and map the 2 README images to the capture.

## [2026.11.15.0024] - 2026-11-15

## 76 guide images retaken with bordered dialog buttons

### Changed

- Sync SuiteCommon: dialog buttons get 1 px borders; retake all 76 guide images.
- Measure button states and dialog chrome in window tests through SuiteCommon.

## [2026.11.14.0023] - 2026-11-14

## 12 files made plain ASCII

### Fixed

- Remove the BOM and every non-ASCII character from sources, tests and docs.
- Add the encoding guard test for all repository files.

## [2026.11.14.0022] - 2026-11-14

## 1 new window test for button states

### Added

- Add a window test for the hover, focus and pressed states of buttons.

## [2026.11.14.0021] - 2026-11-14

## 6 fixes for spacing, dialogs and buttons

### Fixed

- Space the WQL Editor on a 4 and 8 px grid and label the query box.
- Show button borders at 1 px in gray, with no heavy black border.
- Space the dialog labels on the 4 px grid; size New Collection to its content.
- Show the details pane in the UI font, with a Type column header.
- Add tests for the WQL spacing, the dialog chrome and the button style.
- Add guards for muted text brushes and the dialog theme call.

## [2026.11.14.0020] - 2026-11-14

## 13 new entries in the shipped version lists

### Added

- Add ConfigMgr client versions 2211, 2603 and 2609.
- Add Microsoft 365 Apps builds 2601 and 2604 to 2610.
- Add Windows 11 versions 26H1 and 26H2.
- Point the Not Latest client query at version 2609.

### Fixed

- Fix the client build of ConfigMgr version 2309.

## [2026.11.14.0019] - 2026-11-14

## 3 fixes for contrast, shared styles and window tests

### Fixed

- Show the inactive title bar with white text at 4.5:1 contrast in both themes.
- Show text boxes, combo boxes and grid headers with the shared styles in both themes.
- Show window tests on screen when SUITE_VISIBLE_WINDOWS is 1; the default stays off screen.

## [2026.11.13.0018] - 2026-11-13

## 1 footer style for the status text and the site text

### Added

- Show the site code and the SMS Provider in the footer as one text, for example `Site MCM - cm01.contoso.com`. The footer shows `Site not set` while a value is empty. Select the text to open Options.
- Add a guard test for the footer: one status element, no font setting on it, the footer calls, and no editable site field outside Options.

### Changed

- Show the status text and the site text in the one footer style of SuiteCommon. The status text no longer sets its own font size.
- Refresh the vendored SuiteCommon library to release 2026.11.13.0082.
- Retake the user guide images and the README screenshots.

### Fixed

- Show page headers, status and About text in the normal weight, not bold.
- Add a guard test that fails when text other than a field title is bold.

## [2026.11.12.0017] - 2026-11-12

## 4 fixes to the light and dark themes, with guard tests

### Fixed

- Show white text on every blue button in the light theme.
- Raise the dark theme button border to 3:1 contrast.
- Show field titles in bold 14 pt and field values in normal weight.
- Show no raw exception text in the window. The log file holds the reason.

### Changed

- Use one shared themed style for every button.
- Use one secondary style for every dialog button.
- Use Title Case for section headers, labels, columns and dialog titles.
- Use one short sentence for each tooltip.
- Retake every image of the user guide.
- Refresh the vendored SuiteCommon library to release 2026.11.11.0080.

### Added

- Add guard tests for white text on blue, the button styles, field fonts and raw error text.
- Add the Light theme check page to the user guide.
- Add the -OutDir parameter to the guide capture tool.

## [2026.11.07.0016] - 2026-11-07

## 1 shared library refresh and window tests that cannot steal focus

### Added

- Add a guard to the window tests. They open a window only when the variable SUITE_ALLOW_WINDOW_TESTS is 1. Without it, they report Skipped with the reason. The window session also refuses to start where the guard says no. The CI workflow sets the variable.
- Add Tests/WindowGuard.Tests.ps1. It tests the guard and checks that every window test file applies it to each top-level Describe.

### Changed

- Update the shared library SuiteCommon to 2026.11.07.0075.
- Print one line from Invoke-Checks.ps1 when the window tests are skipped. The run still passes.

## [2026.11.07.0015] - 2026-11-07

## 4 fixes and a user guide

### Fixed

- Show the tab headers in the theme text color, bold when selected, at size 13. The unselected headers failed the 4.5:1 contrast test and the MahApps default size of 26 made them much larger than the other text.
- Widen the Non-Compliant and Enforcement columns of Live CI/CB. Their headers were cut.
- Restore the status bar summary after the Editor loads the configuration items. The text Loading configuration items... stayed.
- Widen the Params column of the Parameterized templates grid. Its header was cut.

### Added

- Add the user guide (docs/index.md) with images of the running window.
- Add tools/guide-capture, one command that regenerates every image of the guide on a lab computer.

## [2026.11.06.0014] - 2026-11-06

## 8 fixes in collection actions, templates and compliance

### Fixed

- Fix the Templates view. The loader passed -Path to functions that take -TemplatesPath, so no template loaded.
- Keep the old query rule when the site refuses the new one in Update Rule. The old rule was removed first and lost. It is now added back, and the error says whether it was restored. If the restore also fails, the rule stays removed and the error says so.
- Apply the refresh type in Set-CollectionProperties. The parameter was accepted and ignored. A value other than 1, 2, 4 or 6 now throws before the site is called. Types 2 and 6 send a 7-day schedule, unless the collection is already periodic: it keeps its own schedule.
- Add a device to a collection only by its exact name. A wildcard such as * matched many devices and added all of them. A name that matches no device or several devices adds nothing.
- Return the cloned collection from Copy-ManagedCollection. It returned the source collection. Read the template files as UTF-8, and stop an empty template file from giving one empty template.
- Show a message in Edit Membership when no device was added. The box was cleared and the log said it was added.
- Do not expand a token that a template parameter value introduces. The expansion is one pass over the template.
- Show the whole WQL editor button row at 1024 pixels wide. Update Rule and Remove were cut off. The row now wraps. Reject catalog entry ids that contain capital letters.

### Added

- Support -WhatIf and -Confirm in every function of the module that changes the site, including baseline deployment, remediation, drift tag, bulk removal and the catalog builder.
- Read the compliance counts from the deployment summary. The assignment objects carry no counts.

## [2026.10.25.0013] - 2026-10-25

## 1 fix

### Fixed

- Fix the collection picker returning a selection when closed with X.

## [2026.10.12.0012] - 2026-10-12

## 1 PowerShell 7 fix

### Fixed

- Keep the PowerShell 7 module roots when the tool runs under PowerShell 7.

## [2026.10.11.0011] - 2026-10-11

## 1 window fix

### Fixed

- Double-click the title bar to maximize or restore the window.

## [2026.10.11.0010] - 2026-10-11

## 1 suite update notice

### Added

- Show a notice when a newer suite release is available; the launcher installs it.

## [2026.10.11.0010] - 2026-10-11

## 1 suite update notice

### Added

- Show a notice when a newer suite release is available; the launcher installs it.

## [2026.10.07.0009] - 2026-10-07

### Changed

- Sync the shared SuiteCommon module to 2026.10.07.0049.

## [2026.09.21.0008] - 2026-09-21

### Fixed

- Use the site code and provider from the suite launcher when the tool has none saved.

### Changed

- Update the README screenshots.

## [2026.09.21.0007] - 2026-09-21

### Changed

- Use the product name Configuration Manager in the application, the bundled catalog and the documentation.
- Use date versions.
- Update the shared SuiteCommon module to 2026.09.21.0031.

## 1.0.2

### Fixed

- **Version labels read the script header.** The sidebar version and the
  About panel carried literal version strings that no release updated;
  both now read the entry script's `Version` header at startup, so the
  window always names the version that is actually installed.

## 1.0.1

### Changed

- **Vendored `SuiteCommon` 0.4.3.** The module repairs the process
  PSModulePath at import: a Windows PowerShell process launched from
  PowerShell 7 inherits the 7.x module directories, and the background
  runspace opened later autoloaded a Microsoft.PowerShell.Utility without
  Get-FileHash or ConvertFrom-Json, so background operations failed with
  an unrelated "term not recognized". A background runspace whose module
  import fails is disposed and the original error thrown instead of being
  returned as an opened but unusable worker.

## 1.0.0

First stable release. No functional changes from 0.9.6.1.

## 0.9.6.1

### Changed

- **Vendored `SuiteCommon` 0.3.2.** Window restore applies the saved
  geometry before maximizing, so un-maximizing returns to the saved size
  instead of the XAML defaults; background runspace bootstrap failures
  are named in the log instead of surfacing later as an unrelated
  "term not recognized".

## 0.9.6.0

### Changed

- **Window chrome, theming, dialogs, background-work, and the collection
  tree now come from the vendored `SuiteCommon` module** (0.3.0). The
  confirm dialog is the shared implementation (call sites pass their
  owner explicitly). Behavior gains: hook state no longer leaks on
  window close, a maximized close persists the pre-maximize geometry,
  an off-screen saved position clamps into the nearest monitor,
  background teardown no longer blocks the UI thread, and the
  collection tree no longer emits a stray boolean ahead of its leaf
  count.

## 0.9.5.0

- **Shared plumbing moved to the vendored `SuiteCommon` module.** Logging
  (`Initialize-Logging`, `Write-Log`) and CM site connection
  (`Connect-CMSite`, `Disconnect-CMSite`, `Test-CMConnection`) now load
  from `Lib\SuiteCommon\`, shared across the tool suite and synced from
  the suite-core repository instead of hand-edited per repo. Behavior is
  unchanged, including the provider rebind this tool pioneered (an
  existing site drive pointing at a different SMS Provider is dropped and
  recreated); the connection additionally gains rebuild of a stale drive
  whose provider connection died.
- **Module manifest GUID corrected** to a unique value (it previously
  duplicated another tool's manifest GUID).

## initial commit

- Device collection management: browse all collections, create, copy, edit direct membership, force evaluation, remove; CSV / HTML export.
- Offline WQL editor: edit query rules in a monospace editor, validate syntax, preview match counts, add / update / remove rules.
- Template library: 225 operational queries + 20 parameterized WQL templates, applied to collections or copied into the editor.
- CI/CB catalog: browse and deploy 16 bundled hardening / compliance baselines (Compliance, Hardening, Configuration, CVE-Remediation), each rendered from its metadata with dependency checks and `[ccm:<id>@<version>]` baseline tagging.
- Live CI/CB view: configuration items and baselines on the connected site, per-collection deployments with enforcement, and bulk Enable/Disable Remediation, Redeploy, Reassign, Delete.
- Compliance setting editor: add / edit / remove registry and script settings on a CI; edit pre-fills current values and applies only what changed.
- Auditing: drift of deployed baselines against the catalog version, per-collection compliance summary with evaluation freshness, CSV export.
