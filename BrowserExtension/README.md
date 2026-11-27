# Orc Browser Activity

This Chrome extension shows joined Google Meet calls and GitHub Actions workflow runs in the Orc notch on macOS. It also saves Pinterest pins, Instagram posts and YouTube videos to the Orc media library.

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

## Save to the library

- Right-click a pin, post, reel, video or Short on pinterest.com, instagram.com or youtube.com and choose **Save to Orc library**, or hover it and press the **Save to Orc** button. The popup's **Save this page** saves the open tab.
- It stores a link item (address, title, small preview picture) tagged `pinterest`, `instagram` or `youtube`. Pinterest pins can also save the full image (popup checkbox). Videos are never downloaded.
- The popup's **Group** picker lists the groups from the Library app; the choice is remembered.
- Only the address, the picture address and the alt or title text of the thing you chose are read. Orc fetches the preview picture itself, only from each site's own picture hosts. Instagram previews come from the page you are looking at, never from a login-protected fetch.
- Site access is limited to the three sites' content script. No host permission was added. Chrome stores no Orc secret.
- The extension talks to Orc as source `browser-media` (`mediaSave`, `mediaGroups`), handled in `Sources/Orc/Services/BrowserMediaIngress.swift`. Run `./script/install_browser_extension.sh` again so the bridge accepts the new ops, then reload the extension.

## Checks

Run `node --test BrowserExtension/tests/*.test.mjs` for the repository, Meet URL, workflow transition and media address checks.
