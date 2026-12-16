# Non-Destructive Device Verification

## Safety boundary

Do not programmatically change the macOS default-browser preference. Do not
edit Chrome profiles, cookies, Sync, or `Local State`. The procedure below only
launches a URL after you explicitly press **Open URL**; it makes no
configuration changes to macOS or Chrome.

## Automated checks

Run these before manual use:

```sh
swift test
swift build
```

The tests verify generic and Chrome command construction, input validation, and
that the YAML configuration file round-trips in an isolated directory.

After saving a target in the UI, inspect
`${XDG_CONFIG_HOME:-~/.config}/browser-profile-router/config.yaml` to confirm
that the target appears in YAML. This file is the only configuration the app
writes.

## Manual generic-target check

1. Run `swift run BrowserProfileRouter`.
2. Add a target named `Personal`, application name `Safari`, with **Use a
   Chrome profile** disabled.
3. Paste an HTTP(S) URL and select `Personal`.
4. Confirm the launch preview is `/usr/bin/open -a Safari <url>` before
   pressing **Open URL**.
5. Confirm the URL opens in Safari and Browser Profile Router closes after the
   launch request starts. The app treats `Process.run()` succeeding as launch
   success; it does not wait for Safari to finish opening the URL.

## Manual Chrome-already-running check

1. Start Chrome in a profile other than the one to test. In that running Chrome
   window, visit `chrome://version` and record the final directory component of
   **Profile Path**. This is observation only; do not edit anything.
2. In the app, add a Chrome target with the target profile's directory name
   (for example `Profile 2`).
3. Paste a harmless HTTPS URL and select the Chrome target.
4. Confirm the preview contains exactly
   `--profile-directory=<chosen-directory>` before pressing **Open URL**.
5. After launch, inspect the opened Chrome window's profile indicator and
   `chrome://version` Profile Path. Record whether it matches the chosen
   directory while the other profile remains open.

## Result recording

Record the Chrome version, chosen directory, already-running directory, and
observed Profile Path. If Chrome does not honour the argument on the device,
stop there; do not attempt profile, cookie, Sync, or default-browser changes as
a workaround.

## Manual Chrome file and Extensions checks

Using two test Chrome profiles, paste the absolute path of a temporary HTML
file with a space in its name. Open it with the Chrome target under test while
the other profile is open. Confirm that the HTML renders and the new window's
profile indicator matches the chosen profile. Repeat with a local file URL.

Repeat with `chrome://extensions/` and
`chrome://extensions/?id=<extension-id>`, using an extension installed in the
test profile. Accept Chrome Automation if prompted. Confirm each page replaces
the temporary tab in the intended profile and leaves the other profile's tabs
alone. Confirm that **Add Rule for This URL** is disabled for these inputs.

Profile shortcuts open the current URL in the assigned target. Existing-tab
focus shortcuts are temporarily disabled. For HTTP(S) and file URLs, check
the browser after the router closes to confirm the page finished loading.

## Optional default-browser check

This check changes a system-wide preference and must be performed manually.

1. Install the app bundle with `zsh Scripts/install-app.sh`. It installs to
   `~/Applications/BrowserProfileRouter.app`. Use `--replace` only when you
   intend to retain the existing app as a timestamped backup; use `--system`
   only when you intentionally want a system-wide `/Applications` install.
   On macOS 26, the installed bundle must report `CFBundleVersion` `2` or later
   and include the browser metadata in `Resources/Info.plist`.
2. Verify the installed bundle with:

   ```sh
   plutil -lint ~/Applications/BrowserProfileRouter.app/Contents/Info.plist
   codesign --verify --deep --strict ~/Applications/BrowserProfileRouter.app
   ```

3. Review the YAML rules, then choose the app under **System Settings → Desktop
   & Dock → Default web browser**.
4. Click a URL that has a matching YAML host rule. Confirm the configured
   target opens. For a rule with `pathPrefix`, confirm that a longer matching
   path overrides the host-only fallback and that a partial segment does not
   match.
5. Click an unmatched URL. Confirm it stays in Browser Profile Router without
   opening a browser, the first profile is selected and the profile list has
   keyboard focus. Press Return immediately, without clicking the list, and
   confirm the URL opens and the router closes. Back in the app, confirm **Add Rule for This
   URL** offers to save a host-only rule and does not save anything until you
   confirm it.

Return to the previous default browser in System Settings if the result is not
what you expected.

## Single router window and consecutive links

1. With the router closed, open an unmatched HTTPS link in the app.
   Check that only one router window exists, with no second router tab.
2. While selecting a profile, send a matching link and then the original
   unmatched link again. The first selection should remain unchanged and
   the waiting count should reach two. No browser should have opened yet.
3. Use the arrow keys and Return. The selected URL should open once, then
   the matching link should open automatically in its configured profile.
   The repeated URL should be ready for keyboard selection in the same window.
4. Press Return again. Expect one more launch and the router to quit.
   Repeat with the router already open before sending the first link.
5. If launching fails, verify that the failed link stays available for
   retry and later links remain queued until the retry succeeds.
6. Start typing a draft and send another link. Verify that the draft
   stays editable. Choose **Skip Current Link** to discard only that draft
   and continue with the next link.
