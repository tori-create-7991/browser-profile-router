# Browser Profile Router

A small native macOS app for pasting a browser URL or local file path and opening it in a
manually configured browser target.

For a guided walkthrough of the repository and its safety boundaries, see the
[repository guide](docs/repository-guide.html).

## License and notices

This project is licensed under the [MIT License](LICENSE). Third-party notices
are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

For reporting a security vulnerability, see [SECURITY.md](SECURITY.md).

## What it does

- Saves named generic browser targets such as Safari.
- Saves Chrome targets with an explicit Chrome profile directory.
- Shows how the selected target will open the URL.
- Uses a human-editable YAML configuration file as the source of truth.
- Manages each profile's rules from the same UI that manages profiles.

## What it does not do

- Change macOS's default-browser preference automatically.
- Edit Chrome profiles, cookies, Sync, or Chrome's Local State.
- Apply content-based URL classification beyond explicit YAML host rules.
- Support profile targeting for non-Chrome browsers.

## Run locally

```sh
swift run BrowserProfileRouter
```

Add a generic target by selecting an installed browser (for example `Safari`).
For Chrome, enable **Use a Chrome profile** and select a profile discovered
read-only from Chrome's local metadata.

## URLs you can open from the app

Paste the URL or path, choose a target and press **Open URL with Selected Profile**.

| Input | Chrome profile target | Generic browser target |
| --- | --- | --- |
| `http://` and `https://` | Opens in the selected profile | Opens in the chosen browser |
| Local `file://` URL or absolute macOS path | Opens in a new window for the selected profile | Opens in the chosen browser |
| `chrome://extensions/`, `chrome://extensions/?id=…`, and `chrome://extensions/shortcuts` | Opens in a new window for the selected profile. Allow Chrome Automation if prompted. | Unsupported |
| `chrome-extension://<extension-id>/…` | Opens in a new window when the extension and resource are available in that profile | Unsupported |
| `about:blank` | Opens in a new window for the selected profile | Unsupported |
| Other schemes and Chrome pages, remote file URLs, relative paths | Unsupported | Unsupported |

For an Extensions page, Chrome opens a temporary local tab in the selected
profile first. The router uses macOS Automation to change that tab to the
requested page. The router reports an error if it cannot identify the tab or
if Chrome Automation is denied. To grant access after denying it, open
**System Settings → Privacy & Security → Automation**.

Automatic routing and host/path rules apply to HTTP(S) links.

`swift run BrowserProfileRouter` starts the GUI. There is currently no
supported CLI for supplying a URL and a named target or Chrome profile.

## Local configuration

The UI reads and writes `${XDG_CONFIG_HOME:-~/.config}/browser-profile-router/config.yaml`.
This file is local to the device: the app does not bundle, commit, upload, or
sync it. Keep profile names, routing rules, and URLs out of public repositories.
A saved Chrome target looks like this:

```yaml
version: 1
targets:
  - id: 00000000-0000-0000-0000-000000000000
    name: Work
    application: Google Chrome
    chromeProfile: Profile 2
rules:
  - host: team.example.com
    target: Work
  - host: google.com
    pathPrefix: /maps
    target: Personal
```

`chromeProfile` is omitted for a generic browser target. The router stores its
targets and rules in this YAML file. `target` must exactly match a target `name`. Select a profile to review and edit only its rules.
**Add Rule for This URL** starts with a host-only rule; enable a path prefix
only when that distinction is intentional. A matching host (including a
subdomain) automatically selects that target after the URL is pasted; you
still press **Open URL**.
`pathPrefix` is optional and must begin with `/`. It matches whole path
segments only: `/maps` matches `/maps` and `/maps/place`, but not
`/mapsfordays`. When several rules match, the longest `pathPrefix` wins; YAML
order resolves equal-length ties. A host-only rule is therefore a fallback.

## Profile shortcuts

`⌘⌥1` through `⌘⌥9` open the current URL in the assigned target. Existing-tab
focus shortcuts are temporarily disabled; any old `existingTabURLPrefix` values
in local configuration are ignored.

## Verification

See [the non-destructive device verification guide](docs/verification.md).

## Optional default-browser installation

This is opt-in: the app never changes the macOS default-browser setting itself.

1. Build and install an ad-hoc signed application bundle:

   ```sh
   zsh Scripts/install-app.sh
   ```

   This installs to `~/Applications/BrowserProfileRouter.app` without requiring
   administrator privileges. It refuses to overwrite an existing copy. To
   install an update while retaining the old copy as a timestamped backup, run:

   ```sh
   zsh Scripts/install-app.sh --replace
   ```

   To install system-wide in `/Applications`, use:

   ```sh
   zsh Scripts/install-app.sh --system
   ```

2. In **System Settings → Desktop & Dock → Default web browser**, select
   **Browser Profile Router**.

When macOS sends an external HTTP(S) URL to the router, a matching YAML rule
opens its configured target automatically. For an unmatched URL, the router
keeps the URL in the text field, selects the first profile, and focuses the
profile list so Return can open it immediately or the Up/Down arrow keys can
choose another profile. The router closes after the launch request starts.
The setting is system-wide, so do not select the router until its YAML targets
and rules have been reviewed.
