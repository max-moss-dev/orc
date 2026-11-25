# Orc Browser Activity

This Chrome extension shows joined Google Meet calls and GitHub Actions workflow runs in the Orc notch on macOS.

## Install locally

1. Build and start the current version of Orc.
2. Run `./script/install_browser_extension.sh` from an Orc checkout to register the local bridge.
3. In Chrome, open `chrome://extensions`, enable **Developer mode**, and choose **Load unpacked**. Select the `BrowserExtension/chrome` folder printed by the installer.
4. Allow Google Meet and GitHub Actions when they first appear in the notch.

The bridge talks to Orc over its existing user-only Unix socket. The Chrome registration permits only the extension ID derived from the bundled public key.

## Use

- Join a Meet call in Chrome. The notch shows the elapsed time while the call is joined and a completion card when you leave. The detector looks for Meet’s hang-up control. It does not capture audio, video, participants, or chat messages.
- Visit a repository’s **Actions** page, or enter `owner/repo` in the extension popup. The extension tracks up to five repositories. Open a status card’s **Open Run** button to see the workflow in GitHub.
- For private repositories, save a fine-grained GitHub token with repository access and **Actions: Read** in the extension popup. Chrome stores the token in extension storage and sends it only to the GitHub API, never to Orc. Remove it from the popup to revoke the extension’s use of it.
- The extension polls the 30 most recent runs per repository. Polling is once a minute with a token and slower without one to stay within the unauthenticated quota. Orc only shows completion notices for activity that changes after tracking starts.

## Checks

Run `node --test BrowserExtension/tests/*.test.mjs` for the repository, Meet URL, and workflow transition checks.
